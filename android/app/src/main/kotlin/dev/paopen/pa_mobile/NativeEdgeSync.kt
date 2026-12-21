package dev.paopen.pa_mobile

import android.util.Base64
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** One exchange at a time, including local script execution. Transport loss retains unacknowledged rows. */
internal class NativeEdgeSync(
    private val edge: EdgeBridge,
    private val queue: ScheduledThreadPoolExecutor,
    private val send: (JSONObject) -> Boolean,
    private val trace: LinkTrace,
) {
    private var timer: ScheduledFuture<*>? = null
    private var binding: JSONObject? = null
    private var generation = 0L
    private var inFlight: String? = null
    private var pending = false
    private var refresh = true
    private var retries = 0
    private var quick = 0
    val idle get() = inFlight == null && !pending

    fun start(pair: JSONObject) {
        binding = pair
        edge.connection(true)
        refresh = true
        retries = 0
        quick = 0
        dirty()
    }

    fun stop() {
        generation++
        timer?.cancel(false)
        binding = null
        pending = false
        inFlight = null
        edge.connection(false)
    }

    fun refreshNow() {
        refresh = true
        dirty()
    }

    fun dirty() {
        if (binding == null || pending) return
        pending = true
        if (inFlight == null && retries == 0) schedule(180)
    }

    private fun schedule(delay: Long) {
        timer?.cancel(false)
        timer = queue.schedule(::post, delay, TimeUnit.MILLISECONDS)
    }

    private fun post() {
        val pair = binding ?: return
        val epoch = generation
        pending = false
        val id = "edge-" + UUID.randomUUID()
        inFlight = id
        val includeSnapshot = refresh
        refresh = false
        edge.batch(pair.getString("scope"), includeSnapshot) { batch ->
            queue.execute {
                if (epoch != generation) return@execute
                val data = batch.getOrElse { return@execute retry() }
                if (data == null) {
                    inFlight = null
                    retries = 0
                    if (pending) schedule(180)
                    return@execute
                }
                if (postBatch(pair, id, data)) timer = queue.schedule({
                    trace.add("edge_timeout")
                    retry()
                }, 30, TimeUnit.SECONDS)
            }
        }
    }

    private fun postBatch(pair: JSONObject, id: String, data: JSONObject): Boolean {
        data.put("sentAt", System.currentTimeMillis())
        val body = Base64.encodeToString(data.toString().toByteArray(), Base64.NO_WRAP)
        val headers = edgeJson("Authorization" to "Bearer " + pair.getString("token"),
            "content-type" to "application/json")
        return send(edgeJson("t" to "http.req", "id" to id, "method" to "POST",
            "path" to "/pa-app/mobile/edge/sync", "headers" to headers, "bodyB64" to body))
    }

    private fun retry() {
        refresh = true
        inFlight = null
        schedule(2000L shl minOf(retries++, 5))
    }

    fun response(envelope: JSONObject): Boolean {
        val id = envelope.optString("id")
        if (!id.startsWith("edge-")) return false
        if (inFlight != id) return true
        timer?.cancel(false)
        val epoch = generation
        val response = if (envelope.optInt("status") == 200) runCatching {
            JSONObject(String(Base64.decode(envelope.getString("bodyB64"), Base64.NO_WRAP), Charsets.UTF_8))
        }.getOrNull() else null
        if (response == null) {
            trace.add("edge_error", code = envelope.optInt("status"))
            retry()
            return true
        }
        val receivedAt = System.currentTimeMillis()
        response.put("receivedAt", receivedAt)
        // Fire-and-forget receipt. It does not consume another command or acknowledge execution.
        val pair = binding ?: return true
        val command = response.optJSONArray("commands")?.optJSONObject(0)
        if (command?.optBoolean("receiptRequested") == true) {
            val receipt = edgeJson("id" to command.getString("id"), "receivedAt" to receivedAt)
            // The command is already here. A failed diagnostic send cannot veto local execution.
            postBatch(pair, "edge-ack-" + UUID.randomUUID(), edgeJson("v" to 1, "receipt" to receipt))
        }
        edge.accept(pair.getString("scope"), response) { accepted ->
            queue.execute {
                if (epoch != generation) return@execute
                val more = accepted.getOrElse { return@execute retry() }
                inFlight = null
                retries = 0
                if ((response.optJSONArray("commands")?.length() ?: 0) > 0) quick = 3
                schedule(when {
                    pending || more -> 350
                    quick > 0 -> { quick--; 3000 }
                    else -> 18000
                })
            }
        }
        return true
    }
}
