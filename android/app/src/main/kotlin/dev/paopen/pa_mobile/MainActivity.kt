package dev.paopen.pa_mobile

import android.app.KeyguardManager
import android.app.NotificationManager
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
                    "fullScreenAllowed" -> result.success(
                        if (Build.VERSION.SDK_INT >= 34) getSystemService(NotificationManager::class.java)
                            .canUseFullScreenIntent() else null,
                    )
                    "battery", "notificationSettings", "fullScreenSettings" -> {
                        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        val page = when {
                            call.method == "battery" -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                            call.method == "fullScreenSettings" && Build.VERSION.SDK_INT >= 34 ->
                                Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName"))
                            Build.VERSION.SDK_INT >= 26 -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            else -> details
                        }
                        startActivity(if (page.resolveActivity(packageManager) != null) page else details)
                        result.success(null)
                    }
                    "previewTone" -> {
                        playTone(call.arguments as String)
                        result.success(null)
                    }
                    "icon", "currentIcon" -> {
                        try {
                            if (call.method == "icon") switchIcon(call.arguments as Int)
                            result.success(currentIcon())
                        } catch (_: RuntimeException) {
                            result.error("icon_unavailable", "无法更新桌面图标", null)
                        }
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

    private val launcherIcons by lazy {
        listOf("DefaultIcon", "NightIcon", "MinimalIcon").map {
            ComponentName(this, "${MainActivity::class.java.name.substringBeforeLast('.')}.$it")
        }
    }

    private fun currentIcon(): Int? = launcherIcons.indices.singleOrNull { index ->
        when (packageManager.getComponentEnabledSetting(launcherIcons[index])) {
            PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> index == 0
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            else -> false
        }
    }

    private fun switchIcon(index: Int) {
        require(index in launcherIcons.indices)
        if (currentIcon() == index) return
        val flags = PackageManager.DONT_KILL_APP
        val enable = PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        val disable = PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        if (Build.VERSION.SDK_INT >= 33) {
            packageManager.setComponentEnabledSettings(launcherIcons.mapIndexed { i, component ->
                PackageManager.ComponentEnabledSetting(component, if (i == index) enable else disable, flags)
            })
        } else {
            // On older launchers always keep at least one entry enabled.
            packageManager.setComponentEnabledSetting(launcherIcons[index], enable, flags)
            launcherIcons.forEachIndexed { i, component ->
                if (i != index) packageManager.setComponentEnabledSetting(component, disable, flags)
            }
        }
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
