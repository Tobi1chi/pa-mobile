package dev.paopen.pa_mobile

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.service.notification.StatusBarNotification
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.ActivityRecognitionResult
import com.google.android.gms.location.DetectedActivity

internal fun StatusBarNotification.edgeNotification() = edgeJson(
    "key" to key, "app" to packageName, "at" to postTime, "clearable" to isClearable,
    "title" to notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.take(300),
    "text" to (notification.extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
        ?: notification.extras.getCharSequence(Notification.EXTRA_TEXT))?.toString()?.take(2048),
)

class EdgeBoot : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val prefs = context.getSharedPreferences("pa_sync", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("paired", false)) return
        if (intent.action in setOf(Intent.ACTION_BOOT_COMPLETED,Intent.ACTION_MY_PACKAGE_REPLACED)) {
            // Android can defer foreground service launch for a restricted application.
            val native = prefs.contains("native")
            if (native) {
                NativeSyncWorker.schedule(context)
                val origin = if (intent.action == Intent.ACTION_BOOT_COMPLETED) "boot" else "upgrade"
                PaRuntime.runtime(context).trace.add(origin)
            }
            runCatching { PaSyncService.start(context) }.onFailure {
                if (native) PaRuntime.runtime(context).trace.add("service_denied")
            }
        }
    }
}

class EdgeActivityReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val result = ActivityRecognitionResult.extractResult(intent) ?: return
        val activity = result.mostProbableActivity
        val name = when (activity.type) {
            DetectedActivity.ON_FOOT -> "on_foot"
            DetectedActivity.WALKING -> "walking"
            DetectedActivity.RUNNING -> "running"
            DetectedActivity.ON_BICYCLE -> "cycling"
            DetectedActivity.IN_VEHICLE -> "in_vehicle"
            DetectedActivity.STILL -> "still"
            DetectedActivity.TILTING -> "tilting"
            else -> "unknown"
        }
        val node = EdgeNode.current ?: return
        if (intent.action != node.scope || !node.allowed("phone.activity")) return
        node.sensors.activity = edgeJson("activity" to name,"confidence" to activity.confidence,"at" to result.time)
        node.refresh("phone.activity")
    }
}

@SuppressLint("MissingPermission")
internal class EdgeEvents(private val context: Context, private val node: EdgeNode) : BroadcastReceiver() {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val audio = context.getSystemService(AudioManager::class.java)
    private val output = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = node.refresh("phone.audio_output")
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = node.refresh("phone.audio_output")
    }
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = changed()
        override fun onLost(network: Network) = changed()
        private fun changed() {
            node.refresh("phone.network")
            node.refresh("phone.wifi")
        }
    }
    private var watching = false
    private var activity: PendingIntent? = null
    @Synchronized
    fun start() {
        if (watching) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            if (Build.VERSION.SDK_INT < 24) addAction(ConnectivityManager.CONNECTIVITY_ACTION)
            addAction(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
            addAction(BluetoothDevice.ACTION_ACL_CONNECTED)
            addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED)
        }
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(this,filter,Context.RECEIVER_NOT_EXPORTED)
        else context.registerReceiver(this,filter)
        if (Build.VERSION.SDK_INT >= 24) connectivity.registerDefaultNetworkCallback(network)
        audio.registerAudioDeviceCallback(output,Handler(Looper.getMainLooper()))
        watching = true
    }

    @Synchronized
    fun activity(enabled: Boolean) {
        if (enabled && activity == null) {
            val intent = Intent(context,EdgeActivityReceiver::class.java).setAction(node.scope)
            val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val pending = PendingIntent.getBroadcast(context,0,intent,PendingIntent.FLAG_UPDATE_CURRENT or mutable)
            activity = pending
            ActivityRecognition.getClient(context).requestActivityUpdates(30_000L,pending)
                .addOnFailureListener { node.lastError = "activity_unavailable" }
        } else if (!enabled) {
            activity?.let { pending ->
                ActivityRecognition.getClient(context).removeActivityUpdates(pending)
                pending.cancel()
            }
            activity = null
            node.sensors.activity = null
        }
    }

    @Synchronized
    fun stop() {
        if (!watching) return
        context.unregisterReceiver(this)
        if (Build.VERSION.SDK_INT >= 24) connectivity.unregisterNetworkCallback(network)
        audio.unregisterAudioDeviceCallback(output)
        activity(false)
        watching = false
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> {
                if (!context.getSystemService(PowerManager::class.java).isDeviceIdleMode) node.scheduleChanged()
            }
            ConnectivityManager.CONNECTIVITY_ACTION -> {
                node.refresh("phone.network")
                node.refresh("phone.wifi")
            }
            Intent.ACTION_SCREEN_ON, Intent.ACTION_SCREEN_OFF, Intent.ACTION_USER_PRESENT -> {
                if (intent.action == Intent.ACTION_SCREEN_ON) node.scheduleChanged()
                node.refresh("phone.screen")
                node.refresh("phone.locked")
            }
            Intent.ACTION_BATTERY_CHANGED -> {
                node.refresh("phone.battery")
                node.refresh("phone.charging")
            }
            Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED -> {
                node.scheduleChanged()
                node.refresh("phone.timezone")
            }
            NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED -> node.refresh("phone.dnd")
            BluetoothDevice.ACTION_ACL_CONNECTED, BluetoothDevice.ACTION_ACL_DISCONNECTED -> {
                val name = if (intent.action == BluetoothDevice.ACTION_ACL_CONNECTED)
                    "bluetooth.connected" else "bluetooth.disconnected"
                node.event("phone.bluetooth",name,edgeJson("at" to System.currentTimeMillis()))
                node.refresh("phone.bluetooth")
            }
        }
    }
}
