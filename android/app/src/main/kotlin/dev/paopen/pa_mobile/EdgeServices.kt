package dev.paopen.pa_mobile

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.view.KeyEvent
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@Suppress("DEPRECATION")
internal class EdgeServices(private val context: Context, private val allowed: (String) -> Boolean) {
    private val notifications = context.getSystemService(NotificationManager::class.java)
    private val audio = context.getSystemService(AudioManager::class.java)
    private val vibrator = context.getSystemService(Vibrator::class.java)
    private var tts: TextToSpeech? = null
    private var player: MediaPlayer? = null
    private var torch: String? = null
    private var vibratingUntil = 0L
    val names = buildSet {
        addAll(setOf("phone.notify","phone.dismiss_notification","phone.play_audio","phone.speak",
            "phone.set_volume","phone.set_brightness","phone.open_app","phone.open_url","phone.media_control","phone.set_dnd"))
        if (vibrator.hasVibrator()) add("phone.vibrate")
        if (context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_FLASH)) add("phone.flashlight")
    }

    @Synchronized
    fun stop() {
        if (vibratingUntil > android.os.SystemClock.elapsedRealtime()) vibrator.cancel()
        vibratingUntil = 0L
        tts?.shutdown()
        tts = null
        player?.release()
        player = null
        torch?.let { id -> runCatching { context.getSystemService(CameraManager::class.java).setTorchMode(id, false) } }
        torch = null
    }

    private fun speak(text: String) {
        if (tts == null) {
            val ready = CountDownLatch(1)
            var status = TextToSpeech.ERROR
            val engine = TextToSpeech(context) { status = it; ready.countDown() }
            try {
                check(ready.await(4, TimeUnit.SECONDS) && status == TextToSpeech.SUCCESS) { "tts_unavailable" }
                tts = engine
            } finally { if (tts !== engine) engine.shutdown() }
        }
        check(allowed("phone.speak")) { "permission_denied" }
        check(tts!!.speak(text,TextToSpeech.QUEUE_FLUSH,null,"edge") == TextToSpeech.SUCCESS) { "tts_failed" }
    }

    @SuppressLint("MissingPermission")
    @Synchronized
    fun call(name: String, args: JSONObject): JSONObject {
        check(name in names) { "unsupported" }
        check(allowed(name)) { "permission_denied" }
        when (name) {
            "phone.notify" -> {
                val channel = "pa_edge"
                val builder = if (Build.VERSION.SDK_INT >= 26) {
                    notifications.createNotificationChannel(NotificationChannel(channel,"本机自动化", NotificationManager.IMPORTANCE_DEFAULT))
                    check(notifications.getNotificationChannel(channel).importance != NotificationManager.IMPORTANCE_NONE) { "channel_muted" }
                    Notification.Builder(context,channel)
                } else Notification.Builder(context)
                notifications.notify("edge",args.optInt("id",1),builder
                    .setSmallIcon(android.R.drawable.ic_dialog_info)
                    .setContentTitle(args.optString("title","PA"))
                    .setContentText(args.getString("text"))
                    .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build())
            }
            "phone.dismiss_notification" -> {
                val key = args.getString("key")
                val listener = EdgeNode.listener ?: error("listener_unavailable")
                check(listener.activeNotifications?.any {
                    it.key == key && it.isClearable && it.packageName != context.packageName
                } == true) { "not_clearable" }
                listener.cancelNotification(key)
            }
            "phone.vibrate" -> {
                val list = args.optJSONArray("pattern")
                if (list != null) require(list.length() in 2..32) { "invalid_pattern" }
                val wave = if (list == null) longArrayOf(0,args.optLong("duration",250))
                    else LongArray(list.length()) { list.getLong(it) }
                require(wave.all { it in 0..10000 } && wave.sum() in 1..30000) { "invalid_pattern" }
                if (Build.VERSION.SDK_INT >= 26) vibrator.vibrate(VibrationEffect.createWaveform(wave,-1))
                else vibrator.vibrate(wave,-1)
                vibratingUntil = android.os.SystemClock.elapsedRealtime() + wave.sum()
            }
            "phone.speak" -> speak(args.getString("text"))
            "phone.play_audio" -> {
                val type = when (args.optString("tone","notification")) {
                    "ringtone" -> RingtoneManager.TYPE_RINGTONE
                    "alarm" -> RingtoneManager.TYPE_ALARM
                    "notification" -> RingtoneManager.TYPE_NOTIFICATION
                    else -> error("invalid_tone")
                }
                player?.release()
                player = MediaPlayer.create(context,RingtoneManager.getDefaultUri(type)) ?: error("audio_unavailable")
                player!!.start()
            }
            "phone.set_volume" -> {
                val stream = streams[args.optString("stream","media")] ?: error("unknown_stream")
                val level = args.getInt("level")
                require(level in 0..audio.getStreamMaxVolume(stream)) { "invalid_level" }
                audio.setStreamVolume(stream,level,0)
            }
            "phone.set_brightness" -> {
                val level = args.getInt("level")
                require(level in 1..255) { "invalid_level" }
                check(Settings.System.putInt(context.contentResolver,Settings.System.SCREEN_BRIGHTNESS,level)) { "settings_denied" }
            }
            "phone.flashlight" -> {
                val manager = context.getSystemService(CameraManager::class.java)
                val id = torch ?: manager.cameraIdList.firstOrNull {
                    manager.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                } ?: error("unsupported")
                val on = args.getBoolean("enabled")
                manager.setTorchMode(id,on)
                torch = if (on) id else null
            }
            "phone.open_url", "phone.open_app" -> {
                val activity = PaRuntime.visibleActivity ?: error("foreground_required")
                check(!context.getSystemService(android.app.KeyguardManager::class.java).isDeviceLocked) { "locked" }
                val intent = if (name == "phone.open_url") {
                    val uri = Uri.parse(args.getString("url"))
                    require(uri.scheme in listOf("http","https") && !uri.host.isNullOrBlank()) { "invalid_url" }
                    Intent(Intent.ACTION_VIEW,uri).addCategory(Intent.CATEGORY_BROWSABLE)
                } else context.packageManager.getLaunchIntentForPackage(args.getString("package")) ?: error("app_unavailable")
                activity.startActivity(intent)
            }
            "phone.media_control" -> {
                val key = when(args.getString("action")) {
                    "play" -> KeyEvent.KEYCODE_MEDIA_PLAY
                    "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
                    "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
                    "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
                    else -> error("invalid_action")
                }
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN,key))
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP,key))
            }
            "phone.set_dnd" -> notifications.setInterruptionFilter(when(args.getString("mode")) {
                "all" -> NotificationManager.INTERRUPTION_FILTER_ALL
                "priority" -> NotificationManager.INTERRUPTION_FILTER_PRIORITY
                "alarms" -> NotificationManager.INTERRUPTION_FILTER_ALARMS
                "none" -> NotificationManager.INTERRUPTION_FILTER_NONE
                else -> error("invalid_mode")
            })
        }
        return edgeJson("accepted" to true)
    }
}
