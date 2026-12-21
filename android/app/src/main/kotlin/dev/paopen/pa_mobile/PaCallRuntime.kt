package dev.paopen.pa_mobile

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.*
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import kotlin.concurrent.thread
import java.util.concurrent.ArrayBlockingQueue
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** One native voice peer per paired control channel. Activity detachment only removes its view. */
object PaCallRuntime {
    var send: ((JSONObject) -> Unit)? = null
    private lateinit var app: Context
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var call: VoicePeer? = null
    var capture: ((ByteArray) -> Unit)? = null
    @Volatile private var ready = false

    fun transport(active: Boolean) {
        ready = active
        main.post { call?.path(active) }
    }
    fun play(bytes: ByteArray) = call?.pcm?.play(bytes)

    fun prepare(context: Context) { app = context.applicationContext }
    fun register(context: Context, messenger: BinaryMessenger) {
        app = context.applicationContext
        channel = MethodChannel(messenger, "dev.paopen.pa_mobile/call")
        channel.setMethodCallHandler { method, result ->
            val id = method.argument<String>("id")
            val current = call
            when (method.method) {
                "snapshot" -> return@setMethodCallHandler result.success(current?.snapshot())
                "level" -> {
                    if (current != null && current.id == id) current.level(result) else result.success(0.0)
                    return@setMethodCallHandler
                }
                "start" -> {
                    if (current != null || send == null || id == null ||
                        app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                        return@setMethodCallHandler result.error("unavailable", "无法启动通话", null)
                    }
                    val peer = VoicePeer(id, method.argument<String>("ticket")!!)
                    call = peer
                    try {
                        val intent = Intent(app, PaCallService::class.java).putExtra("id", id)
                        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent) else app.startService(intent)
                        peer.start()
                    } catch (_: IllegalStateException) {
                        peer.end("请返回前台后重试")
                    } catch (_: SecurityException) {
                        peer.end("需要麦克风权限")
                    }
                }
                "hangup" -> hangup(id)
                "control" -> if (current?.id == id) current?.control(method.argument<String>("data")!!)
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    fun receive(envelope: JSONObject): Boolean {
        val peer = call ?: return false
        if (envelope.optString("sessionId") != peer.id && envelope.optString("id") != peer.id) return false
        when (envelope.optString("t")) {
            "media.opened" -> peer.opened()
            "media.event" -> peer.message(envelope.getString("data"))
            "media.close" -> peer.end(reason = "channel_closed", signal = false)
            else -> return false
        }
        return true
    }

    val activeId get() = call?.id
    fun disconnect() {
        val peer = call ?: return
        main.post { peer.end("主机连接已断开", reason = "tunnel", signal = false) }
    }
    fun serviceDenied(id: String, notice: String) {
        call?.takeIf { it.id == id }?.end(notice, reason = "service_denied")
    }
    fun hangup(id: String?, reason: String = "local") {
        call?.takeIf { it.id == id }?.let {
            it.control("""{"type":"hangup"}""")
            it.end(reason = reason)
        }
    }

    @Suppress("DEPRECATION")
    private class VoicePeer(val id: String, private val ticket: String) {
        private var phase = "connecting"
        private var muted = false
        private var speaker = true
        private var connectedAt: Long? = null
        private var voiceState = "idle"
        private var disconnected = false
        private var errorNotice: String? = null
        private val began = SystemClock.elapsedRealtime()
        private fun log(event: String) {
            Log.i("PaVoice", "$event phase=$phase elapsedMs=${SystemClock.elapsedRealtime() - began}")
        }
        val pcm = CallAudio(id) { post { end("通话音频不可用") } }
        private var requested = false
        private val controls = linkedMapOf<String, String>()
        private val audio = app.getSystemService(AudioManager::class.java)
        private val oldMode = audio.mode
        private val oldSpeaker = audio.isSpeakerphoneOn
        private val timeout = Runnable { end("语音连接超时", reason = "join_timeout") }
        private val reconnectTimeout = Runnable { end("通话重连超时", reason = "media_timeout") }
        private val focus = AudioManager.OnAudioFocusChangeListener { change ->
            if (change == AudioManager.AUDIOFOCUS_LOSS) post { end("音频已被其他应用接管", reason = "audio_focus") }
        }
        private fun post(block: () -> Unit) { main.post { if (call === this) block() } }

        fun snapshot(notice: String? = null) = mapOf(
            "id" to id, "phase" to phase, "muted" to muted, "speakerphone" to speaker,
            "startedAt" to connectedAt, "controls" to controls.values.toList(), "notice" to notice,
        )
        private fun emit(notice: String? = null) { channel.invokeMethod("state", snapshot(notice)) }
        fun level(result: MethodChannel.Result) = result.success(pcm.peak)
        fun start() {
            log("start")
            emit()
            main.postDelayed(timeout, 25000)
            path(ready)
        }
        fun path(active: Boolean) {
            if (!requested) {
                if (!active) return
                requested = true
                send?.invoke(edgeJson("t" to "media.open", "kind" to "voice", "sessionId" to id, "voiceTicket" to ticket))
                return
            }
            if (disconnected == !active) return
            disconnected = !active
            main.removeCallbacks(reconnectTimeout)
            if (!active) main.postDelayed(reconnectTimeout, 12000)
            updatePhase()
        }
        fun opened() {
            if (audio.requestAudioFocus(focus, AudioManager.STREAM_VOICE_CALL, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return end("无法获取通话音频")
            audio.mode = AudioManager.MODE_IN_COMMUNICATION
            audio.isSpeakerphoneOn = speaker
            try {
                pcm.start()
            } catch (_: RuntimeException) {
                end("无法打开通话音频")
            }
        }
        // hello.ok attaches the peer. The provider may still fail before state.live.
        private fun updatePhase() {
            val next = when {
                disconnected || voiceState == "reconnecting" -> "reconnecting"
                voiceState == "live" -> "live"
                else -> "connecting"
            }
            if (next == "live" && connectedAt == null) {
                main.removeCallbacks(timeout)
                connectedAt = System.currentTimeMillis()
            }
            if (next != phase) log("to_$next")
            phase = next
            emit()
        }

        fun control(text: String) {
            val obj = JSONObject(text)
            when (obj.optString("type")) {
                "mute" -> {
                    muted = obj.getBoolean("muted")
                    pcm.muted = muted
                    emit()
                }
                "speaker" -> {
                    speaker = obj.getBoolean("enabled")
                    audio.isSpeakerphoneOn = speaker
                    return emit()
                }
            }
            if (requested) send?.invoke(edgeJson("t" to "media.control", "sessionId" to id, "data" to text))
        }
        fun message(text: String) {
            val obj = JSONObject(text)
            val key = when (val kind = obj.optString("type")) {
                "state" -> {
                    val next = obj.optString("connection")
                    if (next == "ended") return end(reason = "state_ended")
                    if (next == "live" && voiceState != next) {
                        errorNotice = null
                        controls.remove("notice")
                    }
                    if (next.isNotEmpty()) voiceState = next
                    kind
                }
                "welcome", "hello.ok" -> {
                    log("hello")
                    "welcome"
                }
                "caption", "transcript" -> "caption:" + obj.optString("role")
                "task" -> "task:" + obj.optJSONObject("task")?.optString("id")
                "notice" -> {
                    val level = obj.optString("level")
                    if (level == "error" || (level == "warn" && connectedAt == null && errorNotice == null)) {
                        errorNotice = obj.optString("text").ifBlank { null }
                        log("voice_$level")
                    }
                    kind
                }
                else -> return
            }
            controls.remove(key)
            controls[key] = text
            if (key == "state") updatePhase() else emit()
        }
        fun end(notice: String? = null, reason: String = "setup", signal: Boolean = true) {
            if (call !== this) return
            call = null
            log("end=$reason")
            val message = when {
                reason == "local" -> null
                errorNotice != null -> errorNotice
                notice != null -> notice
                reason == "service" -> "手机通话服务已停止"
                connectedAt == null -> "语音尚未接通，连接已关闭"
                reason == "channel_closed" -> "语音通道已断开"
                else -> null
            }
            main.removeCallbacks(timeout)
            main.removeCallbacks(reconnectTimeout)
            pcm.close()
            audio.isSpeakerphoneOn = oldSpeaker
            audio.mode = oldMode
            audio.abandonAudioFocus(focus)
            app.stopService(Intent(app, PaCallService::class.java))
            phase = "ended"
            controls.clear()
            emit(message)
            if (signal && requested) send?.invoke(JSONObject().put("t", "media.close").put("sessionId", id))
        }
    }
}

/** The shared Rust engine encodes each 20 ms mono PCM frame into a single Opus datagram. */
private class CallAudio(id: String, val failed: () -> Unit) {
    private val prefix = id.toByteArray().let { byteArrayOf(it.size.toByte()) + it }
    @Volatile var muted = false
    @Volatile var peak = 0.0
    @Volatile private var running = false
    private val queue = ArrayBlockingQueue<ByteArray>(6)
    private var input: AudioRecord? = null
    private var output: AudioTrack? = null
    private var echo: AcousticEchoCanceler? = null
    private var noise: NoiseSuppressor? = null
    private var player: Thread? = null
    private var recorder: Thread? = null

    @android.annotation.SuppressLint("MissingPermission")
    fun start() {
        val mono = AudioFormat.CHANNEL_IN_MONO
        val pcm = AudioFormat.ENCODING_PCM_16BIT
        val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 48000, mono, pcm,
            maxOf(7680, AudioRecord.getMinBufferSize(48000, mono, pcm)))
        input = mic
        if (AcousticEchoCanceler.isAvailable()) echo = AcousticEchoCanceler.create(mic.audioSessionId)?.apply { enabled = true }
        if (NoiseSuppressor.isAvailable()) noise = NoiseSuppressor.create(mic.audioSessionId)?.apply { enabled = true }
        val speaker = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(48000).setEncoding(pcm).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setBufferSizeInBytes(maxOf(5760, AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_MONO, pcm))).build()
        output = speaker
        mic.startRecording()
        check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
        running = true
        recorder = thread(name = "pa-voice-capture") {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            while (running) {
                val frame = prefix.copyOf(prefix.size + 1920)
                if (mic.read(frame, prefix.size, 1920, AudioRecord.READ_BLOCKING) != 1920) {
                    if (running) failed()
                    break
                }
                if (muted || !running) { peak = 0.0; continue }
                var max = 0
                for (i in prefix.size+1 until frame.size step 2) max = maxOf(max, kotlin.math.abs(frame[i].toInt()))
                peak = max / 128.0
                PaCallRuntime.capture?.invoke(frame)
            }
        }
        player = thread(name = "pa-voice-play") {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            // Prime the sink with two packets instead of playing an empty
            // buffer throughout the remote handshake.
            var primed = 0
            while (running) {
                val frame = try { queue.take() } catch (_: InterruptedException) { break }
                var offset = prefix.size
                while (offset < frame.size && running) {
                    val written = speaker.write(frame, offset, minOf(1920, frame.size - offset), AudioTrack.WRITE_BLOCKING)
                    if (written <= 0) {
                        if (running) failed()
                        return@thread
                    }
                    offset += written
                    if (primed < 3840) {
                        primed += written
                        if (primed >= 3840 && running) speaker.play()
                    }
                }
            }
        }
        Log.i("PaVoice", "opus started aec=${echo?.enabled} ns=${noise?.enabled}")
    }

    fun play(frame: ByteArray) {
        if (!running || frame.size <= prefix.size || prefix.indices.any { prefix[it] != frame[it] }) return
        if (!queue.offer(frame)) { queue.poll(); queue.offer(frame) }
    }

    fun close() {
        running = false
        player?.interrupt()
        input?.takeIf { it.recordingState == AudioRecord.RECORDSTATE_RECORDING }?.stop()
        output?.takeIf { it.playState == AudioTrack.PLAYSTATE_PLAYING }?.stop()
        thread(name = "pa-voice-close") {
            recorder?.join()
            player?.join()
            echo?.release()
            noise?.release()
            input?.release()
            output?.release()
        }
    }
}

/** Only active during a user-initiated call. The notification also works without a Flutter view. */
class PaCallService : Service() {
    private var ownedId: String? = null
    override fun onBind(intent: Intent?) = null
    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val id = intent?.getStringExtra("id")
        if (id == null || id != PaCallRuntime.activeId) {
            if (PaCallRuntime.activeId == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        if (intent.action == "end") {
            PaCallRuntime.hangup(id)
            return START_NOT_STICKY
        }
        ownedId = id
        val channel = "pa_voice_active"
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(channel, "正在通话", NotificationManager.IMPORTANCE_LOW))
            Notification.Builder(this, channel)
        } else Notification.Builder(this)
        val immutable = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(this, 22, Intent(this, MainActivity::class.java), immutable)
        val stop = PendingIntent.getService(this, 23, Intent(this, PaCallService::class.java)
            .setAction("end").setData(android.net.Uri.fromParts("pa-call", id, null)).putExtra("id", id), immutable)
        val notification = builder.setContentTitle("PA 语音通话").setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setContentIntent(open).addAction(android.R.drawable.ic_menu_close_clear_cancel, "挂断", stop)
            .setOngoing(true).setVisibility(Notification.VISIBILITY_PRIVATE).build()
        // Promotion runs later than the startForegroundService call, after a possible screen lock.
        try {
            startForeground(-2, notification)
        } catch (_: SecurityException) {
            PaCallRuntime.serviceDenied(id, "请返回前台并检查麦克风权限")
            stopSelf(startId)
        } catch (_: IllegalStateException) {
            PaCallRuntime.serviceDenied(id, "请返回前台后重试")
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }
    override fun onDestroy() {
        PaCallRuntime.hangup(ownedId, reason = "service")
        super.onDestroy()
    }
}
