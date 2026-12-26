package dev.paopen.pa_mobile

import android.Manifest
import android.app.AppOpsManager
import android.app.NotificationManager
import android.app.usage.UsageStatsManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.UUID
import kotlin.math.round

private fun settings(context: Context) = context.getSharedPreferences("pa_signals", Context.MODE_PRIVATE)
private fun day() = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Calendar.getInstance().time)

/** Capture order at the listener. Different watch workers can enqueue out of order. */
internal class NotificationReports {
    private class Notice(val id: String = UUID.randomUUID().toString(), var revision: Int = 0)
    private val active = mutableMapOf<String, Notice>()

    fun reset(keys: List<String> = emptyList()) {
        active.clear()
        for (key in keys) active[key] = Notice()
    }

    fun record(state: JSONObject, removed: Boolean, at: Long = System.currentTimeMillis()): JSONObject {
        val key = state.getString("key")
        val prior = active[key]
        val notice = prior ?: Notice()
        if (removed) active.remove(key) else active[key] = notice
        val event = when {
            removed -> "notification.removed"
            prior == null -> "notification.posted"
            else -> "notification.updated"
        }
        return JSONObject().put("entity", "phone.notifications").put("source", "android")
            .put("event", event).put("state", state).put("at", at)
            .put("instance", notice.id).put("revision", ++notice.revision)
    }
}

class PaNotificationCounter : NotificationListenerService() {
    companion object {
        /**
         * Ask the system to connect a listener that has access but was left unbound, as can happen after an
         * app update. A rebind alone is ignored unless the listener was unbound on request, so do both.
         */
        fun reconnect(context: Context) {
            val component = ComponentName(context, PaNotificationCounter::class.java)
            if (Build.VERSION.SDK_INT >= 34) requestUnbind(component)
            if (Build.VERSION.SDK_INT >= 24) requestRebind(component)
        }
    }

    private val notices = NotificationReports()

    override fun onListenerConnected() {
        EdgeNode.listener = this
        if (EdgeNode.current?.allowed("phone.notifications") == true) {
            notices.reset(activeNotifications?.map { it.key }.orEmpty())
        } else notices.reset()
        EdgeNode.current?.refreshLive()
    }

    override fun onListenerDisconnected() {
        if (EdgeNode.listener === this) EdgeNode.listener = null
        notices.reset()
    }

    override fun onDestroy() {
        onListenerDisconnected()
        super.onDestroy()
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        deliver(sbn, removed = true)
    }

    private fun deliver(sbn: StatusBarNotification, removed: Boolean) {
        val node = EdgeNode.current
        if (node == null || !node.allowed("phone.notifications")) {
            notices.reset()
            return
        }
        if (sbn.packageName == packageName) return
        val report = notices.record(sbn.edgeNotification(), removed)
        node.event("phone.notifications", report.getString("event"), report)
        node.refreshLive()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        deliver(sbn, removed = false)
        val prefs = settings(this)
        if (sbn.packageName == packageName || !prefs.getBoolean("notifications", false)) return
        val today = day()
        val count = if (prefs.getString("day", null) == today) prefs.getInt("count", 0) else 0
        prefs.edit().putString("day", today).putInt("count", count + 1).apply()
    }
}

internal class DeviceSignals(private val activity: MainActivity) {
    private val prefs by lazy { settings(activity) }
    private val sensors get() = activity.getSystemService(SensorManager::class.java)
    private val sources = listOf("notifications", "location", "steps", "usage")

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(sources.associateWith { source ->
                mapOf("enabled" to enabled(source), "allowed" to allowed(source), "supported" to supported(source))
            })
            "configure" -> {
                val source = call.argument<String>("source")
                if (source == null || source !in sources) { result.success(null); return }
                val on = call.argument<Boolean>("enabled") == true
                val edit = prefs.edit().putBoolean(source, on)
                if (!on && source == "notifications") edit.remove("day").remove("count")
                if (!on && source == "steps") edit.remove("stepBaseline").remove("stepPending")
                edit.apply()
                if (on && supported(source) && !allowed(source)) request(source)
                result.success(null)
            }
            "sample" -> {
                val source = call.arguments as String
                if (!activity.hasWindowFocus() || !enabled(source) || !allowed(source)) result.success(null)
                else sample(source, result)
            }
            "ack" -> {
                val id = call.argument<String>("id")
                if (call.argument<String>("source") == "steps" && id == prefs.getString("stepPending", null)) {
                    prefs.edit().remove("stepPending").apply()
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun enabled(source: String) = prefs.getBoolean(source, false)
    private fun supported(source: String) = source != "steps" || sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER) != null

    @Suppress("DEPRECATION")
    private fun allowed(source: String): Boolean = when (source) {
        "notifications" -> {
            val component = ComponentName(activity, PaNotificationCounter::class.java)
            if (Build.VERSION.SDK_INT >= 27) {
                activity.getSystemService(NotificationManager::class.java).isNotificationListenerAccessGranted(component)
            } else {
                Settings.Secure.getString(activity.contentResolver, "enabled_notification_listeners")
                    ?.split(':')?.map(ComponentName::unflattenFromString)?.contains(component) == true
            }
        }
        "location" -> activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        "steps" -> supported(source) && (Build.VERSION.SDK_INT < 29 ||
            activity.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED)
        "usage" -> activity.getSystemService(AppOpsManager::class.java).checkOpNoThrow(
            AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), activity.packageName,
        ) == AppOpsManager.MODE_ALLOWED
        else -> false
    }

