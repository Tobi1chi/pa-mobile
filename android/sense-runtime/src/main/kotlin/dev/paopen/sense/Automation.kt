package dev.paopen.sense

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

/** Dispatch and job ownership are serialized on the runtime. No device I/O holds this lock. */
internal class Automation(private val runtime: SenseRuntime) {
    private val store = runtime.store
    private val workers = Executors.newFixedThreadPool(4)
    private val chain = ThreadLocal<Set<String>>()
    private val jobs = mutableMapOf<String,MutableList<Job>>()
    private data class Job(val id: String, val data: JSONObject, val ancestors: Set<String>, val notification: Boolean)
    private fun now() = System.currentTimeMillis()

    fun clear() = jobs.clear()
    fun close() { workers.shutdownNow() }

    fun validate(spec: JSONObject) {
        val rule = spec.getJSONObject("automation")
        require(rule.optString("mode","single") in setOf("single","restart","parallel","queued"))
        val trigger = rule.getJSONObject("trigger")
        when (trigger.getString("type")) {
            "event" -> trigger.getString("event")
            "state", "numeric_state" -> {
                trigger.getString("entity")
                trigger.holdMs()
                if (trigger.getString("type") == "numeric_state") require(trigger.has("above") || trigger.has("below"))
            }
            "time" -> trigger.nextTime(now())
            "interval" -> trigger.period()
            "manual", "startup" -> Unit
            else -> error("Unknown trigger")
        }
        rule.optJSONObject("condition")?.validateCondition()
        val actions = rule.actions()
        require(actions.size in 1..64)
        for (action in actions) {
            when (action.getString("type")) {
                "service.call" -> action.getString("service")
                "script.run" -> validId(action.getString("script"))
                "sense.report" -> Unit
                "agent.wake" -> action.getString("reason")
                "event.emit" -> require(action.getString("event").startsWith("custom."))
                "state.set" -> require(action.getString("entity").startsWith("derived.") && action.has("value"))
                "delay" -> require(action.getLong("ms") in 0..25000)
                else -> error("Unknown action")
            }
        }
    }

    fun reset(id: String, spec: JSONObject?) {
        jobs.remove(id)
        val trigger = spec?.getJSONObject("automation")?.getJSONObject("trigger")
        val next = when (trigger?.getString("type")) {
            "interval" -> now() + trigger.period()
            "time" -> trigger.nextTime(now())
            else -> null
        }
        store.put("due",id,next)
    }

    private fun current(id: String): JSONObject? {
        val spec = store.read("watch",id) ?: return null
        if (!spec.getBoolean("enabled")) return null
        val rule = spec.getJSONObject("automation")
        if (rule.optLong("expires",spec.optLong("expires",Long.MAX_VALUE)) <= now()) return null
        return spec
    }

    private inline fun each(action: (String,JSONObject) -> Unit) {
        if (!runtime.allowed("watch")) return
        for (id in store.keys("watch")) {
            val spec = current(id) ?: continue
            action(id,spec.getJSONObject("automation").getJSONObject("trigger"))
        }
    }

    fun watchedEntities(): Set<String> = synchronized(runtime) {
        buildSet {
            each { id, _ ->
                val spec = current(id) ?: return@each
                val grants = spec.permissions()
                for (entity in spec.getJSONObject("automation").entities()) {
                    if (entity in grants && runtime.readable(entity)) add(entity)
                }
            }
        }
    }

    /** A future expiry may also release the last sensor watched by a rule. */
    fun nextTickAt(): Long? = synchronized(runtime) {
        var next = Long.MAX_VALUE
        each { id, _ ->
            val spec = current(id) ?: return@each
            val expires = spec.getJSONObject("automation").optLong("expires",spec.optLong("expires",Long.MAX_VALUE))
            next = minOf(next,expires,store.get("due",id)?.toLongOrNull() ?: Long.MAX_VALUE)
        }
        next.takeUnless { it == Long.MAX_VALUE }
    }

    fun manual(id: String, data: JSONObject): Boolean = synchronized(runtime) {
        check(current(id) != null) { "Disabled or unavailable watch" }
        submit(id,data)
    }

    fun emit(name: String, data: JSONObject) = synchronized(runtime) {
        val grant = eventPermission(name)
        if (grant != null && !runtime.readable(grant)) return@synchronized
        each { id, trigger ->
            val type = trigger.getString("type")
            if ((type == "startup" && name == "runtime.started") ||
                (type == "event" && trigger.getString("event") == name)) {
                submit(id, data, notification = grant == "phone.notifications" && data.has("instance"))
            }
        }
    }

