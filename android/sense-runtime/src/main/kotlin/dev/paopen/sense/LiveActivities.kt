package dev.paopen.sense

import org.json.JSONArray
import org.json.JSONObject

/**
 * Readable content of the ongoing cards Android and phone makers show outside the notification list:
 * a ride, a train, a flight, navigation. Nothing here is specific to one application.
 */
object LiveActivities {
    const val ENTITY = "phone.live_activities"
    /** HyperOS focus notification (island) payloads. Media players use another key on purpose. */
    val focusKeys = listOf("miui.focus.param","miui.focus.param.custom")

    private const val MAX_FIELDS = 60
    private const val MAX_TEXT = 300
    // Styling, assets and click targets. Everything else is kept, so a field added by a later
    // HyperOS version shows up without an application update.
    private val decoration = Regex(
        "^(pic|color|icon|src|effect|bg|action(?!Title)|anim)|(color|colorDark|pic|picDark|src|srcDark|icon|iconDark|bg)$",
        RegexOption.IGNORE_CASE)
    private val switches = setOf("type","protocol","islandProperty","islandPriority","islandOrder",
        "islandTimeout","expandedTime","timeout","number","points","titleLineCount","reopen")
    private val identifiers = setOf("business","orderId","notifyId","sequence")
    private val asset = Regex("^(#[0-9a-fA-F]{3,8}|miui\\.focus\\..*|https?://.*|intent:.*)$",RegexOption.DOT_MATCHES_ALL)
    private val numeric = Regex("^-?\\d+(\\.\\d+)?$")
    private val timer = setOf("timerWhen","timerType","timerTotal","timerSystemCurrent")

    /**
     * Makers that put the card in nested bundles instead of one JSON text. Recognized by these
     * keys, never by phone brand: Huawei (HarmonyOS 4), Honor and Meizu share one format.
     */
    private class BundleFormat(val source: String, val kind: String, vararg val prefixes: String)
    private val bundles = listOf(
        BundleFormat("vivo.superx","scene","notification.superx.","island.superx."),
        BundleFormat("notification.live","event","notification.live."),
    )
    private const val END = 2
    // Integer switches of the bundle formats. Text under the same names is content, so it stays.
    private val setting = Regex(
        "(type|template|status|state|loc|mode|corner|color|colorList)$|^(operation|displays|changedRecord|" +
            "newNode|keepDuration|showTime|versionCode|priority|sound)$",RegexOption.IGNORE_CASE)

    /** How a running clock is drawn, given as text. */
    private val clockFormat = Regex("^elapsedFormat",RegexOption.IGNORE_CASE)

    /** A card read from bundles. [ended] is true once the application closed it, even if it is still shown. */
    data class Card(val source: String, val fields: Map<String, Any>, val ended: Boolean)

    fun isBundleKey(name: String) = bundles.any { name.startsWith(it.prefixes[0]) }

    /** [extras] holds the notification extras accepted by [isBundleKey], with bundles as objects. */
    fun card(extras: JSONObject): Card? {
        for (format in bundles) {
            val prefix = format.prefixes[0]
            val names = extras.keys().asSequence().filter { it.startsWith(prefix) }.sorted().toList()
            // A stray key a system may add to any notification is not a card.
            if (names.none { it == prefix + "operation" || extras.opt(it) is JSONObject }) continue
            val out = linkedMapOf<String, Any>()
            // One name for the kind of trip, as in the HyperOS payload.
            extras.optString(prefix + format.kind).trim().takeIf(String::isNotEmpty)
                ?.let { out["business"] = it.take(MAX_TEXT) }
            for (name in names) if (name != prefix + format.kind) bundle(extras.opt(name),name,"",1,format,out)
            return Card(format.source,out,extras.optInt(prefix + "operation") == END)
        }
        return null
    }

    /** Every key repeats its full path, so the parts already in [parent] are removed. */
    private fun bundle(node: Any?, key: String, parent: String, depth: Int, format: BundleFormat, out: MutableMap<String, Any>) {
        val name = format.prefixes.fold(key) { rest, prefix -> rest.removePrefix(prefix) }
            .removePrefix(parent.substringAfterLast('.') + ".")
        val leaf = name.substringAfterLast('.')
        val path = if (parent.isEmpty()) name else "$parent.$name"
        when {
            depth > 8 -> return
            node is JSONObject -> for (child in node.keys().asSequence().sorted())
                bundle(node.opt(child),child,path,depth + 1,format,out)
            decoration.containsMatchIn(leaf) || clockFormat.containsMatchIn(leaf) ||
                node !is String && setting.containsMatchIn(leaf) -> return
            // Some texts are themselves JSON, such as a running clock.
            node is String && node.trimStart().startsWith("{") ->
                runCatching { JSONObject(node) }.getOrNull()?.let { bundle(it,name,parent,depth,format,out) }
                    ?: walk(node,path,depth,out)
            else -> walk(node,path,depth,out)
        }
    }

