package dev.paopen.pa_mobile

import android.content.Context
import android.content.Intent
import android.os.PowerManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** The UI attaches to a process-scoped connection. Only legacy pairings need the Dart isolate. */
object PaRuntime {
    private var engine: FlutterEngine? = null
    private lateinit var channel: MethodChannel
    private var service: PaSyncService? = null
    @Volatile private var activity: MainActivity? = null
    @Volatile private var resumed = false
    internal val visibleActivity: MainActivity? get() = activity?.takeIf { resumed }
    private lateinit var edge: EdgeBridge
    private var native: NativeRuntime? = null

    @Synchronized
    internal fun runtime(context: Context): NativeRuntime {
        native?.let { return it }
        val app = context.applicationContext
        edge = EdgeBridge(app)
        return NativeRuntime(app, edge).also { native = it }
    }

    fun nativeState(nextHost: String?, phase: String, offline: Boolean) {
        if (native?.active != true) return
        val changed = host != nextHost || phase != connection || offline != waitingForNetwork
        host = nextHost
        connection = phase
        waitingForNetwork = offline
        startIfVisible()
        if (changed) service?.updateNotification()
    }

    fun nativeStopped() {
        host = null
        connection = null
        waitingForNetwork = false
        if (!starting) service?.stopSelf()
    }
    private var starting = false
    private var host: String? = null
    private var connection: String? = null
    private var waitingForNetwork = false
    val notificationTitle: String
        get() {
            // The host's address, unknown for some PA Remote links.
            val name = host?.takeIf { it.isNotBlank() }?.let { " · $it" }.orEmpty()
            return when {
                connection == "online" -> "已连接$name"
                connection == "stopped" -> "连接已中断$name"
                waitingForNetwork -> "等待网络恢复后重连"
                host != null -> "正在连接$name"
                else -> "正在恢复主机连接"
            }
        }

    fun engine(context: Context): FlutterEngine {
        engine?.let { return it }
        val app = context.applicationContext
        val created = FlutterEngine(app)
        engine = created
        runtime(app).attach(created.dartExecutor.binaryMessenger)
        edge.attach(created.dartExecutor.binaryMessenger)
        HubBrowser.register(created)
        PaCallRuntime.register(app, created.dartExecutor.binaryMessenger)
        channel = MethodChannel(created.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/sync")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "connection" -> {
                    if (native?.active == true || app.getSharedPreferences("pa_sync", Context.MODE_PRIVATE).contains("native")) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val nextHost = call.argument<String>("host")
                    val nextConnection = call.argument<String>("phase")
                    val offline = call.argument<Boolean>("offline") == true
                    val changed = nextHost != host || nextConnection != connection || offline != waitingForNetwork
                    if ((host != null) != (nextHost != null) || nextHost == null) {
                        app.getSharedPreferences("pa_sync", Context.MODE_PRIVATE).edit()
                            .putBoolean("paired", nextHost != null).apply()
                    }
                    host = nextHost
                    connection = nextConnection
                    waitingForNetwork = offline
                    edge.connection(nextConnection == "online")
                    if (host == null) {
                        if (!starting) service?.stopSelf()
                    } else {
                        startIfVisible()
                        if (changed) service?.updateNotification()
                    }
                    result.success(null)
                }
                "clientVersion" -> result.success(mapOf("version" to BuildConfig.VERSION_NAME, "build" to BuildConfig.VERSION_CODE))
                "batteryExempt" -> result.success(
                    app.getSystemService(PowerManager::class.java)
                        .isIgnoringBatteryOptimizations(app.packageName),
                )
                "notificationGuard" -> result.success(notificationGuard(app))
                "clearSignals" -> {
                    DeviceSignals.clear(app)
                    edge.unbind(result)
                }
                "consumeNotification" -> {
                    activity?.dartReady()
                    result.success(null)
                }
                "revealCallWindow" -> {
                    activity?.revealCallWindow()
                    result.success(null)
                }
                "clearCallWindow" -> {
                    activity?.showIncomingCall(false)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        created.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return created
    }

    fun notificationGuard(context: Context): String {
        val prefs = context.getSharedPreferences("pa_notification", Context.MODE_PRIVATE)
        return prefs.getString("guard", null) ?: UUID.randomUUID().toString().also {
            prefs.edit().putString("guard", it).apply()
        }
    }

    fun activityCreated(current: MainActivity) {
        activity = current
        channel.invokeMethod("activityReady", null)
    }

    fun activityResumed(current: MainActivity) {
        activity = current
        resumed = true
        edge.resumed()
        startIfVisible()
        service?.refreshRoute()
    }

    fun activityPaused(current: MainActivity) {
        if (activity === current) resumed = false
    }

    fun activityDestroyed(current: MainActivity) {
        if (activity !== current) return
        activity = null
        resumed = false
        if (!current.isChangingConfigurations) channel.invokeMethod("activityDetached", null)
    }

    private fun startIfVisible() {
        val current = activity ?: return
        if (!resumed || host == null || service != null || starting) return
        starting = true
        try {
            PaSyncService.start(current)
        } catch (_: IllegalStateException) {
            starting = false
            native?.trace?.add("service_denied")
        }
    }

    fun serviceStarted(current: PaSyncService) {
        service = current
        val requested = starting
        starting = false
        val prefs = current.getSharedPreferences("pa_sync", Context.MODE_PRIVATE)
        if (prefs.contains("native") || native?.active == true) {
            runtime(current).recover()
        } else if ((requested && host == null) || !prefs.getBoolean("paired", false)) {
            current.stopSelf()
        } else {
            engine(current)
        }
    }

    fun networkChanged(current: PaSyncService, available: Boolean) {
        if (service !== current) return
        if (native?.active == true || current.getSharedPreferences("pa_sync", Context.MODE_PRIVATE).contains("native")) {
            runtime(current).network(available)
        } else if (::channel.isInitialized) channel.invokeMethod("networkChanged", available)
    }

    fun serviceStopped(current: PaSyncService) {
        if (service === current) {
            native?.trace?.add("service_stop")
            service = null
        }
        // A new pairing may have arrived while Android was stopping the old service.
        startIfVisible()
    }
}
