package dev.paopen.sense

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class SenseRuntime(context: Context, private val host: SenseHost, namespace: String = "default") : AutoCloseable {
    internal val store = RuntimeStore(File(context.noBackupFilesDir, "sense/${validId(namespace)}"))
    private val watchdog = Executors.newSingleThreadScheduledExecutor()
    private val active = mutableSetOf<Execution>()
    private val automation = Automation(this)
    @Volatile private var closed = false

    internal fun allowed(permission: String) = !closed && host.allowed("runtime") && host.allowed(permission)

    private fun requireAccess(permission: String) {
        check(allowed(permission)) { "permission_denied: $permission" }
    }

    /** Pass local=true only from the on-device management UI. Runs still require all grants. */
    fun command(request: JSONObject, local: Boolean = false): Any? {
        val tool = request.getString("tool")
        require(tool == "script" || tool == "watch")
        val action = request.getString("action")
        check(!closed)
        if (!local || action !in setOf("list", "logs", "read", "disable", "remove")) requireAccess(tool)
        if (action == "list") return JSONArray(store.keys(tool).mapNotNull { id ->
            store.read(tool,id)?.apply { remove("files"); remove("code"); remove("automation") }
        })
        val id = validId(request.getString("id"))
        val key = "$tool/$id"
        if (action == "logs") return store.records(key, request.optInt("limit",30))
        if (tool == "watch" && action == "run") return automation.manual(id, request.optJSONObject("args") ?: JSONObject())
        if (action == "run") return execute(key) { run ->
            invokeProgram(run, id, request.opt("args"), null)
        }
        synchronized(this) {
            val current = store.read(tool,id)
            if (action == "read") return current ?: error("Unknown $key")
            if (action == "remove") {
                cancel(key)
                if (tool == "watch") automation.reset(id,null)
                store.transaction {
                    store.put(tool,id,null)
                    store.put("previous/$tool",id,null)
                }
                return true
            }
            val next = when (action) {
                "deploy" -> {
                    val body = request.toString()
                    require(body.toByteArray().size <= 256 * 1024)
                    val next = JSONObject(body).apply {
                        remove("tool")
                        remove("action")
                        put("version", (current?.optLong("version") ?: 0L) + 1)
                        put("enabled", request.optBoolean("enabled", current?.optBoolean("enabled") ?: true))
                    }
                    if (tool == "script") JavaScript.validate(next) else automation.validate(next)
                    next
                }
                "rollback" -> store.read("previous/$tool",id) ?: error("No previous version")
                "enable", "disable" -> (current ?: error("Unknown $key")).put("enabled", action == "enable")
                else -> error("Invalid $tool action")
            }
            cancel(key)
            store.transaction {
                if (action == "deploy" || action == "rollback") store.put("previous/$tool",id,current)
                store.put(tool,id,next)
                if (tool == "watch") automation.reset(id,next)
            }
            return JSONObject().put("id",id).put("version",next.getLong("version")).put("enabled",next.getBoolean("enabled"))
        }
    }

    @Synchronized
    internal fun cancel(key: String) {
        active.filter { it.key == key || it.ids.contains(key) }.forEach { it.cancel() }
    }

    @Synchronized
    fun pause() {
        automation.clear()
        active.toList().forEach { it.cancel() }
    }

    @Synchronized
    override fun close() {
        closed = true
        pause()
        automation.close()
        watchdog.shutdownNow()
        if (active.isEmpty()) store.close()
    }

    internal fun execute(key: String, block: (Execution) -> Any?): Any? {
        val run = Execution(key) { allowed(key.substringBefore('/')) }
        val timeout = synchronized(this) {
            run.check()
            check(active.size < 4) { "Runtime busy" }
            active.add(run)
            watchdog.schedule({ run.cancel() }, 30, TimeUnit.SECONDS)
        }
        return try {
            val result = block(run)
            run.check()
            store.log(key, "ok")
            result
        } catch (e: Exception) {
            store.log(key, if (run.cancelled) "cancelled or timed out" else e.javaClass.simpleName, "error")
            throw e
        } finally {
            timeout.cancel(false)
            synchronized(this) {
                active.remove(run)
                if (closed && active.isEmpty()) store.close()
            }
        }
    }

    internal fun invokeProgram(run: Execution, id: String, args: Any?, inherited: Set<String>?): Any? {
        val key = "script/" + validId(id)
        val program = synchronized(this) {
            run.check()
            requireAccess("script")
            val program = store.read("script", id) ?: error("Unknown script $id")
            require(program.getBoolean("enabled")) { "Disabled script $id" }
            check(run.ids.size < 4 && run.ids.add(key)) { "Script recursion" }
            program
        }
        val declared = program.permissions()
        val grants = inherited?.intersect(declared) ?: declared
        try {
            val io = ProgramIO(store,id,run)
            return JavaScript.execute(run,program,args) { method, input ->
                invoke(run, grants, method, input, io)
            }
        } finally {
            run.ids.remove(key)
        }
    }

    internal fun invoke(run: Execution, grants: Set<String>, method: String, args: JSONArray, io: ProgramIO): Any? {
        run.check()
        if (run.ids.isNotEmpty()) requireAccess("script")
        val name = args.optString(0)
        val permission = when (method) {
            "sense.read", "sense.sample", "sense.history", "service.call", "state.get" -> name
            "agent.report" -> "report"
            "agent.wake" -> "wake"
            "script.run" -> "script"
            "sense.list", "service.list", "state.set", "events.emit", "console.log", "console.error" -> null
            else -> method.substringBefore('.')
        }
        val derivedRead = permission?.startsWith("derived.") == true && method in setOf("state.get","sense.read","sense.history")
        if (permission != null && !derivedRead) {
            check(permission in grants) { "Undeclared permission $permission" }
            requireAccess(permission)
        }
        return when (method) {
            "script.run" -> invokeProgram(run,name,args.opt(1),grants)
            "state.get" -> store.read("state",name)
            "state.set" -> {
                require(name.startsWith("derived."))
                automation.update(validId(name),args.get(1),args.optJSONObject(2) ?: JSONObject(),run.key)
                true
            }
            "events.emit" -> {
                require(name.startsWith("custom."))
                automation.emit(validId(name),args.optJSONObject(1) ?: JSONObject())
                true
            }
            "sense.read" -> if (derivedRead) store.read("state",name) else host.call(method,args)
            "sense.history" -> if (derivedRead) history(name,args.optJSONObject(1)?.optInt("limit",30) ?: 30) else host.call(method,args)
            "sense.list", "service.list", "service.call", "sense.sample",
            "agent.report", "agent.wake" -> host.call(method,args)
            "console.log", "console.error" -> {
                store.log(run.key, "$method (${args.length()} args)",method.substringAfter('.'))
                null
            }
            else -> io.access(method,args)
        }
    }

    fun emit(name: String, data: JSONObject) = automation.emit(name,data)
    fun tick() = automation.tick()
    fun nextTickAt() = automation.nextTickAt()
    @Volatile var onScheduleChanged: (() -> Unit)? = null
    fun watchedEntities() = automation.watchedEntities()
    fun update(entity: String, state: Any?, attributes: JSONObject = JSONObject(), at: Long = System.currentTimeMillis()) =
        automation.update(entity,state,attributes,"device",at)

    internal fun readable(entity: String) =
        allowed("runtime") && (entity.startsWith("derived.") || allowed(entity))

    fun states() = JSONArray(store.keys("state").filter(::readable).mapNotNull { store.read("state",it) })
    fun state(entity: String): JSONObject? {
        check(readable(entity)) { "permission_denied" }
        return store.read("state", entity)
    }

    fun history(entity: String, limit: Int = 30): JSONArray {
        check(readable(entity)) { "permission_denied" }
        return store.records("history/$entity",limit)
    }
}

internal fun JSONObject.permissions() = optJSONArray("permissions")?.strings() ?: emptySet()
