package dev.paopen.pa_mobile

import android.app.KeyguardManager
import android.content.Intent
import android.content.ComponentName
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.Future
import org.json.JSONObject

/**
 * Share target: copies shared content URIs into the app cache (off the main
 * thread) and hands plain paths to Dart over "dev.paopen.pa_mobile/share".
 */
class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var initialShare: Future<Map<String, Any?>?>? = null
    private var tonePlayer: MediaPlayer? = null
    private var pendingNotification: Intent? = null
    private var dartReady = false
    private var resumed = false
    private val smsConsent = SmsConsent(this) { resumed }
    private var smsChannel: MethodChannel? = null
    private var signalChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        val notice = notificationPayload(intent)
        if (isNotificationIntent(intent)) {
            if (notice != null) pendingNotification = intent
            setIntent(Intent())
        }
        if (savedInstanceState == null && isShare(intent)) {
            val i = intent
            initialShare = io.submit<Map<String, Any?>?> { readShare(i) }
        }
        super.onCreate(savedInstanceState)
        val pending = pendingNotification
        if (pending != null && notice != null && isFullScreenCall(pending, notice)) prepareCallWindow()
        PaRuntime.activityCreated(this)
    }

    override fun provideFlutterEngine(context: android.content.Context): FlutterEngine = PaRuntime.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onPostResume() {
        super.onPostResume()
        resumed = true
        PaRuntime.activityResumed(this)
        deliverPendingNotification()
    }

    override fun onPause() {
        resumed = false
        PaRuntime.activityPaused(this)
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "initial" -> {
                    val pending = initialShare
                    initialShare = null
                    if (pending == null) {
                        result.success(null)
                    } else {
                        io.execute {
                            val share = try { pending.get() } catch (e: Exception) { null }
                            main.post { result.success(share) }
                        }
                    }
                }
                "moveToBack" -> {
                    moveTaskToBack(true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
        val signals = DeviceSignals(this)
        signalChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/signals")
        signalChannel?.setMethodCallHandler(signals::handle)
        smsChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/sms")
        smsChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> smsConsent.start(result)
                "cancel" -> {
                    smsConsent.finish(null)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/settings")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "battery" -> {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        result.success(null)
                    }
                    "previewTone" -> {
                        playTone(call.arguments as String)
                        result.success(null)
                    }
                    "icon" -> {
                        switchIcon(call.arguments as Int)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        if (isNotificationIntent(intent)) {
            val notice = notificationPayload(intent) ?: return
            pendingNotification = intent
            if (isFullScreenCall(intent, notice)) prepareCallWindow()
            deliverPendingNotification()
            return
        }
        super.onNewIntent(intent)
        if (!isShare(intent)) return
        io.execute {
            val share = readShare(intent) ?: return@execute
            main.post { channel?.invokeMethod("share", share) }
        }
    }

    override fun onDestroy() {
        smsConsent.finish(null)
        smsChannel?.setMethodCallHandler(null)
        signalChannel?.setMethodCallHandler(null)
        PaRuntime.activityDestroyed(this)
        tonePlayer?.release()
        io.shutdown()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        smsConsent.result(requestCode, resultCode, data)
    }

    private fun deliverNotification(intent: Intent) {
        super.onNewIntent(intent)
        // The plugin retains the intent after forwarding it. Consume it once.
        setIntent(Intent())
    }

    fun dartReady() {
        dartReady = true
        deliverPendingNotification()
    }

    private fun deliverPendingNotification() {
        if (!dartReady || !resumed) return
        val intent = pendingNotification ?: return
        pendingNotification = null
        val notice = notificationPayload(intent) ?: return
        if (isFullScreenCall(intent, notice)) {
            deliverNotification(intent)
        } else {
            showIncomingCall(false)
            afterUnlock(intent)
        }
    }

    private fun afterUnlock(intent: Intent) {
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (!keyguard.isKeyguardLocked) {
            deliverNotification(intent)
        } else if (Build.VERSION.SDK_INT >= 26) {
            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = deliverNotification(intent)
            })
        } else {
            // The Activity becomes visible after the normal system unlock.
            pendingNotification = intent
        }
    }

    private fun isNotificationIntent(intent: Intent): Boolean =
        intent.action == "SELECT_NOTIFICATION" || intent.action == "SELECT_FOREGROUND_NOTIFICATION"

    private fun notificationPayload(intent: Intent): JSONObject? {
        if (!isNotificationIntent(intent)) return null
        val payload = intent.getStringExtra("payload") ?: return null
        val notice = try { JSONObject(payload) } catch (_: org.json.JSONException) { return null }
        return notice.takeIf { it.optString("guard") == PaRuntime.notificationGuard(this) }
    }

    private fun isFullScreenCall(intent: Intent, notice: JSONObject): Boolean =
        intent.action == "SELECT_NOTIFICATION" && notice.optBoolean("call") &&
            notice.optLong("until") > System.currentTimeMillis()

    private fun prepareCallWindow() {
        if (getSystemService(KeyguardManager::class.java).isKeyguardLocked) {
            window.decorView.alpha = 0f
        }
        showIncomingCall(true)
    }

    fun revealCallWindow() {
        window.decorView.alpha = 1f
    }

    @Suppress("DEPRECATION")
    fun showIncomingCall(show: Boolean) {
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(show)
            setTurnScreenOn(show)
        } else {
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (show) window.addFlags(flags) else window.clearFlags(flags)
        }
        if (!show) revealCallWindow()
    }

    private fun playTone(tone: String) {
        tonePlayer?.release()
        tonePlayer = null
        val resource = when (tone) {
            "alarm" -> R.raw.pa_alarm
            "chime" -> R.raw.pa_chime
            "bell" -> R.raw.pa_bell
            "xylophone" -> R.raw.pa_xylophone
            "purr" -> R.raw.pa_purr
            else -> return
        }
        tonePlayer = MediaPlayer.create(this, resource)?.also { it.start() }
    }

    private fun switchIcon(index: Int) {
        val names = listOf("DefaultIcon", "NightIcon", "MinimalIcon")
        if (index !in names.indices) return
        val selected = names[index]
        fun state(name: String, value: Int) = packageManager.setComponentEnabledSetting(
            ComponentName(this, "dev.paopen.pa_mobile.$name"), value, PackageManager.DONT_KILL_APP,
        )
        state(selected, PackageManager.COMPONENT_ENABLED_STATE_ENABLED)
        names.filter { it != selected }.forEach { state(it, PackageManager.COMPONENT_ENABLED_STATE_DISABLED) }
    }

    private fun isShare(intent: Intent?): Boolean =
        intent?.action == Intent.ACTION_SEND || intent?.action == Intent.ACTION_SEND_MULTIPLE

    private fun readShare(intent: Intent): Map<String, Any?>? {
        val uris = mutableListOf<Uri>()
        if (intent.action == Intent.ACTION_SEND) {
            streamExtra(intent)?.let { uris.add(it) }
        } else {
            uris.addAll(streamListExtra(intent))
        }
        val dir = File(cacheDir, "shared").apply { mkdirs() }
        cleanOld(dir)
        val files = uris.mapNotNull { copy(it, intent.type, dir) }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
        if (files.isEmpty() && text.isNullOrBlank()) return null
        return mapOf("text" to text, "subject" to subject, "files" to files)
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri

    @Suppress("DEPRECATION")
    private fun streamListExtra(intent: Intent): List<Uri> =
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)) ?: emptyList()

    private fun copy(uri: Uri, fallbackMime: String?, dir: File): Map<String, Any?>? = try {
        var name: String? = null
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) name = c.getString(0)
        }
        val safe = (name ?: "shared").replace(Regex("[/\\\\]"), "_")
        val out = File(dir, "${System.currentTimeMillis()}-$safe")
        contentResolver.openInputStream(uri)?.use { input ->
            out.outputStream().use { input.copyTo(it) }
        } ?: throw IllegalStateException("no stream")
        val mime = contentResolver.getType(uri)
            ?: fallbackMime?.takeIf { !it.contains('*') }
            ?: "application/octet-stream"
        mapOf("path" to out.absolutePath, "mime" to mime, "name" to name, "size" to out.length())
    } catch (e: Exception) {
        null
    }

    private fun cleanOld(dir: File) {
        val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
        dir.listFiles()?.forEach { if (it.lastModified() < cutoff) it.delete() }
    }

    companion object {
        const val CHANNEL = "dev.paopen.pa_mobile/share"
    }
}
