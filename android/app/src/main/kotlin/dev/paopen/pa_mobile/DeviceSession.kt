package dev.paopen.pa_mobile

import android.util.Log
import org.json.JSONObject
import java.util.concurrent.ScheduledThreadPoolExecutor

/** Native lifecycle adapter. Rust orders transport, media and file events. */
internal class DeviceSession(
    private val pair: JSONObject, private val relay:Boolean,
    private val serial:ScheduledThreadPoolExecutor,
    private val opened:()->Unit, private val received:(JSONObject)->Unit,
    private val failed:(String,Int?)->Unit, private val changed:()->Unit,
    private val suspended:()->Unit,
    private val enabled:Boolean
) {
    private var report=mapOf<String,Any>()
    private val peer=HubPeer(serial, ::event) { failed("hub_closed", null) }
    var path = if (relay) "relay" else "lan"
        private set
    val v2 get() = report["hub"] == true
    fun stats() = report + mapOf("path" to path)
    fun start() = peer.start(JSONObject(pair.toString()).put("useRelay",relay))
    fun send(env: JSONObject) = peer.send(env)
    fun negotiate() { if (enabled && !v2) send(edgeJson("t" to "hub.open")) }
    fun capture(frame: ByteArray) = peer.capture(frame)
    fun cancel() {
        PaCallRuntime.transport(false)
        peer.close()
    }
    private fun fields(obj: JSONObject): Map<String,Any> = obj.keys().asSequence().associateWith {
        when (val value=obj.get(it)) {
            is JSONObject -> fields(value)
            JSONObject.NULL -> ""
            else -> value
        }
    }
    private fun event(tag: Int, data: ByteArray) {
        when (tag) {
            0 -> received(JSONObject(String(data)))
            2,9 -> {
                report=fields(JSONObject(String(data)))
                path=report["path"] as String
                if (tag==2) {
                    Log.i("PaHub","active=$path epoch=${report["epoch"]}")
                    PaCallRuntime.transport(path.startsWith("iroh-"))
                    changed()
                }
            }
            3 -> opened()
            4 -> {
                path="offline"
                PaCallRuntime.transport(false)
                suspended()
            }
            6 -> HubBrowser.frame(data)
            8 -> PaCallRuntime.play(data)
        }
    }
}