    /** Leaf path to value, in payload order. Returns null when the payload is not JSON. */
    fun fields(payload: String): Map<String, Any>? {
        val root = runCatching { JSONObject(payload) }.getOrNull() ?: return null
        val out = linkedMapOf<String, Any>()
        walk(root.optJSONObject("param_v2") ?: root,"",0,out)
        return out
    }

    private fun walk(node: Any?, path: String, depth: Int, out: MutableMap<String, Any>) {
        if (out.size >= MAX_FIELDS || depth > 8) return
        when (node) {
            is JSONObject -> for (name in node.keys()) {
                val child = node.opt(name)
                if (child is JSONObject || child is JSONArray || !decoration.containsMatchIn(name) && name !in switches)
                    walk(child,if (path.isEmpty()) name else "$path.$name",depth + 1,out)
            }
            is JSONArray -> for (i in 0 until node.length()) walk(node.opt(i),"$path.$i",depth + 1,out)
            is String -> {
                val text = node.trim()
                if (text.isNotEmpty() && !asset.matches(text)) out[path] = text.take(MAX_TEXT)
            }
            is Number -> out[path] = node
        }
    }

    /** Distinct visible sentences. Timers, progress and order numbers stay in the field map. */
    fun lines(fields: Map<String, Any>, vararg standard: String?): List<String> {
        val visible = fields.filterKeys { it.substringAfterLast('.') !in identifiers }.values
            .filterIsInstance<String>()
        return (standard.toList() + visible).mapNotNull { it?.trim()?.takeIf(String::isNotEmpty) }.distinct()
    }

    fun item(
        key: String, app: String, at: Long, source: String, title: String?, text: String?,
        fields: Map<String, Any>, extra: List<String> = emptyList(), customView: Boolean = false,
        progress: Int? = null,
    ): JSONObject {
        val result = JSONObject().put("key",key).put("app",app).put("at",at).put("source",source)
            .put("lines",JSONArray(lines(fields,title,text,*extra.toTypedArray())))
        for (name in identifiers) fields[name]?.let { result.put(name,it) }
        if (fields.isNotEmpty()) result.put("fields",JSONObject(fields))
        if (progress != null) result.put("progress",progress)
        // The card is drawn by the application itself. Its text may be missing from the payload.
        if (customView) result.put("customView",true)
        return result
    }

    private val quantity = Regex(
        "\\d+(?:\\.\\d+)?\\s*(?:公里|千米|米|km|m|小时|分钟|分|秒|min|h|s|%)(?![A-Za-z])",RegexOption.IGNORE_CASE)

    /**
     * What makes two readings worth telling apart. A distance or a countdown moves all the time,
     * while a gate, a plate, a clock time or a new sentence is news.
     */
    fun signature(state: JSONArray): String = (0 until state.length()).map { i ->
        val item = state.getJSONObject(i)
        val lines = item.optJSONArray("lines") ?: JSONArray()
        item.optString("key") + "\n" + (0 until lines.length()).joinToString("\n") {
            val line = lines.getString(it)
            if (numeric.matches(line)) "#" else quantity.replace(line,"#")
        }
    }.sorted().joinToString("\n\n")
}

/** Decides when a live reading leaves the phone. Not thread safe: one reader calls it in order. */
class LiveReportGate(private val minGap: Long = 20_000, private val drift: Long = 300_000) {
    private var sent: String? = null
    private var sentState: String? = null
    private var sentAt = 0L

    sealed interface Decision
    data object Send : Decision
    data object Skip : Decision
    /** Something changed too soon after the last report. Read again after this many milliseconds. */
    data class Later(val delay: Long) : Decision

    fun offer(state: JSONArray, now: Long): Decision {
        val next = LiveActivities.signature(state)
        val text = state.toString()
        // An empty first reading says nothing the host does not already assume.
        if (sent == null && state.length() == 0) return Skip
        val elapsed = now - sentAt
        val wait = when {
            next != sent -> minGap
            text != sentState -> drift
            else -> return Skip
        }
        // A clock moved backwards must not hold a report back.
        if (sent != null && elapsed in 0 until wait) return if (next != sent) Later(wait - elapsed) else Skip
        sent = next
        sentState = text
        sentAt = now
        return Send
    }

    fun reset() {
        sent = null
        sentState = null
        sentAt = 0
    }
}
