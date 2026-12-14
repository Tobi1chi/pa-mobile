package dev.paopen.pa_mobile

import android.content.Context
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.json.JSONObject
import java.time.Instant
import java.util.UUID
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Process lifetime owner. Neither Activity attachment nor WorkManager opens a second socket. */
internal class NativeRuntime(private val app: Context, private val edge: EdgeBridge) {
    private val main = Handler(Looper.getMainLooper())
    private val serial = ScheduledThreadPoolExecutor(1).apply { removeOnCancelPolicy = true }
    private val vault = NativeBinding(app)
    private val notices = NativeNotices(app)
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private var channel: MethodChannel? = null
    private var binding: JSONObject? = null
    private var inbox: NativeInbox? = null
    private var foreground = false
    @Volatile private var tunnel: NativeTunnel? = null
    private var sid = ""
    private var welcome: String? = null
    private var phase = "waiting"
    private var stopReason: String? = null
    private var attempt = 0
    private var retryAt: Long? = null
    private var lastError: String? = null
    private var ping: String? = null
    private var pingAt = 0L
    private var lastRx = 0L
    private var rtt: Long? = null
    private var deadline: ScheduledFuture<*>? = null
    private var probe: ScheduledFuture<*>? = null
    private val edgeSync = NativeEdgeSync(edge, serial, ::send)
    private val scope get() = binding?.getString("scope")
    @Volatile var active = false
        private set

