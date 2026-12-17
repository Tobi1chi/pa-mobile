package dev.paopen.pa_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.time.Instant

/** Mirrors the in-app tier and tap semantics, including the per-install notification guard. */
internal class NativeNotices(private val app: Context) {
    private val manager = app.getSystemService(NotificationManager::class.java)
    private fun id(key: String) = key.fold(0x811c9dc5.toInt()) { hash, c ->
        ((hash xor c.code) * 0x01000193) and 0x7fffffff
    }

    fun cancel(key: String) = manager.cancel(id(key))

    private fun time(raw: String): Long? =
        if (raw.isBlank()) null else Instant.parse(raw).toEpochMilli()

    fun show(db: NativeInbox, item: JSONObject) {
        if (!manager.areNotificationsEnabled()) return
        val now = System.currentTimeMillis()
        val key = item.getString("key")
        val approval = item.getString("t") == "approval"
        val age = now - (time(item.optString("at")) ?: now)
        val expires = time(item.optString(if (approval) "expiresAt" else "callExpiresAt"))
        if (age > 3600000 || expires != null && expires <= now) return
        val gentle = !approval && expires != null && item.optString("callTone") != "urgent"
        if (gentle && (db.meta("ui.call-frequency") == "0" ||
            (time(db.meta("ui.pause-gentle-until").orEmpty()) ?: 0L) > now)) return
        val prefs = JSONObject(db.meta("notify.prefs") ?: "{}")
        var tier = when {
            approval -> 3
            item.optString("kind") == "reply" -> 2
            else -> item.optInt("tier")
        }
        if (tier == 4 && (age > 300000 || !prefs.optBoolean("call", true))) tier = 3
        if (tier == 3 && !prefs.optBoolean("ring", true)) tier = 2
        if (tier < 2 || tier == 2 && !prefs.optBoolean("silent", true)) return
        val call = tier == 4
        val group = if (call && gentle) "gentle" else tier.toString()
        val choice = if (tier == 2) "silent" else db.meta("ui.sound.$group")?.takeUnless { it == "pack" }
        val packed = if (choice != null) null else
            PackSoundProvider.resolve(app, group, db.meta("pack.sound.$group"))
        val tone = choice ?: when {
            packed != null -> "pack"
            call && gentle -> "chime"
            call -> "alarm"
            else -> "bell"
        }
        val vibrate = tier > 2 && db.meta("ui.sound.vibrate") != "false"
        val prefix = when (tier) { 4 -> "pa_call"; 3 -> "pa_ring"; else -> "pa_silent" }
        val channel = "${prefix}_${group}_${tone}_${if (vibrate) "v" else "n"}"
        val sound = if (tone == "silent") null else packed ?: Uri.parse("android.resource://${app.packageName}/raw/pa_$tone")
        if (Build.VERSION.SDK_INT >= 26) {
            val importance = if (tier == 2) NotificationManager.IMPORTANCE_LOW else NotificationManager.IMPORTANCE_HIGH
            val name = if (call) "来电" else if (tier == 3) "提醒" else "通知"
            manager.createNotificationChannel(NotificationChannel(channel, name, importance).apply {
                setSound(sound, AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
                enableVibration(vibrate)
            })
        }
        val notificationId = id(key)
        val payload = edgeJson("key" to key, "approval" to approval, "call" to call,
            "guard" to PaRuntime.notificationGuard(app), "until" to (expires ?: now + 60000))
        fun tap(action: String? = null): PendingIntent {
            val intent = Intent(app, MainActivity::class.java)
                .setAction(if (action == null) "SELECT_NOTIFICATION" else "SELECT_FOREGROUND_NOTIFICATION")
                .putExtra("payload", payload.toString()).putExtra("notificationId", notificationId)
                .putExtra("actionId", action)
            return PendingIntent.getActivity(app, notificationId xor (action?.hashCode() ?: 0), intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        val agent = db.meta("ui.agentName") ?: db.meta("agent.name") ?: "PA"
        val title = if (approval) item.optString("title").ifBlank { "$agent 等你" } else agent
        val body = item.optString(if (approval) "body" else "text")
        val builder = NotificationCompat.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_pa_notification).setContentTitle(title).setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body)).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(tap()).setOngoing(call).setAutoCancel(!call).setOnlyAlertOnce(true)
            .setCategory(when { call -> Notification.CATEGORY_CALL; approval -> Notification.CATEGORY_REMINDER; else -> Notification.CATEGORY_MESSAGE })
            .setPriority(if (tier == 2) NotificationCompat.PRIORITY_LOW else NotificationCompat.PRIORITY_HIGH)
            .setSound(sound).setVibrate(if (vibrate) longArrayOf(0, 250) else null)
        if (call) builder.setFullScreenIntent(tap(), true)
        if (expires != null || call) builder.setTimeoutAfter(expires?.minus(now) ?: 60000)
        if (tier > 2) {
            val buttons = item.optJSONArray("buttons")
            for (i in 0 until minOf(buttons?.length() ?: 0, if (approval) 2 else 3)) {
                val button = buttons!!.getJSONObject(i)
                builder.addAction(0, button.getString("label"), tap("btn:" + button.getString("id")))
            }
            if (approval) builder.addAction(0, "看全文", tap("open"))
        }
        manager.notify(notificationId, builder.build())
    }
}
