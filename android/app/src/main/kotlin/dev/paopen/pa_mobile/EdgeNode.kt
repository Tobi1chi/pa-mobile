package dev.paopen.pa_mobile

import android.content.Context
import android.os.SystemClock
import dev.paopen.sense.LiveActivities
import dev.paopen.sense.LiveReportGate
import dev.paopen.sense.SenseHost
import dev.paopen.sense.SenseRuntime
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** One node per pairing. Only the local bridge can mutate grants. */
internal class EdgeNode(
    private val context: Context,
    val scope: String,
    private val dirty: () -> Unit,
) : SenseHost, AutoCloseable {
    companion object {
        @Volatile var current: EdgeNode? = null
        @Volatile var listener: PaNotificationCounter? = null
        private val summary = setOf("phone.battery","phone.charging","phone.network",
            "phone.screen","phone.locked","phone.timezone","phone.dnd","phone.bluetooth","phone.audio_output",
            LiveActivities.ENTITY)
        private val callbacks = setOf("phone.screen","phone.battery","phone.charging","phone.network",
            "phone.timezone","phone.activity","phone.notifications","phone.dnd","phone.audio_output",LiveActivities.ENTITY)
    }

    private val prefs = context.getSharedPreferences("pa_edge",Context.MODE_PRIVATE)
    private val access = EdgePermissions(context)
    val sensors = EdgeSensors(context,::allowed)
    private val services = EdgeServices(context,::allowed)
    // Live activities are notifications read in more detail, so they share that grant.
    val permissions = access.base + sensors.entities - LiveActivities.ENTITY + services.names
    private val events = EdgeEvents(context,this)
    private val runtime = SenseRuntime(context,this,scope)
    private val queue = EdgeQueue(File(context.noBackupFilesDir,"sense/$scope/outbox.db"))
    private val scheduler = ScheduledThreadPoolExecutor(1).apply { removeOnCancelPolicy = true }
    private var deadline: ScheduledFuture<*>? = null
    private var poll: ScheduledFuture<*>? = null
    private var sweep: ScheduledFuture<*>? = null
    private var live: ScheduledFuture<*>? = null
    private var reconnect: ScheduledFuture<*>? = null
    private var reconnectAt = 0L
    private val gate = LiveReportGate()
    @Volatile private var polled = emptySet<String>()
    private val sampling = Executors.newFixedThreadPool(2)
    private val reading = ConcurrentHashMap.newKeySet<String>()
    private val previous = ConcurrentHashMap<String,String>()
    private val reported = ConcurrentHashMap<String, Long>()
    private var lastGrants = prefs.getStringSet("active",emptySet()).orEmpty()
    private var started = false
    @Volatile private var closed = false
    @Volatile var online = false
    @Volatile var lastError: String? = null
    @Volatile private var lastSync = prefs.getLong("lastSync",0)
    private var persistedSync = lastSync
    @Volatile private var capabilitiesVersion = 1L
    @Volatile private var sentVersion = 0L
    @Volatile private var confirmedVersion = 0L
    @Volatile private var epoch = 0

    private fun enabled(id: String) = !closed && prefs.getBoolean(id,false)
    override fun allowed(permission: String): Boolean {
        val id = if (permission == LiveActivities.ENTITY) "phone.notifications" else permission
        return enabled("runtime") && enabled(id) && access.system(id)
    }

    fun start() {
        check(prefs.getString("scope",null) == scope)
        current = this
        runtime.onScheduleChanged = ::scheduleChanged
        reconcile()
    }

    // Invoked under the runtime lock for delayed state triggers and consumed once-watches.
    // Queue the replan to avoid locking the node in the reverse order.
    fun scheduleChanged() {
        if (!closed) scheduler.execute { guard { plan() } }
    }

    @Synchronized
    private fun plan() {
        deadline?.cancel(false)
        if (!enabled("runtime")) {
            poll?.cancel(false)
            sweep?.cancel(false)
            poll = null
            sweep = null
            polled = emptySet()
            return
        }
        // Time, interval, for and expiry are absolute times. No timer for a pure event watch.
        runtime.nextTickAt()?.let { at ->
            deadline = scheduler.schedule({
                if (enabled("runtime")) guard {
                    runtime.tick()
                    plan()
                }
            }, (at - System.currentTimeMillis()).coerceAtLeast(1), TimeUnit.MILLISECONDS)
        }
        val watched = runtime.watchedEntities().intersect(sensors.entities)
        polled = watched - callbacks
        if (polled.isEmpty()) {
            poll?.cancel(false)
            poll = null
        } else if (poll == null) {
            poll = scheduler.scheduleWithFixedDelay({
                if (enabled("runtime")) guard { polled.forEach(::refresh) }
            },15,15,TimeUnit.SECONDS)
        }
        // System callbacks handle changes. Check for stale observations every five minutes
        // to keep unchanged summaries within the host's 30 minute freshness window.
        if (!allowed("report") || summary.none(::allowed)) {
            sweep?.cancel(false)
            sweep = null
        } else if (sweep == null) {
            sweep = scheduler.scheduleWithFixedDelay({
                if (allowed("report")) guard {
                    val cutoff = System.currentTimeMillis() - 1_200_000L
                    summary.filter { (reported[it] ?: 0) <= cutoff }.forEach(::refresh)
                }
            },5,5,TimeUnit.MINUTES)
        }
    }

    private fun guard(block: () -> Unit) {
        try { block() } catch (error: Exception) { lastError = edgeError(error) }
    }

    @Synchronized
    fun grant(activity: MainActivity, id: String, on: Boolean) {
        check(id in permissions && activity === PaRuntime.visibleActivity) { "foreground_required" }
        if (on && !access.system(id)) activity.runOnUiThread {
            if (!closed && activity === PaRuntime.visibleActivity) {
                guard { access.request(activity,id) }
            }
        }
        if (on == enabled(id)) return
        prefs.edit().putBoolean(id,on).apply()
        reconcile()
    }

    /** Revocation cancels running scripts and drops unsent data before the next exchange. */
    @Synchronized
    fun reconcile() {
        if (closed) return
        val grants = permissions.filterTo(mutableSetOf(),::allowed)
        val changed = grants != lastGrants
        if (!grants.containsAll(lastGrants)) {
            epoch++
            runtime.pause()
            queue.revoke()
            services.stop()
            previous.clear()
            synchronized(gate) { gate.reset() }
        }
        if (changed) {
            prefs.edit().putStringSet("active",grants).apply()
            if ("report" !in lastGrants) {
                previous.clear()
                synchronized(gate) { gate.reset() }
            }
            lastGrants = grants
            capabilitiesVersion++
            dirty()
        }
        if (!enabled("runtime")) {
            plan()
            events.stop()
            started = false
            return
        }
        connectListener()
        events.start()
        events.activity("phone.activity" in grants)
        if (!started || changed) {
            plan()
            (summary + runtime.watchedEntities()).filter { it != "phone.notifications" }.forEach(::refresh)
        }
        if (!started) {
            started = true
            runtime.emit("runtime.started",edgeJson("at" to System.currentTimeMillis()))
            if (online) runtime.emit("runtime.connected",edgeJson("at" to System.currentTimeMillis()))
        }
    }

    /** Back in the foreground the system is most likely to allow the bind, so do not wait out the interval. */
    @Synchronized
    fun resumed() {
        reconnectAt = 0
        reconcile()
    }

    /** The system normally connects the listener by itself. Step in only when it has not done so. */
    private fun connectListener() {
        if (listener != null || reconnect != null || !allowed("phone.notifications")) return
        val now = SystemClock.elapsedRealtime()
        if (reconnectAt != 0L && now - reconnectAt < 300_000L) return
        reconnect = scheduler.schedule({
            synchronized(this) {
                reconnect = null
                if (listener == null && allowed("phone.notifications")) {
                    reconnectAt = SystemClock.elapsedRealtime()
                    guard { PaNotificationCounter.reconnect(context) }
                }
            }
        },5,TimeUnit.SECONDS)
    }

    fun connection(connected: Boolean) {
        if (online == connected) return
        online = connected
        if (enabled("runtime")) {
            if (connected) scheduleChanged()
            runtime.emit(if (connected) "runtime.connected" else "runtime.disconnected",
                edgeJson("at" to System.currentTimeMillis()))
        }
    }

    fun event(permission: String, name: String, data: JSONObject) {
        if (!allowed(permission)) return
        val version = epoch
        scheduler.execute { if (version == epoch && allowed(permission)) guard { runtime.emit(name,data) } }
    }

    fun refresh(entity: String) {
        if (entity !in sensors.entities || !allowed(entity) || !reading.add(entity)) return
        val version = epoch
        sampling.execute {
            try {
                if (version == epoch && allowed(entity)) guard { read(entity,version) }
            } finally { reading.remove(entity) }
        }
    }

    /** A ride can repost its card many times a second. Read once per burst, after the last of it settles. */
    fun refreshLive(delay: Long = 300) = guard {
        synchronized(gate) {
            if (closed || !allowed(LiveActivities.ENTITY) || live != null) return@guard
            live = scheduler.schedule({
                synchronized(gate) { live = null }
                refresh(LiveActivities.ENTITY)
            }, delay, TimeUnit.MILLISECONDS)
        }
    }

    /** Distances and countdowns stay on the phone until something worth reporting changes. */
    private fun liveDue(state: JSONArray, at: Long): Boolean {
        val decision = synchronized(gate) { gate.offer(state,at) }
        if (decision is LiveReportGate.Later) refreshLive(decision.delay)
        return decision == LiveReportGate.Send
    }

    private fun read(entity: String, version: Int = epoch): JSONObject {
        val record = sensors.read(entity)
        check(version == epoch && allowed(entity)) { "permission_denied" }
        if (entity == "phone.notifications") return record
        val state = record.get("state")
        val attributes = record.getJSONObject("attributes")
        runtime.update(entity,state,attributes,record.getLong("at"))
        val old = previous.put(entity,state.toString())
        val changed = old != state.toString()
        val at = record.getLong("at")
        if (entity in summary && allowed("report")) {
            val due = if (state is JSONArray && entity == LiveActivities.ENTITY) liveDue(state,at) else changed
            if (due || at - (reported[entity] ?: 0) >= 1_200_000L) {
                report(if (due) record else JSONObject(record.toString()).put("freshnessOnly",true))
                reported[entity] = at
            }
        }
        if (changed) {
            val name = when (entity) {
                "phone.screen" -> "screen.$state"
                "phone.locked" -> if (state == false) "screen.unlocked" else "screen.locked"
                "phone.network" -> if (state == "offline") "network.disconnected" else "network.connected"
                "phone.charging" -> if (state == true) "charging.started" else "charging.stopped"
                "phone.foreground_app" -> "app.foreground_changed"
                else -> entity.removePrefix("phone.") + ".changed"
            }
            if (old != null) runtime.emit(name,record)
        }
        return record
    }

    private fun report(data: Any?, reason: String? = null): Boolean {
        check(allowed(if (reason == null) "report" else "wake")) { "permission_denied" }
        queue.report(data,reason)
        dirty()
        return true
    }

    override fun call(method: String, args: JSONArray): Any? {
        check(enabled("runtime")) { "paused" }
        val id = args.optString(0)
        val options = args.optJSONObject(1) ?: JSONObject()
        return when (method) {
            "sense.list" -> JSONArray(sensors.entities)
            "service.list" -> JSONArray(services.names)
            "sense.read" -> read(id)
            "sense.history" -> runtime.history(id,options.optInt("limit",30))
            "sense.sample" -> sensors.sample(id,options)
            "service.call" -> services.call(id,options)
            "agent.report" -> report(args.get(0))
            "agent.wake" -> report(args.opt(1) ?: JSONObject(),args.getString(0))
            else -> error("unknown_operation")
        }
    }

    fun command(request: JSONObject, local: Boolean): Any? {
        val tool = request.getString("tool")
        if (tool == "script" || tool == "watch") {
            val result = runtime.command(request,local)
            if (tool == "watch" && request.optString("action") in setOf("deploy","enable","rollback","disable","remove")) {
                plan()
                if (request.optString("action") !in setOf("disable","remove")) {
                    runtime.watchedEntities().filter { it != "phone.notifications" }.forEach(::refresh)
                }
            }
            return result
        }
        check(enabled("runtime")) { "paused" }
        val action = request.getString("action")
        return when (tool) {
            "node" -> capabilities()
            "observe" -> {
                val id = request.optString("entity")
                val options = request.optJSONObject("options") ?: request
                when (action) {
                    "list" -> JSONArray(sensors.entities)
                    "read" -> if (id.startsWith("derived.")) runtime.state(id) ?: error("unknown_entity") else read(id)
                    "history" -> runtime.history(id,options.optInt("limit",30))
                    "sample" -> sensors.sample(id,options)
                    else -> error("unknown_operation")
                }
            }
            "service" -> when (action) {
                "list" -> JSONArray(services.names)
                "call" -> services.call(request.getString("name"),request.optJSONObject("params") ?: JSONObject())
                else -> error("unknown_operation")
            }
            else -> error("unknown_tool")
        }
    }

    private fun capabilities() = edgeJson(
        "entities" to JSONArray(sensors.entities), "services" to JSONArray(services.names),
        "permissions" to JSONArray(permissions.filter(::allowed)),
    )

    fun status(): JSONObject = capabilities().apply {
        put("bound",true); put("enabled",enabled("runtime")); put("online",online)
        put("lastSync",lastSync); put("pending",queue.pending()); put("lastError",lastError ?: JSONObject.NULL)
        put("permissions",JSONArray(permissions.map { id ->
            edgeJson("id" to id,"enabled" to enabled(id),"allowed" to access.system(id),"supported" to true)
        }))
        // Access can be granted while the system has still not connected the listener.
        put("notificationsWaiting",allowed("phone.notifications") && listener == null)
        put("states",runtime.states())
    }

    fun batch(refresh: Boolean): JSONObject? {
        if (!enabled("runtime")) return null
        reconcile()
        val output = edgeJson("v" to 1,"reports" to queue.batch("reports"),"results" to queue.batch("results"))
        sentVersion = capabilitiesVersion
        if (refresh || sentVersion != confirmedVersion) output.put("capabilities",capabilities())
        return output
    }

    fun accept(response: JSONObject): Boolean {
        check(enabled("runtime")) { "paused" }
        require(response.getInt("v") == 1) { "invalid_version" }
        lastSync = System.currentTimeMillis()
        if (lastSync - persistedSync >= 300_000L || lastSync < persistedSync) {
            persistedSync = lastSync
            prefs.edit().putLong("lastSync",lastSync).apply()
        }
        confirmedVersion = sentVersion
        queue.ack(response.optJSONArray("ackResults"),false)
        queue.ack(response.optJSONArray("ackReports"),true)
        val commands = response.optJSONArray("commands") ?: JSONArray()
        for (i in 0 until commands.length()) {
            val envelope = commands.getJSONObject(i)
            val id = envelope.getString("id")
            val expires = envelope.getLong("expiresAt")
            val receivedAt = response.optLong("receivedAt", System.currentTimeMillis())
            if (!queue.claim(id,expires,receivedAt)) continue
            try {
                val start = System.currentTimeMillis()
                val version = epoch
                val result = try {
                    check(expires > start) { "expired" }
                    val value = command(envelope.getJSONObject("request"),false)
                    edgeJson("id" to id,"ok" to true,"value" to value)
                } catch (e: Exception) {
                    val error = edgeError(e)
                    lastError = error
                    queue.failure(id,error)
                }
                result.put("receivedAt", receivedAt)
                if (start < expires) result.put("startedAt", start)
                result.put("finishedAt", System.currentTimeMillis())
                synchronized(this) { if (!closed && version == epoch) queue.finish(id,result) }
            } finally {
                queue.release(id)
                if (!closed) dirty()
            }
        }
        return queue.pending() > 0
    }

    @Synchronized
    override fun close() {
        if (current === this) current = null
        closed = true
        runtime.onScheduleChanged = null
        scheduler.shutdownNow()
        sampling.shutdownNow()
        events.stop()
        runtime.close()
        services.stop()
        queue.close()
    }
}

internal fun edgeError(error: Exception): String {
    if (error is SecurityException) return "permission_denied"
    val message = error.message.orEmpty().substringBefore(':')
    return if (message.matches(Regex("[a-z_]{1,64}"))) message else when (error) {
        is org.json.JSONException, is IllegalArgumentException -> "invalid_arguments"
        is java.util.concurrent.CancellationException -> "cancelled"
        else -> "operation_failed"
    }
}