    init {
        edge.dirty = {
            serial.execute {
                if (phase == "online") edgeSync.dirty()
                else if (phase == "waiting" && deadline == null) ensureConnected()
            }
        }
        PaCallRuntime.send = { envelope ->
            val owner = tunnel
            serial.execute { if (phase == "online" && tunnel === owner) send(envelope) }
        }
    }

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "dev.paopen.pa_mobile/runtime").also { api ->
            api.setMethodCallHandler { call, result ->
                serial.execute {
                    try {
                        val args = JSONObject(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                        when (call.method) {
                            "packSound" -> {
                                val uri = PackSoundProvider.resolve(app, args.getString("group"), args.getString("path"))
                                main.post { result.success(uri?.toString()) }
                                return@execute
                            }
                            "bind" -> {
                                bind(args, true)
                                foreground = args.optBoolean("foreground")
                                state()
                                welcome?.let { frame(it) }
                                ensureConnected()
                            }
                            "unbind", "handoff" -> {
                                val wasActive = active || app.getSharedPreferences("pa_sync", Context.MODE_PRIVATE).contains("native")
                                vault.clear()
                                close()
                                NativeSyncWorker.cancel(app)
                                if (wasActive && call.method == "unbind") edge.bindNative(null)
                                if (call.method == "handoff") edge.releaseNative()
                                main.post { PaRuntime.nativeStopped() }
                            }
                            else -> command(call.method, args, call.argument<Map<String, String>>("local").orEmpty())
                        }
                        main.post { result.success(null) }
                    } catch (e: Exception) {
                        val code = edgeError(e)
                        main.post { result.error(code, code, null) }
                    }
                }
            }
        }
    }

    private fun command(method: String, args: JSONObject, local: Map<String, String>) {
        check(scope == args.getString("scope")) { "pairing_changed" }
        when (method) {
            "refreshEdge" -> if (phase == "online") edgeSync.refreshNow() else ensureConnected()
            "retry" -> {
                if (stopReason != "unauthorized") {
                    stopReason = null
                    attempt = 0
                    ensureConnected()
                }
            }
            "visibility" -> {
                foreground = args.getBoolean("foreground")
                if (foreground) ensureConnected()
            }
            "enqueue" -> {
                val raw = args.getString("frame")
                val item = JSONObject(raw)
                inbox!!.enqueue(item, local)
                if (item.getString("t") == "action") notices.cancel(item.getString("key"))
                if (phase == "online") sendText(raw) else ensureConnected()
            }
            "dismiss" -> {
                val key = args.getString("key")
                inbox!!.dismiss(key)
                notices.cancel(key)
            }
            "envelope" -> {
                val message = JSONObject(args.getString("data"))
                check(message.optString("sid") != sid && message.optString("path") != "/pa-app/ws")
                check(phase == "online" && send(message)) { "offline" }
            }
            else -> error("unknown_operation")
        }
    }

    private fun bind(next: JSONObject, persist: Boolean) {
        val id = next.getString("scope")
        if (scope == id && binding?.getString("token") == next.getString("token")) {
            if (persist) NativeSyncWorker.schedule(app)
            return
        }
        val database = NativeInbox(next.getString("dbPath"), id)
        try {
            check(database.meta("native.revoked") != id) { "revoked" }
            if (persist) vault.save(next)
            close()
            edge.bindNative(id)
        } catch (e: Exception) {
            database.close()
            throw e
        }
        binding = next
        inbox = database
        active = true
        attempt = 0
        stopReason = null
        lastError = null
        phase = "waiting"
        if (persist) NativeSyncWorker.schedule(app)
    }

    fun recover(done: ((Boolean) -> Unit)? = null) {
        serial.execute {
            try {
                if (!active) vault.load()?.let { bind(it, false) }
                ensureConnected()
                if (phase == "online") edgeSync.dirty()
                if (done != null) {
                    if (!active || phase == "stopped") done(true)
                    else {
                        val began = SystemClock.elapsedRealtime()
                        fun checkWindow() {
                            val elapsed = SystemClock.elapsedRealtime() - began
                            if (!active || phase == "stopped") done(true)
                            else if (phase == "online" && elapsed > 2000 && probe == null && edgeSync.idle &&
                                inbox!!.pending().isEmpty() && SystemClock.elapsedRealtime() - lastRx > 900) done(true)
                            else if (elapsed > 45000) done(false)
                            else serial.schedule({ checkWindow() }, 1, TimeUnit.SECONDS)
                        }
                        checkWindow()
                    }
                }
            } catch (_: Exception) { done?.invoke(false) }
        }
    }

    fun network(available: Boolean) {
        serial.execute {
            if (!active || stopReason != null) return@execute
            if (!available) drop("offline")
            else ensureConnected()
        }
    }

    private fun ensureConnected() {
        if (!active || stopReason != null) return
        if (tunnel == null) {
            if (connectivity.activeNetwork == null) {
                lastError = "offline"
                state("waiting")
                return
            }
            dial(!binding!!.getJSONObject("remote").has("lan"))
        } else if (phase == "online" && probe == null && SystemClock.elapsedRealtime() - lastRx > 3000) {
            sendPing()
            if (phase == "online") probe = serial.schedule({ drop("probe") }, 6, TimeUnit.SECONDS)
        }
    }

    private fun dial(relay: Boolean) {
        deadline?.cancel(false)
        retryAt = null
        lastError = null
        val pair = binding ?: return
        sid = UUID.randomUUID().toString()
        val failed = {
            val remote = pair.getJSONObject("remote")
            if (!relay && phase != "online" && remote.has("relay") && remote.has("room")) {
                tunnel?.cancel()
                dial(true)
            } else drop("connect")
        }
        try {
            tunnel = NativeTunnel(pair, relay, serial, {
                state("authenticating")
                send(edgeJson("t" to "ws.open", "sid" to sid, "path" to "/pa-app/ws"))
            }, ::received, failed)
            state("connecting")
            deadline = serial.schedule(failed, if (relay) 16L else 7L, TimeUnit.SECONDS)
            tunnel!!.start()
        } catch (_: Exception) { failed() }
    }

    private fun send(env: JSONObject): Boolean {
        val socket = tunnel ?: return false
        return try {
            socket.send(env)
            true
        } catch (_: Exception) {
            drop("send")
            false
        }
    }

    private fun sendText(raw: String) = send(edgeJson("t" to "ws.text", "sid" to sid, "data" to raw))

    private fun received(env: JSONObject) {
        val type = env.getString("t")
        if (type == "device.revoked") return drop("revoked", "unauthorized")
        if (type == "http.res" && edgeSync.response(env)) return
        if (env.optString("sid") != sid || !type.startsWith("ws.")) {
            val event = mapOf("scope" to scope, "kind" to "envelope", "data" to env.toString())
            main.post {
                if (!type.startsWith("rtc.") || !PaCallRuntime.receive(env)) channel?.invokeMethod("event", event)
            }
            return
        }
        when (type) {
            "ws.opened" -> sendText(edgeJson("t" to "hello", "v" to 1,
                "token" to binding!!.getString("token"), "device" to binding!!.getJSONObject("device"),
                "lastSeq" to inbox!!.lastSeq).toString())
            "ws.text" -> readFrame(env.getString("data"))
            "ws.close" -> drop("closed", when (env.optInt("code")) {
                4401 -> "unauthorized"
                4409 -> "replaced"
                4426 -> "version"
                else -> null
            })
        }
    }

    private fun readFrame(raw: String) {
        val message = JSONObject(raw)
        val db = inbox!!
        val now = SystemClock.elapsedRealtime()
        lastRx = now
        probe?.cancel(false)
        probe = null
        when (message.getString("t")) {
            "welcome" -> {
                if (message.getInt("v") != 1) return drop("version", "version")
                db.resetIfBehind(message.getLong("seq"))
                val queued = db.pending()
                welcome = raw
                attempt = 0
                state("online")
                frame(raw)
                edgeSync.start(binding!!)
                for (pending in queued) if (!sendText(pending)) return
                sendPing()
            }
            "ping" -> sendText(edgeJson("t" to "pong", "ts" to message.get("ts")).toString())
            "pong" -> if (message.optString("ts") == ping) {
                rtt = now - pingAt
                ping = null
                state()
            }
            "accepted" -> {
                db.accepted(message.getString("clientId"))
                frame(raw)
            }
            "approval", "approval-state", "deliver" -> {
                val fresh = db.apply(message)
                frame(raw, fresh)
                if (message.getString("t") == "approval-state") notices.cancel(message.getString("key"))
                else if (fresh && !(foreground && PaRuntime.visibleActivity != null)) {
                    runCatching { notices.show(db, message) }
                }
                sendText(edgeJson("t" to "ack", "seq" to db.lastSeq).toString())
            }
            else -> frame(raw)
        }
        if (phase == "online") heartbeat()
    }

    private fun sendPing() {
        pingAt = SystemClock.elapsedRealtime()
        ping = Instant.now().toString()
        sendText(edgeJson("t" to "ping", "ts" to ping).toString())
    }

    private fun heartbeat() {
        deadline?.cancel(false)
        val next = minOf(maxOf(lastRx, pingAt) + 25000, lastRx + 60000)
        deadline = serial.schedule({
            val now = SystemClock.elapsedRealtime()
            if (now - lastRx >= 60000) drop("timeout")
            else {
                if (now - maxOf(lastRx, pingAt) >= 25000) sendPing()
                if (phase == "online") heartbeat()
            }
        }, next - SystemClock.elapsedRealtime(), TimeUnit.MILLISECONDS)
    }

    private fun disconnect() {
        deadline?.cancel(false)
        deadline = null
        probe?.cancel(false)
        probe = null
        tunnel?.cancel()
        tunnel = null
        if (phase == "online") main.post { PaCallRuntime.disconnect() }
        edgeSync.stop()
        welcome = null
        retryAt = null
        rtt = null
        ping = null
    }

    private fun drop(error: String, reason: String? = null) {
        disconnect()
        lastError = error
        stopReason = reason
        if (reason != null) {
            state("stopped")
            if (reason == "unauthorized") {
                // A revoked device must stop collecting even with no UI attached.
                try {
                    inbox!!.revoke()
                } finally {
                    close()
                    edge.bindNative(null)
                    vault.clear()
                    NativeSyncWorker.cancel(app)
                    main.post { PaRuntime.nativeStopped() }
                }
            }
            return
        }
        if (error != "offline" && connectivity.activeNetwork != null) {
            val delay = minOf(30000L, 1000L shl minOf(attempt++, 5))
            retryAt = System.currentTimeMillis() + delay
            deadline = serial.schedule({ ensureConnected() }, delay, TimeUnit.MILLISECONDS)
        }
        state("waiting")
    }

    private fun close() {
        active = false
        disconnect()
        inbox?.close()
        inbox = null
        binding = null
        foreground = false
    }

    private fun frame(raw: String, fresh: Boolean = false) {
        val event = mapOf("scope" to scope, "kind" to "frame", "data" to raw, "isNew" to fresh)
        main.post { channel?.invokeMethod("event", event) }
    }

    private fun state(value: String = phase) {
        phase = value
        val path = if (tunnel?.relay == true) "relay" else "lan"
        val event = mapOf("scope" to scope, "kind" to "state", "phase" to phase, "path" to path,
            "attempt" to attempt, "retryAt" to retryAt, "lastError" to lastError,
            "stopReason" to stopReason, "rttMs" to rtt)
        val remote = binding!!.getJSONObject("remote")
        val host = (remote.optString(path).ifEmpty { remote.optString("relay") }).toHttpUrlOrNull()?.host
        val offline = lastError == "offline"
        main.post {
            PaRuntime.nativeState(host, value, offline)
            channel?.invokeMethod("event", event)
        }
    }
}
