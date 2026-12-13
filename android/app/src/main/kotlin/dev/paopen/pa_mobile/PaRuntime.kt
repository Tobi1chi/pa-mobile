package dev.paopen.pa_mobile

import android.content.Context
import android.content.Intent
import android.os.PowerManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** The service and the Activity share one Dart isolate and one connection. */
object PaRuntime {
    private var engine: FlutterEngine? = null
    private lateinit var channel: MethodChannel
    private var service: PaSyncService? = null
    private var activity: MainActivity? = null
    private var resumed = false
    private var starting = false
    private var host: String? = null
    private var connection: String? = null
    val notificationTitle: String
        get() = when (connection) {
            "online" -> "已连接 · ${host.orEmpty()}"
            "stopped" -> "连接已中断 · ${host.orEmpty()}"
            else -> host?.let { "正在连接 · $it" } ?: "正在恢复主机连接"
        }

    fun engine(context: Context): FlutterEngine {
        engine?.let { return it }
        val app = context.applicationContext
        val created = FlutterEngine(app)
        engine = created
        channel = MethodChannel(created.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/sync")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "connection" -> {
                    val nextHost = call.argument<String>("host")
                    val nextConnection = call.argument<String>("phase")
                    val changed = nextHost != host || nextConnection != connection
                    host = nextHost
                    connection = nextConnection
                    if (host == null) {
                        if (!starting) service?.stopSelf()
                    } else {
                        startIfVisible()
                        if (changed) service?.updateNotification()
                    }
                    result.success(null)
                }
                "batteryExempt" -> result.success(
                    app.getSystemService(PowerManager::class.java)
                        .isIgnoringBatteryOptimizations(app.packageName),
                )
                "notificationGuard" -> result.success(notificationGuard(app))
                "clearSignals" -> {
                    DeviceSignals.clear(app)
                    result.success(null)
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
        startIfVisible()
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
        PaSyncService.start(current)
    }

    fun serviceStarted(current: PaSyncService) {
        service = current
        val requested = starting
        starting = false
        if (requested && host == null) {
            current.stopSelf()
        } else {
            engine(current)
        }
    }

    fun serviceStopped(current: PaSyncService) {
        if (service === current) service = null
        // A new pairing may have arrived while Android was stopping the old service.
        startIfVisible()
    }
}
