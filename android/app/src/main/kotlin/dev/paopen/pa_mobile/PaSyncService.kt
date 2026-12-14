package dev.paopen.pa_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

class PaSyncService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }
    private var currentNetwork: Network? = null
    private val checkRoute = Runnable {
        val route = connectivity.activeNetwork
        if (currentNetwork != route) {
            currentNetwork = route
            PaRuntime.networkChanged(this, route != null)
        }
    }
    private val networks = object : ConnectivityManager.NetworkCallback() {
        private fun changed() {
            // Wi-Fi handoff may emit a loss and availability in either order.
            main.removeCallbacks(checkRoute)
            main.postDelayed(checkRoute, 600)
        }
        override fun onAvailable(network: Network) = changed()
        override fun onLost(network: Network) = changed()
        override fun onBlockedStatusChanged(network: Network, blocked: Boolean) = changed()
    }
    private val wake = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED &&
                getSystemService(PowerManager::class.java).isDeviceIdleMode) return
            currentNetwork = connectivity.activeNetwork
            PaRuntime.networkChanged(this@PaSyncService, currentNetwork != null)
        }
    }

    override fun onCreate() {
        super.onCreate()
        currentNetwork = connectivity.activeNetwork
        if (Build.VERSION.SDK_INT >= 24) connectivity.registerDefaultNetworkCallback(networks)
        registerReceiver(wake, IntentFilter().apply {
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(Intent.ACTION_SCREEN_ON)
            if (Build.VERSION.SDK_INT < 24) addAction(ConnectivityManager.CONNECTIVITY_ACTION)
        })
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "主机连接", NotificationManager.IMPORTANCE_LOW).apply {
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                },
            )
        }
        val notification = notification()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        PaRuntime.serviceStarted(this)
        refreshRoute()
        return START_STICKY
    }

    fun refreshRoute() {
        currentNetwork = connectivity.activeNetwork
        PaRuntime.networkChanged(this, currentNetwork != null)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        if (Build.VERSION.SDK_INT >= 24) connectivity.unregisterNetworkCallback(networks)
        unregisterReceiver(wake)
        main.removeCallbacks(checkRoute)
        PaRuntime.serviceStopped(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    fun updateNotification() {
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification())
    }

    @Suppress("DEPRECATION")
    private fun notification(): Notification {
        val tap = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
        else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        return builder
            .setSmallIcon(android.R.drawable.stat_notify_sync_noanim)
            .setContentTitle(PaRuntime.notificationTitle)
            .setContentIntent(tap)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    companion object {
        const val NOTIFICATION_ID = -1
        private const val CHANNEL = "pa_connection"

        fun start(context: Context) {
            val intent = Intent(context, PaSyncService::class.java)
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
            else context.startService(intent)
        }
    }
}
