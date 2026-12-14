package dev.paopen.sense

import com.dokar.quickjs.ModuleContent
import com.dokar.quickjs.ModuleImportType
import com.dokar.quickjs.ModuleLoader
import com.dokar.quickjs.QuickJs
import com.dokar.quickjs.binding.function
import com.dokar.quickjs.quickJs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CancellationException

/** One budget is shared by the complete nested call tree. */
internal class Execution(
    val key: String,
    private val valid: () -> Boolean
) {
    @Volatile var cancelled = false
    @Volatile var cancelOperation: (() -> Unit)? = null
    @Volatile var engine: QuickJs? = null
    val ids = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    var calls = 0

    fun check() {
        if (cancelled || !valid()) throw CancellationException("Runtime stopped")
    }

    fun cancel() {
        cancelled = true
        engine?.interruptEvaluation()
        cancelOperation?.invoke()
    }
}

internal object JavaScript {
    private const val api = """
        (() => {
            const call = globalThis.__senseCall;
            delete globalThis.__senseCall;
            const methods = {
                storage:'get set delete keys', files:'read write mkdir list delete',
                sqlite:'query exec', http:'request', sense:'list read sample history',
                service:'list call', agent:'report wake', script:'run',
                state:'get set', events:'emit', console:'log error'
            };
            for (const [group,names] of Object.entries(methods)) {
                const obj = {};
                for (const name of names.split(' ')) {
                    obj[name] = (...args) => {
                        const reply = JSON.parse(call(group+'.'+name, JSON.stringify(args)));
                        if (reply.error) throw new Error(reply.error);
                        return reply.value;
                    };
                }
                globalThis[group] = obj;
            }
        })()
    """

    private inline fun <T> withModule(spec: JSONObject, block: (QuickJs, String) -> T): T {
        val entry = spec.optString("entry", "main.js")
        val files = spec.optJSONObject("files") ?: JSONObject()
        if (spec.has("code")) files.put(entry, spec.getString("code"))
        require(files.has(entry) && files.length() <= 64) { "Missing entry or too many modules" }
        val loader = ModuleLoader { name, type ->
            if (files.has(name) && type == ModuleImportType.Js) ModuleContent.Source(files.getString(name))
            else null
        }
        return quickJs(Dispatchers.IO,loader) {
            memoryLimit = 16L * 1024 * 1024
            maxStackSize = 256L * 1024
            evaluationTimeoutMillis = 12_000L
            block(this, JSONObject.quote(entry))
        }
    }

    fun validate(spec: JSONObject) = withModule(spec) { js, entry ->
        val bytecode = js.compile("import {main} from $entry;", "check.js", asModule = true)
        js.resolveModuleGraph(bytecode)
        Unit
    }

    fun execute(run: Execution, spec: JSONObject, args: Any?, invoke: (String, JSONArray) -> Any?): Any? =
        withModule(spec) { js, entry ->
            val previous = run.engine
            run.engine = js
            try {
                js.function("__senseCall") { input: Array<Any?> ->
                    run.check()
                    require(++run.calls <= 512) { "Too many calls" }
                    val name = input[0] as String
                    val json = input[1] as String
                    require(json.length <= 256 * 1024)
                    val result = JSONObject()
                    try {
                        val value = invoke(name, JSONArray(json))
                        run.check()
                        result.put("value", value ?: JSONObject.NULL)
                    } catch (e: Exception) {
                        run.check()
                        result.put("error", e.message?.take(512) ?: "Operation failed")
                    }
                    result.toString()
                }
                run.check()
                val source = """
                    import {main} from $entry;
                    const value = await main(JSON.parse(${JSONObject.quote(encode(args))}));
                    globalThis.__senseResult = JSON.stringify(value ?? null);
                """
                val result = runBlocking {
                    js.evaluate<Any?>(api, "api.js", asModule = false)
                    js.evaluate<Any?>(source, "invoke.js", asModule = true)
                    js.evaluate<String>("globalThis.__senseResult", asModule = false)
                }
                run.check()
                require(result.length <= 256 * 1024) { "Result too large" }
                decode(result)
            } finally {
                run.engine = previous
            }
        }
}