    private fun request(source: String) {
        when (source) {
            "notifications" -> activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
            "usage" -> activity.startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
            "location" -> activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION), 7201)
            "steps" -> if (Build.VERSION.SDK_INT >= 29) {
                activity.requestPermissions(arrayOf(Manifest.permission.ACTIVITY_RECOGNITION), 7202)
            }
        }
    }

    private fun sample(source: String, result: MethodChannel.Result) {
        val now = System.currentTimeMillis()
        val today = day()
        when (source) {
            "notifications" -> {
                val count = if (prefs.getString("day", null) == today) prefs.getInt("count", 0) else 0
                result.success(mapOf("id" to "$today-$count", "value" to count, "at" to now))
            }
            "location" -> {
                val manager = activity.getSystemService(LocationManager::class.java)
                val location = try { manager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }
                    catch (_: SecurityException) { null }
                if (location == null || now - location.time > 600_000 || !allowed(source)) {
                    result.success(null)
                } else {
                    val lat = round(location.latitude * 100) / 100
                    val lon = round(location.longitude * 100) / 100
                    result.success(mapOf("id" to "${location.time}", "latitude" to lat, "longitude" to lon, "at" to location.time))
                }
            }
            "usage" -> {
                val start = Calendar.getInstance().apply {
                    set(Calendar.HOUR_OF_DAY, 0)
                    set(Calendar.MINUTE, 0)
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }.timeInMillis
                val manager = activity.getSystemService(UsageStatsManager::class.java)
                val milliseconds = manager.queryAndAggregateUsageStats(start, now).values.sumOf { it.totalTimeInForeground }
                val minutes = milliseconds.coerceIn(0, now - start) / 60_000
                result.success(mapOf("id" to "$today-$minutes", "value" to minutes, "at" to now))
            }
            "steps" -> sampleSteps(result)
        }
    }

    private fun sampleSteps(result: MethodChannel.Result) {
        val pending = prefs.getString("stepPending", null)
        if (pending != null) {
            result.success(mapOf("id" to pending, "value" to prefs.getInt("stepDelta", 0),
                "from" to prefs.getLong("stepFrom", 0), "at" to prefs.getLong("stepAt", 0)))
            return
        }
        val sensor = sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
        if (sensor == null) { result.success(null); return }
        var done = false
        val listener = object : SensorEventListener {
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
            override fun onSensorChanged(event: SensorEvent) {
                if (done) return
                done = true
                sensors.unregisterListener(this)
                if (!enabled("steps") || !allowed("steps") || !activity.hasWindowFocus()) {
                    result.success(null)
                    return
                }
                val now = System.currentTimeMillis()
                val count = event.values[0].toInt()
                val boot = Settings.Global.getInt(activity.contentResolver, Settings.Global.BOOT_COUNT, -1)
                val old = if (prefs.getInt("stepBoot", -2) == boot) prefs.getInt("stepBaseline", -1) else -1
                val from = prefs.getLong("stepAt", 0)
                val edit = prefs.edit().putInt("stepBaseline", count).putLong("stepAt", now).putInt("stepBoot", boot)
                val data = if (old >= 0 && count > old) {
                    val id = "$from-$count"
                    edit.putString("stepPending", id).putInt("stepDelta", count - old).putLong("stepFrom", from)
                    mapOf("id" to id, "value" to count - old, "from" to from, "at" to now)
                } else null
                edit.apply()
                result.success(data)
            }
        }
        sensors.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_NORMAL)
        Handler(Looper.getMainLooper()).postDelayed({
            if (!done) {
                done = true
                sensors.unregisterListener(listener)
                result.success(null)
            }
        }, 3000)
    }

    companion object {
        fun clear(context: Context) { settings(context).edit().clear().apply() }
    }
}
