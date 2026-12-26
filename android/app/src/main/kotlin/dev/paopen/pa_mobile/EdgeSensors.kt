package dev.paopen.pa_mobile

import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.app.NotificationManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.*
import com.google.android.gms.common.GoogleApiAvailability
import dev.paopen.sense.LiveActivities
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal fun edgeJson(vararg fields: Pair<String, Any?>) = JSONObject().apply {
    for ((key, value) in fields) put(key, value ?: JSONObject.NULL)
}

internal val streams = mapOf(
    "media" to AudioManager.STREAM_MUSIC, "ring" to AudioManager.STREAM_RING,
    "alarm" to AudioManager.STREAM_ALARM, "notification" to AudioManager.STREAM_NOTIFICATION,
    "voice" to AudioManager.STREAM_VOICE_CALL, "system" to AudioManager.STREAM_SYSTEM,
)

@SuppressLint("MissingPermission")
@Suppress("DEPRECATION")
internal class EdgeSensors(private val context: Context, private val allowed: (String) -> Boolean) {
    private val manager = context.getSystemService(SensorManager::class.java)
    private val audio = context.getSystemService(AudioManager::class.java)
    private val types = mapOf(
        Sensor.TYPE_ACCELEROMETER to "accelerometer", Sensor.TYPE_GYROSCOPE to "gyroscope",
        Sensor.TYPE_GRAVITY to "gravity", Sensor.TYPE_MAGNETIC_FIELD to "magnetic",
        Sensor.TYPE_LIGHT to "light", Sensor.TYPE_PROXIMITY to "proximity", Sensor.TYPE_PRESSURE to "pressure",
        Sensor.TYPE_ROTATION_VECTOR to "rotation", Sensor.TYPE_AMBIENT_TEMPERATURE to "temperature",
        Sensor.TYPE_RELATIVE_HUMIDITY to "humidity", Sensor.TYPE_LINEAR_ACCELERATION to "linear_acceleration",
        Sensor.TYPE_GAME_ROTATION_VECTOR to "game_rotation", Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR to "geomagnetic_rotation",
    )
    private val hardware = buildMap {
        types.forEach { (type, name) ->
            manager.getDefaultSensor(type)?.let { put("phone.sensor.$name", it) }
        }
        manager.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)?.let { put("phone.steps", it) }
    }
    val entities = buildSet {
        addAll(setOf("phone.battery","phone.charging","phone.screen","phone.locked","phone.network",
            "phone.volume","phone.audio_output","phone.dnd","phone.storage","phone.timezone",
            "phone.notifications","phone.app_usage","phone.foreground_app",LiveActivities.ENTITY))
        val pm = context.packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_WIFI)) add("phone.wifi")
        if (pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH)) add("phone.bluetooth")
        if (pm.hasSystemFeature(PackageManager.FEATURE_LOCATION)) add("phone.location")
        if (Build.VERSION.SDK_INT >= 28) add("phone.screen_time")
        if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) == 0) add("phone.activity")
        addAll(hardware.keys)
    }
    @Volatile var activity: JSONObject? = null
    private val usage = context.getSystemService(UsageStatsManager::class.java)

    private fun checkAccess(entity: String) {
        check(entity in entities) { "unsupported" }
        check(allowed(entity)) { "permission_denied" }
        if (entity == "phone.location" || entity == "phone.wifi") {
            check(PaRuntime.visibleActivity != null || Build.VERSION.SDK_INT < 29 ||
                allowed("background_location")) { "foreground_required" }
        }
    }

    /** Samples stop with the request. Raw high-rate data is never broadcast or stored here. */
    fun sample(entity: String, options: JSONObject, single: Boolean = false): JSONArray {
        checkAccess(entity)
        val sensor = hardware[entity] ?: error("not_a_sensor")
        val data = JSONArray()
        val hz = options.optInt("hz",20).coerceIn(1,100)
        val duration = if (single) 3000 else options.optLong("duration",1000).coerceIn(1,10000)
        val done = CountDownLatch(1)
        var open = true
        val listener = object : SensorEventListener {
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
            override fun onSensorChanged(event: SensorEvent) {
                synchronized(data) {
                    if (!open) return
                    val at = System.currentTimeMillis() - (SystemClock.elapsedRealtimeNanos() - event.timestamp) / 1_000_000
                    val value = if (event.values.size == 1) event.values[0] else JSONArray(event.values)
                    data.put(edgeJson("at" to at, "value" to value, "accuracy" to event.accuracy))
                    if (single || data.length() >= 1000) {
                        open = false
                        done.countDown()
                    }
                }
            }
        }
        check(manager.registerListener(listener,sensor,1_000_000 / hz, Handler(Looper.getMainLooper()))) { "unavailable" }
        try {
            done.await(duration, TimeUnit.MILLISECONDS)
        } finally {
            synchronized(data) { open = false }
            manager.unregisterListener(listener)
        }
        checkAccess(entity)
        check(data.length() > 0) { "sensor_timeout" }
        return data
    }

    private fun location(): Location {
        val locations = context.getSystemService(LocationManager::class.java)
        val providers = listOf(LocationManager.GPS_PROVIDER,LocationManager.NETWORK_PROVIDER)
            .filter { locations.isProviderEnabled(it) }
        check(providers.isNotEmpty()) { "location_off" }
        val recent = providers.mapNotNull { locations.getLastKnownLocation(it) }.maxByOrNull { it.elapsedRealtimeNanos }
        val age = recent?.let { (SystemClock.elapsedRealtimeNanos() - it.elapsedRealtimeNanos) / 1_000_000 }
        if (recent != null && age!! in 0..30_000L) return recent
        val ready = CountDownLatch(1)
        var fix: Location? = null
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) { fix = location; ready.countDown() }
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
            override fun onProviderEnabled(provider: String) = Unit
            override fun onProviderDisabled(provider: String) = Unit
        }
        try {
            providers.forEach { locations.requestSingleUpdate(it,listener,Looper.getMainLooper()) }
            ready.await(8,TimeUnit.SECONDS)
        } finally { locations.removeUpdates(listener) }
        val current = fix ?: recent ?: error("no_location")
        check(SystemClock.elapsedRealtimeNanos() - current.elapsedRealtimeNanos <= 600_000_000_000L) { "location_stale" }
        return current
    }

    private fun usage(entity: String, now: Long): Any {
        val start = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY,0); set(Calendar.MINUTE,0); set(Calendar.SECOND,0); set(Calendar.MILLISECOND,0)
        }.timeInMillis
        if (entity == "phone.app_usage") {
            val values = usage.queryAndAggregateUsageStats(start,now) ?: error("usage_unavailable")
            return JSONObject(values.filterValues { it.totalTimeInForeground > 0 }
                .mapValues { it.value.totalTimeInForeground.coerceAtMost(now - start) })
        }
        val events = usage.queryEvents(start - 86_400_000L,now) ?: error("usage_unavailable")
        val event = UsageEvents.Event()
        var active: String? = null
        var on: Long? = null
        var elapsed = 0L
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            when (event.eventType) {
                UsageEvents.Event.MOVE_TO_FOREGROUND -> active = event.packageName
                UsageEvents.Event.SCREEN_INTERACTIVE -> on = event.timeStamp.coerceAtLeast(start)
                UsageEvents.Event.SCREEN_NON_INTERACTIVE -> {
                    on?.let { if (event.timeStamp > it) elapsed += event.timeStamp-it }
                    on = null
                }
            }
        }
        if (entity == "phone.foreground_app") return active ?: error("usage_unavailable")
        return elapsed + (on?.let { now-it } ?: 0L)
    }

    fun read(entity: String): JSONObject {
        checkAccess(entity)
        var at = System.currentTimeMillis()
        var attr = JSONObject()
        val value: Any = when(entity) {
            "phone.battery", "phone.charging" -> {
                val i = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: error("no_battery")
                val plug = i.getIntExtra(BatteryManager.EXTRA_PLUGGED,0)
                val status = i.getIntExtra(BatteryManager.EXTRA_STATUS,-1)
                if (entity == "phone.charging") {
                    attr.put("plug",plug).put("status",status)
                    status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
                } else {
                    attr.put("unit","%").put("temperatureC",i.getIntExtra(BatteryManager.EXTRA_TEMPERATURE,0)/10.0)
                        .put("health",i.getIntExtra(BatteryManager.EXTRA_HEALTH,0))
                    val level = i.getIntExtra(BatteryManager.EXTRA_LEVEL,-1)
                    val scale = i.getIntExtra(BatteryManager.EXTRA_SCALE,100)
                    check(level >= 0 && scale > 0) { "no_battery" }
                    level * 100 / scale
                }
            }
            "phone.screen" -> if (context.getSystemService(PowerManager::class.java).isInteractive) "on" else "off"
            "phone.locked" -> context.getSystemService(KeyguardManager::class.java).isDeviceLocked
            "phone.network" -> {
                val manager = context.getSystemService(ConnectivityManager::class.java)
                val net = manager.getNetworkCapabilities(manager.activeNetwork)
                attr.put("validated",net?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true)
                when {
                    net == null -> "offline"
                    net.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                    net.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                    net.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                    net.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                    else -> "other"
                }
            }
            "phone.wifi" -> {
                val info = context.getSystemService(WifiManager::class.java).connectionInfo
                if (info.networkId < 0) "disconnected" else {
                    attr.put("rssi",info.rssi).put("frequency",info.frequency)
                    check(info.ssid != "<unknown ssid>") { "ssid_unavailable" }
                    info.ssid.trim('"')
                }
            }
            "phone.bluetooth" -> {
                val manager = context.getSystemService(BluetoothManager::class.java)
                val adapter = manager.adapter ?: error("unsupported")
                attr.put("gatt",JSONArray(manager.getConnectedDevices(BluetoothProfile.GATT).map { it.name ?: "BLE" }))
                attr.put("headset",adapter.getProfileConnectionState(BluetoothProfile.HEADSET))
                attr.put("a2dp",adapter.getProfileConnectionState(BluetoothProfile.A2DP))
                adapter.isEnabled
            }
            "phone.volume" -> JSONObject(streams.mapValues { audio.getStreamVolume(it.value) })
            "phone.audio_output" -> JSONArray(audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type })
            "phone.dnd" -> context.getSystemService(NotificationManager::class.java).currentInterruptionFilter
            "phone.storage" -> StatFs(context.filesDir.absolutePath).run { attr.put("totalBytes",totalBytes); availableBytes }
            "phone.timezone" -> TimeZone.getDefault().id
            "phone.notifications" -> JSONArray(EdgeNode.listener?.activeNotifications
                ?.filter { it.packageName != context.packageName }?.take(100)?.map { it.edgeNotification() }
                ?: error("listener_unavailable"))
            LiveActivities.ENTITY -> (EdgeNode.listener ?: error("listener_unavailable")).liveActivities()
            "phone.app_usage","phone.foreground_app","phone.screen_time" -> {
                attr.put("unit",if (entity == "phone.foreground_app") "last_foreground" else "ms")
                usage(entity,at)
            }
            "phone.activity" -> {
                val current = activity ?: error("activity_pending")
                at = current.getLong("at")
                check(System.currentTimeMillis()-at < 300_000) { "activity_stale" }
                attr.put("confidence",current.getInt("confidence"))
                current.getString("activity")
            }
            "phone.location" -> {
                val loc = location()
                at = loc.time
                attr.put("provider",loc.provider).put("accuracy",if (loc.hasAccuracy()) loc.accuracy else JSONObject.NULL)
                if (loc.hasSpeed()) attr.put("speed",loc.speed)
                if (loc.hasAltitude()) attr.put("altitude",loc.altitude)
                edgeJson("latitude" to loc.latitude,"longitude" to loc.longitude)
            }
            else -> {
                val sample = sample(entity,JSONObject(),true).getJSONObject(0)
                at = sample.getLong("at")
                attr.put("accuracy",sample.getInt("accuracy"))
                if (entity == "phone.steps") attr.put("since","boot")
                sample.get("value")
            }
        }
        checkAccess(entity)
        return edgeJson("entity" to entity,"state" to value,"attributes" to attr,"at" to at,"source" to "android")
    }
}
