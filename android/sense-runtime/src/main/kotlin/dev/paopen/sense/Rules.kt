package dev.paopen.sense

import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar

internal fun eventPermission(name: String): String? = when (name.substringBefore('.')) {
    "runtime", "custom" -> null
    "notification" -> "phone.notifications"
    "screen" -> if (name in setOf("screen.locked","screen.unlocked")) "phone.locked" else "phone.screen"
    "app" -> "phone.foreground_app"
    else -> "phone." + name.substringBefore('.')
}

private fun duration(value: String): Long {
    val amount = value.dropLast(1).toLong()
    require(amount in 0..604800)
    return amount * when (value.last()) {
        's' -> 1000L
        'm' -> 60000L
        'h' -> 3600000L
        else -> error("Invalid duration")
    }
}

internal fun JSONObject.holdMs(): Long = if (has("for")) duration(getString("for")) else 0L
internal fun JSONObject.period(): Long {
    val seconds = if (has("seconds")) getLong("seconds") else getLong("minutes") * 60L
    require(seconds in 1..31536000)
    return seconds * 1000
}

private fun clock(value: String): Int {
    require(Regex("(?:[01][0-9]|2[0-3]):[0-5][0-9]").matches(value)) { "Expected HH:mm" }
    return value.take(2).toInt() * 60 + value.takeLast(2).toInt()
}

internal fun JSONObject.nextTime(now: Long): Long {
    val minutes = clock(getString("at"))
    val date = Calendar.getInstance().apply {
        timeInMillis = now
        set(Calendar.HOUR_OF_DAY,minutes / 60)
        set(Calendar.MINUTE,minutes % 60)
        set(Calendar.SECOND,0)
        set(Calendar.MILLISECOND,0)
        if (timeInMillis <= now) add(Calendar.DAY_OF_YEAR,1)
    }
    return date.timeInMillis
}

private fun JSONObject.inWindow(): Boolean {
    val from = clock(optString("after","00:00"))
    val to = if (has("before")) clock(getString("before")) else 1440
    val now = Calendar.getInstance().run { get(Calendar.HOUR_OF_DAY)*60 + get(Calendar.MINUTE) }
    return if (from <= to) now in from until to else now >= from || now < to
}

internal fun JSONObject.within(state: Any?): Boolean {
    val n = (state as? Number)?.toDouble() ?: return false
    return (!has("above") || n > getDouble("above")) && (!has("below") || n < getDouble("below"))
}

internal fun same(a: Any?, b: Any?) = if (a is Number && b is Number) a.toDouble() == b.toDouble() else encode(a) == encode(b)

internal fun JSONObject.matches(old: Any?, current: Any?): Boolean =
    if (getString("type") == "numeric_state") !within(old) && within(current)
    else (!has("from") || same(old, get("from"))) && (!has("to") || same(current, get("to")))

internal fun JSONObject.actions(): List<JSONObject> {
    val actions = optJSONArray("actions") ?: return listOf(getJSONObject("action"))
    return List(actions.length()) { actions.getJSONObject(it) }
}

internal fun JSONObject.jsCondition() = JSONObject().put("code","export async function main(args) {\n" + getString("code") + "\n}")

internal fun JSONObject.validateCondition() {
    when (getString("type")) {
        "js" -> JavaScript.validate(jsCondition())
        "state" -> { getString("entity"); require(has("equals") || has("state")) }
        "numeric_state" -> { getString("entity"); require(has("below") || has("above")) }
        "time" -> inWindow()
        "not" -> getJSONObject("condition").validateCondition()
        "and", "or" -> getJSONArray("conditions").let { children ->
            for (i in 0 until children.length()) children.getJSONObject(i).validateCondition()
        }
        else -> error("Unknown condition")
    }
}

internal fun JSONObject.entities(includeTrigger: Boolean = true): Set<String> = buildSet {
    if (includeTrigger) optJSONObject("trigger")?.let { trigger ->
        if (trigger.has("entity")) add(trigger.getString("entity"))
        if (trigger.has("event")) eventPermission(trigger.getString("event"))?.let(::add)
    }
    if (has("entity")) add(getString("entity"))
    optJSONObject("condition")?.let { addAll(it.entities(false)) }
    optJSONArray("conditions")?.let { children ->
        for (i in 0 until children.length()) addAll(children.getJSONObject(i).entities(false))
    }
}

internal class RuleExecution(
    private val runtime: SenseRuntime, private val run: Execution,
    private val spec: JSONObject, private val data: JSONObject
) {
    private val grants = spec.permissions()
    private val io = ProgramIO(runtime.store,spec.getString("id"),run,watch = true)

    private fun checkAllowed() {
        run.check()
        for (entity in spec.getJSONObject("automation").entities()) {
            check((entity.startsWith("derived.") || entity in grants) && runtime.readable(entity)) {
                "permission_denied: $entity"
            }
        }
    }

    private fun call(method: String, args: JSONArray): Any? {
        checkAllowed()
        return runtime.invoke(run,grants,method,args,io)
    }

    fun matches(condition: JSONObject?): Boolean {
        checkAllowed()
        if (condition == null) return true
        return when (val type = condition.getString("type")) {
            "and", "or" -> {
                val children = condition.getJSONArray("conditions")
                val indices = 0 until children.length()
                if (type == "and") indices.all { matches(children.getJSONObject(it)) }
                else indices.any { matches(children.getJSONObject(it)) }
            }
            "not" -> !matches(condition.getJSONObject("condition"))
            "state", "numeric_state" -> {
                val record = runtime.store.read("state",condition.getString("entity")) ?: return false
                val value = record.opt("state")
                if (type == "numeric_state") condition.within(value)
                else same(value, condition.opt("equals") ?: condition.opt("state"))
            }
            "time" -> condition.inWindow()
            "js" -> {
                check("script" in grants && runtime.allowed("script")) { "permission_denied: script" }
                JavaScript.execute(run,condition.jsCondition(),data,::call) == true
            }
            else -> error("Unknown condition")
        }
    }

    fun perform(action: JSONObject, report: JSONObject) {
        checkAllowed()
        fun execute(name: String,vararg args: Any?) = call(name,JSONArray(args.toList()))
        when (action.getString("type")) {
            "service.call" -> execute("service.call",action.getString("service"),action.optJSONObject("params") ?: JSONObject())
            "script.run" -> execute("script.run",action.getString("script"),action.opt("args") ?: data)
            "sense.report" -> execute("agent.report",action.opt("data") ?: report)
            "agent.wake" -> execute("agent.wake",action.getString("reason"),action.opt("data") ?: JSONObject().put("watch",spec.getString("id")))
            "event.emit" -> execute("events.emit",action.getString("event"),action.optJSONObject("data") ?: JSONObject())
            "state.set" -> execute("state.set",action.getString("entity"),action.get("value"),action.optJSONObject("attributes") ?: JSONObject())
            "delay" -> {
                var delay = action.getLong("ms")
                require(delay in 0..25000)
                while (delay > 0) {
                    run.check()
                    Thread.sleep(minOf(100,delay))
                    delay -= 100
                }
            }
            else -> error("Unknown action")
        }
    }
}
