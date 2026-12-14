package dev.paopen.pa_mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** Process-scoped edge owner. Only UI commands need a Flutter messenger. */
internal class EdgeBridge(private val app: Context) {
    private val main = Handler(Looper.getMainLooper())
    private val serial = Executors.newSingleThreadExecutor()
    private val commands = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null
    var dirty: (() -> Unit)? = null
    @Volatile private var nativeScope: String? = null
    private val prefs = app.getSharedPreferences("pa_edge", Context.MODE_PRIVATE)
    @Volatile private var node: EdgeNode? = null
    private var online = false

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger,"dev.paopen.pa_mobile/edge").also { it.setMethodCallHandler(::handle) }
    }

    fun releaseNative() { serial.submit { nativeScope = null }.get() }
    fun bindNative(scope: String?) {
        serial.submit {
            bind(scope)
            nativeScope = scope
        }.get()
    }

    fun batch(scope: String, refresh: Boolean, done: (Result<JSONObject?>) -> Unit) {
        serial.execute {
            done(runCatching {
                val selected = checkNotNull(node)
                check(nativeScope == scope && selected.scope == scope)
                selected.batch(refresh)
            })
        }
    }

    fun accept(scope: String, response: JSONObject, done: (Result<Boolean>) -> Unit) {
        val selected = node
        commands.execute {
            done(runCatching {
                check(selected != null && selected === node && nativeScope == scope && selected.scope == scope)
                selected.accept(response)
            })
        }
    }

    private fun bind(scope: String?) {
        if (scope != null) require(UUID.fromString(scope).toString() == scope) { "invalid_scope" }
        if (scope != null && node?.scope == scope) return
        val previous = node
        node = null
        previous?.close()
        if (prefs.getString("scope",null) != scope) {
            check(prefs.edit().clear().putString("scope",scope).commit()) { "storage_unavailable" }
        }
        if (scope != null) {
            val created = EdgeNode(app,scope) {
                if (nativeScope == scope) dirty?.invoke()
                else main.post { channel?.invokeMethod("dirty", null) }
            }
            created.online = online
            created.start()
            node = created
        }
    }

    fun unbind(result: MethodChannel.Result) = run(result) { nativeScope = null; bind(null); null }
    fun connection(online: Boolean) {
        serial.execute {
            this.online = online
            node?.connection(online)
        }
    }

    fun resumed() {
        serial.execute { node?.reconcile() }
    }

    private fun run(result: MethodChannel.Result, executor: Executor = serial, block: () -> Any?) {
        executor.execute {
            try {
                val value = flutterValue(block())
                main.post { result.success(value) }
            } catch (e: Exception) {
                val code = edgeError(e)
                main.post { result.error(code,code,null) }
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        // A sensor wait, network request or JS loop must never queue ahead of local pause/unpair.
        if (nativeScope != null && call.method in setOf("batch", "accept")) {
            result.error("native_sync", "native_sync", null)
            return
        }
        if (call.method == "command" || call.method == "accept") {
            val selected = node
            run(result,commands) {
                check(selected != null && selected === node) { "pairing_changed" }
                val args = JSONObject(call.arguments as Map<*,*>)
                val value = if (call.method == "command") selected.command(args,true)
                else {
                    check(selected.scope == args.getString("scope")) { "pairing_changed" }
                    selected.accept(args.getJSONObject("response"))
                }
                check(selected === node) { "pairing_changed" }
                value
            }
            return
        }
        run(result) { control(call) }
    }

    private fun control(call: MethodCall): Any? {
        val args = JSONObject(call.arguments as? Map<*,*> ?: emptyMap<String,Any>())
        val scope = args.opt("scope") as? String
        val current = node
        return when {
            call.method == "bind" -> { check(nativeScope == null || nativeScope == scope) { "pairing_changed" }; bind(scope); null }
            call.method == "status" -> current?.status() ?: edgeJson("bound" to false,"enabled" to false)
            current == null -> error("not_paired")
            call.method == "grant" -> {
                current.grant(PaRuntime.visibleActivity ?: error("foreground_required"),
                    args.getString("id"),args.getBoolean("enabled"))
                if (nativeScope != null) dirty?.invoke()
                null
            }
            scope != current.scope -> error("pairing_changed")
            call.method == "batch" -> current.batch(args.optBoolean("refresh"))
            else -> error("unknown_operation")
        }
    }

    private fun flutterValue(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { flutterValue(value.get(it)) }
        is JSONArray -> List(value.length()) { flutterValue(value.get(it)) }
        else -> value
    }
}
