package dev.paopen.pa_mobile

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import org.webrtc.*
import java.nio.ByteBuffer

/** One native voice peer per paired control channel. Activity detachment only removes its view. */
object PaCallRuntime {
    var send: ((JSONObject) -> Unit)? = null
    private lateinit var app: Context
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var call: VoicePeer? = null
    internal val factory by lazy {
        PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(app).createInitializationOptions())
        PeerConnectionFactory.builder().createPeerConnectionFactory()
    }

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
            "rtc.ice_servers" -> peer.offer(envelope.optJSONArray("iceServers") ?: JSONArray())
            "rtc.answer" -> peer.answer(envelope.getString("sdp"))
            "rtc.ice" -> peer.ice(IceCandidate(envelope.optString("sdpMid"), envelope.optInt("sdpMLineIndex"), envelope.getString("candidate")))
            "rtc.close" -> peer.end(reason = "rtc_close", signal = false)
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
    private class VoicePeer(val id: String, private val ticket: String) : PeerConnection.Observer, DataChannel.Observer {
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
        private var pc: PeerConnection? = null
        private var data: DataChannel? = null
        private var source: AudioSource? = null
        private var track: AudioTrack? = null
        private val controls = linkedMapOf<String, String>()
        private val pending = mutableListOf<IceCandidate>()
        private var answered = false
        private val audio = app.getSystemService(AudioManager::class.java)
        private val oldMode = audio.mode
        private val oldSpeaker = audio.isSpeakerphoneOn
        private val timeout = Runnable { end("语音连接超时", reason = "join_timeout") }
        private val reconnectTimeout = Runnable { end("通话重连超时", reason = "rtc_timeout") }
        private val focus = AudioManager.OnAudioFocusChangeListener { change ->
            if (change == AudioManager.AUDIOFOCUS_LOSS) post { end("音频已被其他应用接管", reason = "audio_focus") }
        }
        private fun post(block: () -> Unit) { main.post { if (call === this) block() } }

        fun snapshot(notice: String? = null) = mapOf(
            "id" to id, "phase" to phase, "muted" to muted, "speakerphone" to speaker,
            "startedAt" to connectedAt, "controls" to controls.values.toList(), "notice" to notice,
        )
        private fun emit(notice: String? = null) { channel.invokeMethod("state", snapshot(notice)) }
        fun level(result: MethodChannel.Result) {
            val peer = pc ?: return result.success(0.0)
            peer.getStats { report ->
                val peak = report.statsMap.values.maxOfOrNull {
                    (it.members["audioLevel"] as? Number)?.toDouble() ?: 0.0
                }
                main.post { result.success(peak ?: 0.0) }
            }
        }
        fun start() {
            log("start")
            emit()
            main.postDelayed(timeout, 25000)
            send?.invoke(JSONObject().put("t", "rtc.ice_servers").put("id", id))
        }

        fun offer(raw: JSONArray) {
            if (pc != null) return
            val servers = mutableListOf<PeerConnection.IceServer>()
            for (i in 0 until raw.length()) {
                val server = raw.getJSONObject(i)
                val urls = server.optJSONArray("urls") ?: server.optJSONArray("URLs")
                val list = if (urls != null) List(urls.length()) { urls.getString(it) }
                    else listOf(server.optString("urls", server.optString("URLs"))).filter(String::isNotEmpty)
                if (list.isNotEmpty()) servers.add(PeerConnection.IceServer.builder(list)
                    .setUsername(server.optString("username", server.optString("Username")))
                    .setPassword(server.optString("credential", server.optString("Credential"))).createIceServer())
            }
            if (servers.isEmpty()) servers.add(PeerConnection.IceServer.builder("stun:stun.cloudflare.com:3478").createIceServer())
            if (audio.requestAudioFocus(focus, AudioManager.STREAM_VOICE_CALL, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return end("无法获取通话音频")
            audio.mode = AudioManager.MODE_IN_COMMUNICATION
            audio.isSpeakerphoneOn = speaker
            val peer = factory.createPeerConnection(PeerConnection.RTCConfiguration(servers).also {
                it.sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            }, this) ?: return end("无法创建语音连接")
            pc = peer
            val mic = factory.createAudioSource(MediaConstraints())
            source = mic
            track = factory.createAudioTrack("mic", mic).also {
                it.setEnabled(!muted)
                peer.addTrack(it, listOf("voice"))
            }
            data = peer.createDataChannel("pa-voice-ctrl", DataChannel.Init()).also { it.registerObserver(this) }
            peer.createOffer(Sdp(), MediaConstraints())
        }

        private inner class Sdp(val done: () -> Unit = {}) : SdpObserver {
            override fun onCreateSuccess(sdp: SessionDescription) = post {
                pc?.setLocalDescription(Sdp {
                    send?.invoke(JSONObject().put("t", "rtc.offer").put("sessionId", id)
                        .put("kind", "voice").put("sdp", sdp.description).put("voiceTicket", ticket))
                }, sdp)
            }
            override fun onSetSuccess() = post(done)
            override fun onCreateFailure(reason: String) = post { end("语音协商失败") }
            override fun onSetFailure(reason: String) = post { end("语音协商失败") }
        }

        fun answer(sdp: String) {
            pc?.setRemoteDescription(Sdp {
                answered = true
                pending.forEach { pc?.addIceCandidate(it) }
                pending.clear()
            }, SessionDescription(SessionDescription.Type.ANSWER, sdp))
        }
        fun ice(candidate: IceCandidate) {
            if (answered) pc?.addIceCandidate(candidate) else pending.add(candidate)
        }
        override fun onIceCandidate(c: IceCandidate) = post {
            send?.invoke(JSONObject().put("t", "rtc.ice").put("sessionId", id)
                .put("candidate", c.sdp).put("sdpMid", c.sdpMid).put("sdpMLineIndex", c.sdpMLineIndex))
        }
        override fun onConnectionChange(state: PeerConnection.PeerConnectionState) = post {
            when (state) {
                PeerConnection.PeerConnectionState.DISCONNECTED -> {
                    disconnected = true
                    main.postDelayed(reconnectTimeout, 12000)
                    updatePhase()
                }
                PeerConnection.PeerConnectionState.CONNECTED -> {
                    disconnected = false
                    main.removeCallbacks(reconnectTimeout)
                    updatePhase()
                }
                PeerConnection.PeerConnectionState.FAILED, PeerConnection.PeerConnectionState.CLOSED ->
                    end("通话连接已断开", reason = "rtc_failed")
                else -> Unit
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
                    track?.setEnabled(!muted)
                    emit()
                }
                "speaker" -> {
                    speaker = obj.getBoolean("enabled")
                    audio.isSpeakerphoneOn = speaker
                    return emit()
                }
            }
            data?.takeIf { it.state() == DataChannel.State.OPEN }?.send(DataChannel.Buffer(ByteBuffer.wrap(text.toByteArray()), false))
        }
        override fun onMessage(buffer: DataChannel.Buffer) {
            if (buffer.binary) return
            val text = Charsets.UTF_8.decode(buffer.data).toString()
            post {
                val obj = JSONObject(text)
                val key = when (val kind = obj.optString("type")) {
                    "state" -> {
                        val next = obj.optString("connection")
                        if (next == "ended") return@post end(reason = "state_ended")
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
                    else -> return@post
                }
                controls.remove(key)
                controls[key] = text
                if (key == "state") updatePhase() else emit()
            }
        }
        override fun onStateChange() {
            if (data?.state() == DataChannel.State.CLOSED) post { end(reason = "channel_closed") }
        }
        override fun onBufferedAmountChange(previous: Long) {}
        override fun onSignalingChange(state: PeerConnection.SignalingState) {}
        override fun onIceConnectionChange(state: PeerConnection.IceConnectionState) {}
        override fun onIceConnectionReceivingChange(receiving: Boolean) {}
        override fun onIceGatheringChange(state: PeerConnection.IceGatheringState) {}
        override fun onIceCandidatesRemoved(candidates: Array<out IceCandidate>) {}
        override fun onAddStream(stream: MediaStream) {}
        override fun onRemoveStream(stream: MediaStream) {}
        override fun onDataChannel(channel: DataChannel) {}
        override fun onRenegotiationNeeded() {}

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
            track?.setEnabled(false)
            data?.unregisterObserver()
            data?.close()
            data?.dispose()
            pc?.dispose()
            track?.dispose()
            source?.dispose()
            audio.isSpeakerphoneOn = oldSpeaker
            audio.mode = oldMode
            audio.abandonAudioFocus(focus)
            app.stopService(Intent(app, PaCallService::class.java))
            phase = "ended"
            controls.clear()
            emit(message)
            if (signal) send?.invoke(JSONObject().put("t", "rtc.close").put("sessionId", id))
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
