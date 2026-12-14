package dev.paopen.pa_mobile

import android.Manifest.permission as P
import android.app.AppOpsManager
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build.VERSION.SDK_INT
import android.provider.Settings

/** Android access and the user's per-pairing grants are independent. */
internal class EdgePermissions(private val context: Context) {
    val base = setOf("runtime", "script", "watch", "storage", "files", "sqlite", "http", "report", "wake") +
        if (SDK_INT >= 29) setOf("background_location") else emptySet()
    private fun granted(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    @Suppress("DEPRECATION")
    fun system(id: String): Boolean = when (id) {
        "phone.notifications", "phone.dismiss_notification" -> {
            val component = ComponentName(context, PaNotificationCounter::class.java)
            if (SDK_INT >= 27) context.getSystemService(NotificationManager::class.java)
                .isNotificationListenerAccessGranted(component)
            else Settings.Secure.getString(context.contentResolver,"enabled_notification_listeners")
                ?.split(':')?.map(ComponentName::unflattenFromString)?.contains(component) == true
        }
        "phone.foreground_app", "phone.app_usage", "phone.screen_time" ->
            context.getSystemService(AppOpsManager::class.java).checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), context.packageName
            ) == AppOpsManager.MODE_ALLOWED
        "phone.location" -> granted(P.ACCESS_COARSE_LOCATION)
        "phone.wifi" -> granted(P.ACCESS_FINE_LOCATION)
        "background_location" -> SDK_INT < 29 || granted(P.ACCESS_BACKGROUND_LOCATION)
        "phone.steps", "phone.activity" -> SDK_INT < 29 || granted(P.ACTIVITY_RECOGNITION)
        "phone.bluetooth" -> SDK_INT < 31 || granted(P.BLUETOOTH_CONNECT)
        "phone.notify" -> (SDK_INT < 33 || granted(P.POST_NOTIFICATIONS)) &&
            context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        "phone.set_dnd" -> context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted
        "phone.set_brightness" -> Settings.System.canWrite(context)
        "phone.flashlight" -> granted(P.CAMERA)
        else -> true
    }

    fun request(activity: MainActivity, id: String) {
        val app = Uri.parse("package:"+activity.packageName)
        fun ask(vararg permissions: String) = activity.requestPermissions(permissions, 7290)
        val intent = when (id) {
            "phone.notifications", "phone.dismiss_notification" -> Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
            "phone.foreground_app", "phone.app_usage", "phone.screen_time" -> Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
            "phone.location", "phone.wifi" -> return ask(P.ACCESS_COARSE_LOCATION, P.ACCESS_FINE_LOCATION)
            "background_location" -> {
                check(system("phone.location")) { "location_required" }
                if (SDK_INT == 29) return ask(P.ACCESS_BACKGROUND_LOCATION)
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app)
            }
            "phone.steps", "phone.activity" -> return ask(P.ACTIVITY_RECOGNITION)
            "phone.bluetooth" -> return ask(P.BLUETOOTH_CONNECT)
            "phone.notify" -> {
                if (SDK_INT >= 33 && !granted(P.POST_NOTIFICATIONS)) return ask(P.POST_NOTIFICATIONS)
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app)
            }
            "phone.set_dnd" -> Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)
            "phone.set_brightness" -> Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, app)
            "phone.flashlight" -> return ask(P.CAMERA)
            else -> return
        }
        activity.startActivity(intent)
    }
}