    fun update(entity: String, state: Any?, attributes: JSONObject, source: String, at: Long = now()) = synchronized(runtime) {
        if (!runtime.readable(entity)) return@synchronized
        val old = store.read("state",entity)
        val record = JSONObject().put("entity",entity).put("state",state ?: JSONObject.NULL)
            .put("attributes",attributes).put("at",at).put("source",source)
        val text = record.toString()
        require(text.length <= 256 * 1024)
        val unchanged = old != null && same(old.opt("state"),state)
        if (unchanged && old.toString() == text) return@synchronized
        store.put("state",entity,text)
        if (unchanged) return@synchronized
        if (entity != "phone.notifications" && text.length <= 8192) store.record("history/$entity",record,30)
        each { id, trigger ->
            if (trigger.optString("entity") != entity || trigger.getString("type") !in setOf("state","numeric_state")) return@each
            val hold = trigger.holdMs()
            val matched = trigger.matches(old?.opt("state"),state)
            if (hold > 0) {
                val alreadyWithin = trigger.getString("type") == "numeric_state" && trigger.within(state)
                if (matched || (!alreadyWithin && store.get("due",id) != null)) {
                    store.put("due",id,if (matched) now() + hold else null)
                    runtime.onScheduleChanged?.invoke()
                }
            } else if (matched) submit(id,record)
        }
    }

    /** Coalesce missed periods without drifting or replaying every offline interval. */
    fun tick() = synchronized(runtime) {
        val time = now()
        each { id, trigger ->
            val due = store.get("due",id)?.toLongOrNull() ?: return@each
            if (due > time) return@each
            val type = trigger.getString("type")
            val next = when (type) {
                "interval" -> trigger.period().let { period -> due + (1 + (time - due) / period) * period }
                "time" -> trigger.nextTime(time)
                else -> null
            }
            store.put("due",id,next)
            val data = if (type == "state" || type == "numeric_state") {
                val entity = trigger.getString("entity")
                if (!runtime.readable(entity)) return@each
                store.read("state",entity) ?: return@each
            } else JSONObject().put("at",time).put("scheduledAt",due)
            submit(id,data)
        }
    }

    private fun submit(id: String, data: JSONObject, notification: Boolean = false): Boolean {
        val ancestors = chain.get().orEmpty()
        if (id in ancestors || ancestors.size >= 8) return false
        val rule = current(id)?.getJSONObject("automation") ?: return false
        val mode = rule.optString("mode","single")
        val queue = jobs.getOrPut(id) { mutableListOf() }
        if (queue.isNotEmpty()) when (mode) {
            "single" -> return false
            "restart" -> {
                queue.clear()
                runtime.cancel("watch/$id")
            }
        }
        if (queue.size >= 16 || jobs.values.sumOf { it.size } >= 64) return false
        val job = Job(id, JSONObject(data.toString()), ancestors + id, notification)
        queue.add(job)
        if (mode != "queued" || queue.size == 1) schedule(job,queue,mode)
        return true
    }

    private fun schedule(job: Job, queue: MutableList<Job>, mode: String) {
        val id = job.id
        fun valid() = jobs[id] === queue && queue.any { it === job }
        workers.execute {
            chain.set(job.ancestors)
            try {
                runtime.execute("watch/$id") { run ->
                    val spec = synchronized(runtime) { if (valid()) current(id) else null } ?: return@execute false
                    val rule = spec.getJSONObject("automation")
                    // Conditions and scripts keep flat arguments. Only a default
                    // report forwards the original native notification envelope.
                    val args = if (job.notification) job.data.getJSONObject("state") else job.data
                    val action = RuleExecution(runtime,run,spec,args)
                    if (!action.matches(rule.optJSONObject("condition"))) return@execute false
                    synchronized(runtime) {
                        if (!valid() || current(id) == null) return@execute false
                        // Reserve once before side effects. After a crash, do not replay an uncertain action.
                        if (rule.optBoolean("once",spec.optBoolean("once"))) {
                            store.put("watch",id,spec.put("enabled",false))
                            runtime.onScheduleChanged?.invoke()
                        }
                    }
                    for (step in rule.actions()) {
                        check(rule.optLong("expires",spec.optLong("expires",Long.MAX_VALUE)) > now()) { "Watch expired" }
                        action.perform(step, job.data)
                    }
                    true
                }
            } catch (_: Exception) {
                // execute() persisted the failure. The next occurrence still has to run.
            } finally {
                chain.remove()
                synchronized(runtime) {
                    if (valid()) {
                        queue.removeAll { it === job }
                        if (queue.isEmpty()) jobs.remove(id)
                        else if (mode == "queued") schedule(queue.first(),queue,mode)
                    }
                }
            }
        }
    }
}
