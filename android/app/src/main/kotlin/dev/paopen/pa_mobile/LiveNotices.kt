package dev.paopen.pa_mobile

import android.app.Notification
import android.os.Build
import android.os.Bundle
import android.service.notification.StatusBarNotification
import android.widget.RemoteViews
import dev.paopen.sense.LiveActivities
import org.json.JSONArray
import org.json.JSONObject

private val customViews = listOf("miui.focus.rv","miui.focus.rvBar")

/** Text, numbers and nested bundles only. One value that cannot be read must not hide the others. */
@Suppress("DEPRECATION")
private fun Bundle.plain(depth: Int = 0, accept: (String) -> Boolean = { true }): JSONObject = JSONObject().also { out ->
    if (depth < 6) for (name in keySet()) if (accept(name))
        runCatching { plain(get(name),depth) }.getOrNull()?.let { out.put(name,it) }
}

private fun plain(value: Any?, depth: Int): Any? = when (value) {
    is Bundle -> value.plain(depth + 1)
    is CharSequence -> value.toString().take(4000)
    is Int, is Long -> value
    is Number -> value.toDouble().takeIf(Double::isFinite)
    is Array<*> -> JSONArray(value.take(20).mapNotNull { plain(it,depth) })
    is List<*> -> JSONArray(value.take(20).mapNotNull { plain(it,depth) })
    else -> null
}

@Suppress("DEPRECATION")
private fun Bundle.drawsItself(depth: Int = 0): Boolean = depth < 6 && keySet().any { name ->
    when (val value = runCatching { get(name) }.getOrNull()) {
        is RemoteViews -> true
        is Bundle -> LiveActivities.isBundleKey(name) && value.drawsItself(depth + 1)
        else -> false
    }
}

@Suppress("DEPRECATION")
private val Notification.drawsItself get() = contentView != null || bigContentView != null || extras.drawsItself()

private val Notification.media get() = category == Notification.CATEGORY_TRANSPORT ||
    extras.containsKey(Notification.EXTRA_MEDIA_SESSION)

private fun StatusBarNotification.liveSource(): String? {
    val extras = notification.extras ?: return null
    return when {
        LiveActivities.focusKeys.any(extras::containsKey) || customViews.any(extras::containsKey) -> "miui.focus"
        Build.VERSION.SDK_INT >= 36 && (notification.flags and Notification.FLAG_PROMOTED_ONGOING != 0 ||
            extras.getBoolean(Notification.EXTRA_REQUEST_PROMOTED_ONGOING)) -> "android.live_update"
        notification.category == Notification.CATEGORY_NAVIGATION -> "navigation"
        else -> null
    }
}

/** Null for an ordinary notification. */
internal fun StatusBarNotification.liveActivity(): JSONObject? {
    val extras = notification.extras ?: return null
    if (notification.flags and Notification.FLAG_GROUP_SUMMARY != 0 || notification.media) return null
    val standard = liveSource()
    val card = if (standard == "miui.focus") null else LiveActivities.card(extras.plain(accept = LiveActivities::isBundleKey))
    // Some makers keep a finished card on screen for up to an hour.
    if (card?.ended == true) return null
    val source = card?.source ?: standard ?: return null
    fun text(key: String) = extras.getCharSequence(key)?.toString()?.take(500)
    val payload = LiveActivities.focusKeys.firstNotNullOfOrNull { extras.getString(it) }
    val fields = card?.fields ?: payload?.let(LiveActivities::fields).orEmpty()
    val extra = buildList {
        text(Notification.EXTRA_SUB_TEXT)?.let(::add)
        text(Notification.EXTRA_SUMMARY_TEXT)?.let(::add)
        extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.take(5)?.forEach { line -> line?.let { add(it.toString().take(200)) } }
        if (Build.VERSION.SDK_INT >= 36) notification.shortCriticalText?.let(::add)
    }
    val max = extras.getInt(Notification.EXTRA_PROGRESS_MAX)
    return LiveActivities.item(
        key, packageName, postTime, source, text(Notification.EXTRA_TITLE),
        text(Notification.EXTRA_BIG_TEXT) ?: text(Notification.EXTRA_TEXT), fields, extra,
        customView = customViews.any(extras::containsKey) || card != null && notification.drawsItself,
        progress = if (max > 0) (extras.getInt(Notification.EXTRA_PROGRESS) * 100L / max).toInt() else null,
    )
}

/** One malformed notification must not hide the others. */
internal fun PaNotificationCounter.liveActivities() = JSONArray(
    (activeNotifications ?: error("listener_unavailable"))
        .filter { it.packageName != packageName }
        .sortedByDescending { it.postTime }
        .mapNotNull { runCatching { it.liveActivity() }.getOrNull() }
        .take(8))
