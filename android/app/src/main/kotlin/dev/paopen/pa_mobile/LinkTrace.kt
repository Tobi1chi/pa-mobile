package dev.paopen.pa_mobile

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.SystemClock
import androidx.core.content.edit
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** Bounded replay on the next authenticated hello, even if the edge node is disabled. */
internal class LinkTrace(private val app: Context) {
    private val prefs = app.getSharedPreferences("pa_link", Context.MODE_PRIVATE)
    private var events = JSONArray(prefs.getString("events", "[]"))
    private var owner = prefs.getString("owner", null)
    private var firstBind = true
    private var failure = prefs.getString("failure", null)
    private var exit = prefs.getString("exit", null)

    @Synchronized
    fun bind(scope: String) {
        if (scope != owner) {
            clear()
            owner = scope
            prefs.edit {
                putString("owner", scope)
                putLong("since", System.currentTimeMillis())
            }
        } else if (firstBind && Build.VERSION.SDK_INT >= 30) {
            val exit = runCatching {
                app.getSystemService(ActivityManager::class.java)
                    .getHistoricalProcessExitReasons(app.packageName, 0, 1).firstOrNull()
            }.getOrNull()
            if (exit != null && exit.timestamp > prefs.getLong("since", 0)) {
                add("process_exit", code = exit.reason, at = exit.timestamp)
                prefs.edit { putLong("since", exit.timestamp) }
            }
        }
        firstBind = false
        add("bound")
    }

    @Synchronized
    fun clear() {
        owner = null
        events = JSONArray()
        failure = null
        exit = null
        prefs.edit { clear() }
    }

    @Synchronized
    fun add(kind: String, path: String? = null, attempt: Int? = null, delay: Long? = null,
            code: Int? = null, at: Long = System.currentTimeMillis()) {
        if (owner == null) return
        val event = JSONObject().put("id", UUID.randomUUID().toString()).put("at", at).put("kind", kind)
            .put("path", path).put("attempt", attempt).put("delayMs", delay).put("code", code)
            .put("elapsed", SystemClock.elapsedRealtime())
        // Don't evict the first failure or last process death during hours of retries.
        val id = event.getString("id")
        if (kind == "online") failure = null
        if (kind == "process_exit") exit = id
        if (failure == null && (kind.endsWith("_error") || kind.endsWith("_timeout") ||
                kind in setOf("offline","ws_close","socket_close","service_denied","timeout","probe","send"))) {
            failure = id
        }
        if (events.length() >= 64) {
            events.remove((0 until events.length()).first {
                val key = events.getJSONObject(it).getString("id")
                key != failure && key != exit
            })
        }
        events.put(event)
        prefs.edit {
            putString("events", events.toString())
            putString("failure", failure)
            putString("exit", exit)
        }
    }

    @Synchronized
    fun hello(path: String) = edgeJson("runtime" to "kotlin", "version" to BuildConfig.VERSION_NAME,
        "build" to BuildConfig.VERSION_CODE, "path" to path, "events" to JSONArray(events.toString()))
}
