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
    val trace = LinkTrace(app)
    private val path get() = tunnel?.path ?: "lan"
    private val notices = NativeNotices(app)
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private var channel: MethodChannel? = null
    private var binding: JSONObject? = null
    private var inbox: NativeInbox? = null
    private var foreground = false
    @Volatile private var tunnel: DeviceSession? = null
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
    private val edgeSync = NativeEdgeSync(edge, serial, ::send, trace)
    private val scope get() = binding?.getString("scope")
    @Volatile var active = false
        private set

    private val copies=java.util.concurrent.Executors.newSingleThreadExecutor()
    private val transfers=HubFiles(app,serial,::send){message,local->
        inbox!!.enqueue(message,local)
        if(phase=="online")sendText(message.toString())
        val event=mapOf("scope" to scope,"kind" to "filesChanged")
        main.post {channel?.invokeMethod("event",event)}
    }
    val extensions=HubExtensions(app,serial,copies,transfers){phase=="online" && tunnel?.v2==true && send(it)}
    private val hubPrefs=app.getSharedPreferences("pa_hub",Context.MODE_PRIVATE)
    init {
        PaCallRuntime.prepare(app)
        edge.dirty = {
            serial.execute {
                if (phase == "online") edgeSync.dirty()
                else if (phase == "waiting" && deadline == null) ensureConnected()
            }
        }
        PaCallRuntime.capture = { frame -> serial.execute { tunnel?.capture(frame) } }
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
                            "queueFiles" -> {
                                check(scope!=null && scope==args.getString("scope"))
                                copies.execute {
                                    val staged=runCatching{transfers.stageLocal(args)}
                                    serial.execute {
                                        val response=staged.mapCatching {transfers.queue(it)}
                                        main.post { response.fold({result.success(it)}, {result.error("stage","文件无法暂存",null)}) }
                                    }
                                }
                                return@execute
                            }
                            "listFiles","fileAction","downloadFile" -> {
                                check(scope!=null && scope==args.getString("scope"))
                                val value=when(call.method){
                                    "listFiles"->transfers.list().toString()
                                    "downloadFile"->transfers.queue(args)
                                    else->{
                                        val id=args.getString("id")
                                        when(val op=args.getString("action")){
                                            "open","share","save"->{
                                                val (file,mime)=transfers.completed(id)
                                                val name=args.getString("name").substringAfterLast('/').substringAfterLast('\\')
                                                val activity=checkNotNull(PaRuntime.visibleActivity)
                                                val work=Runnable {
                                                    runCatching { HubExport.deliver(activity,file,mime,name,op) }
                                                        .fold({main.post {result.success(null)}},{main.post {result.error("file","文件无法打开或保存",null)}})
                                                }
                                                if(op=="save")copies.execute(work) else main.post(work)
                                                return@execute
                                            }
                                            else->transfers.action(id,op)
                                        }
                                        null
                                    }
                                }
                                main.post {result.success(value)}
                                return@execute
                            }
                            "extensionGrant" -> {
                                check(scope!=null && scope==args.getString("scope"))
                                extensions.grant(args.getString("id"),args.getBoolean("allowed"),args.optLong("ttl"))
                            }
                            "hubStatus" -> {
                                if(args.optBoolean("diagnose") && tunnel?.v2==true && path!="offline")send(edgeJson("t" to "hub.status"))
                                val report=tunnel?.stats().orEmpty() + mapOf("enabled" to hubPrefs.getBoolean("enabled",true),"extensions" to extensions.list(),
                                    "allowRelay" to hubPrefs.getBoolean("allowRelay",true),
                                    "allowMetered" to hubPrefs.getBoolean("allowMetered",true))
                                main.post { result.success(report) }
                                return@execute
                            }
                            "filePolicy" -> {
                                check(scope!=null && scope==args.getString("scope"))
                                val key=args.getString("key")
                                require(key in setOf("allowRelay","allowMetered"))
                                hubPrefs.edit().putBoolean(key,args.getBoolean("enabled")).apply()
                                if(phase=="online" && tunnel?.v2==true && path!="offline")transfers.online()
                            }
                            "hubEnabled" -> {
                                hubPrefs.edit().putBoolean("enabled",args.getBoolean("enabled")).apply()
                                if (active) drop("upgrade")
                            }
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
                                trace.clear()
                                close()
                                NativeSyncWorker.cancel(app)
                                if (wasActive && call.method == "unbind") {transfers.bind(null);edge.bindNative(null)}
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
                if (foreground) {
                    ensureConnected()
                    if(phase=="online" && tunnel?.v2==true)transfers.online()
                }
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
                check(message.optString("t") != "local.file" && message.optString("sid") != sid && message.optString("path") != "/pa-app/ws")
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
        trace.bind(id)
        binding = next
        extensions.bind(next)
        transfers.bind(next)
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
                trace.add(if (done != null) "worker_start" else "service_start")
                ensureConnected()
                if (phase == "online") edgeSync.dirty()
                if (done != null) {
                    if (!active || phase == "stopped") done(true)
                    else {
                        val began = SystemClock.elapsedRealtime()
                        fun checkWindow() {
                            val elapsed = SystemClock.elapsedRealtime() - began
                            if (!active || phase == "stopped") done(true)
                            else if (phase == "online" && elapsed > 2000 && probe == null && transfers.idle && edgeSync.idle &&
                                inbox!!.pending().isEmpty() && SystemClock.elapsedRealtime() - lastRx > 900) done(true)
                            else if (elapsed > 45000) done(false)
                            else serial.schedule({ checkWindow() }, 1, TimeUnit.SECONDS)
                        }
                        checkWindow()
                    }
                }
            } catch (_: Exception) {
                trace.add("recover_error")
                done?.invoke(false)
            }
        }
    }

    fun network(available: Boolean) {
        serial.execute {
            if (!active || stopReason != null) return@execute
            if (!available) drop("offline")
            else {
                if (lastError == "offline") trace.add("network_back")
                if(phase=="online" && tunnel?.v2==true)transfers.online()
                ensureConnected()
            }
        }
    }

    private fun ensureConnected() {
        if (!active || stopReason != null) return
        if (tunnel == null) {
            if (connectivity.activeNetwork == null) {
                if (deadline == null || deadline?.isDone == true) retry("offline")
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
        val failed = { cause: String, code: Int? ->
            trace.add(cause, if (relay) "relay" else "lan", attempt, code = code)
            val remote = pair.getJSONObject("remote")
            if (!relay && phase != "online" && remote.has("relay") && remote.has("room")) {
                tunnel?.cancel()
                dial(true)
            } else drop("connect")
        }
        try {
            tunnel = DeviceSession(pair, relay, serial, {
                state("authenticating")
                send(edgeJson("t" to "ws.open", "sid" to sid, "path" to "/pa-app/ws"))
            }, ::received, failed, {
                transfers.route=path
                extensions.online()
                transfers.online()
                state()
            }, {
                transfers.route="offline"
                transfers.disconnect()
                extensions.disconnect()
            }, hubPrefs.getBoolean("enabled",true))
            state("connecting")
            trace.add("dial", path, attempt)
            deadline = serial.schedule({ failed("dial_timeout", null) }, if (relay) 16L else 7L, TimeUnit.SECONDS)
            tunnel!!.start()
        } catch (_: Exception) { failed("dial_error", null) }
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
        if (type == "http.res" && (transfers.receive(env) || extensions.receive(env) || edgeSync.response(env))) return
        if (env.optString("sid") != sid || !type.startsWith("ws.")) {
            val event = mapOf("scope" to scope, "kind" to "envelope", "data" to env.toString())
            main.post {
                if (!type.startsWith("media.") || !PaCallRuntime.receive(env)) channel?.invokeMethod("event", event)
            }
            return
        }
        when (type) {
            "ws.opened" -> sendText(edgeJson("t" to "hello", "v" to 1,
                "token" to binding!!.getString("token"), "device" to binding!!.getJSONObject("device"),
                "lastSeq" to inbox!!.lastSeq, "client" to trace.hello(path)).toString())
            "ws.text" -> readFrame(env.getString("data"))
            "ws.close" -> {
                val code = env.optInt("code")
                trace.add("ws_close", path, code = code)
                drop("closed", when (code) {
                    4401 -> "unauthorized"
                    4409 -> "replaced"
                    4426 -> "version"
                    else -> null
                })
            }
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
                trace.add("online", path, attempt)
                welcome = raw
                attempt = 0
                state("online")
                frame(raw)
                tunnel?.negotiate()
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
        if (phase == "online") PaCallRuntime.disconnect()
        extensions.disconnect()
        transfers.disconnect()
        edgeSync.stop()
        welcome = null
        retryAt = null
        rtt = null
        ping = null
    }

    private fun drop(error: String, reason: String? = null) {
        if (reason != null || error != "offline" || lastError != "offline") trace.add(reason ?: error, path, attempt)
        disconnect()
        stopReason = reason
        if (reason != null) {
            lastError = error
            state("stopped")
            if (reason == "unauthorized") {
                // A revoked device must stop collecting even with no UI attached.
                try {
                    inbox!!.revoke()
                } finally {
                    close()
                    edge.bindNative(null)
                    vault.clear()
                    trace.clear()
                    NativeSyncWorker.cancel(app)
                    main.post { PaRuntime.nativeStopped() }
                }
            }
            return
        }
        retry(error)
    }

    private fun retry(error: String) {
        // A missed network callback must not leave a live process waiting forever.
        // This timer never wakes a sleeping device and never dials without a route.
        val offline = error == "offline" || connectivity.activeNetwork == null
        val delay = if (offline) 30_000L else minOf(30_000L, 1000L shl minOf(attempt++, 5))
        if (!offline || lastError != "offline") trace.add("retry", attempt = attempt, delay = delay)
        lastError = if (offline) "offline" else error
        retryAt = System.currentTimeMillis() + delay
        deadline = serial.schedule({
            deadline = null
            ensureConnected()
        }, delay, TimeUnit.MILLISECONDS)
        state("waiting")
    }

    private fun close() {
        active = false
        disconnect()
        inbox?.close()
        inbox = null
        if (stopReason=="unauthorized")transfers.bind(null)
        extensions.bind(null)
        binding = null
        foreground = false
    }

    private fun frame(raw: String, fresh: Boolean = false) {
        val event = mapOf("scope" to scope, "kind" to "frame", "data" to raw, "isNew" to fresh)
        main.post { channel?.invokeMethod("event", event) }
    }

    private fun state(value: String = phase) {
        phase = value
        val path = this.path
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
