package dev.paopen.pa_mobile

import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import org.webrtc.*
import java.nio.ByteBuffer
import java.util.concurrent.Executor

// Data-only peer. No microphone, camera or TURN credentials are needed.
internal class HubPeer(
    val id: String,
    pair: JSONObject,
    private val serial: Executor,
    private val signal: (JSONObject) -> Unit,
    private val ready: () -> Unit,
    private val receive: (ByteArray) -> Unit,
    private val failed: () -> Unit,
) : PeerConnection.Observer, DataChannel.Observer {
    private val noise = NativeNoise(Base64.decode(pair.getString("privateKey"),Base64.URL_SAFE),
        Base64.decode(pair.getJSONObject("remote").getString("pk"),Base64.URL_SAFE))
    private var pc: PeerConnection? = null
    private var dc: DataChannel? = null
    private var answered = false
    private var established = false
    private var closed = false
    private val remote = mutableListOf<IceCandidate>()

    private fun post(block: () -> Unit) {
        serial.execute {
            if (!closed) try { block() } catch (_:Exception) { failed() }
        }
    }
    fun start(servers: JSONArray) {
        val ice = mutableListOf<PeerConnection.IceServer>()
        for (i in 0 until servers.length()) {
            val item = servers.getJSONObject(i)
            val urls = item.optJSONArray("urls")
            val list = if (urls == null) listOf(item.optString("urls")) else List(urls.length()) { urls.getString(it) }
            list.filter { it.startsWith("stun:") }.forEach { ice.add(PeerConnection.IceServer.builder(it).createIceServer()) }
        }
        val peer = PaCallRuntime.factory.createPeerConnection(PeerConnection.RTCConfiguration(ice).also {
            it.sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
        },this) ?: return failed()
        pc = peer
        dc = peer.createDataChannel("pa-hub-v2",DataChannel.Init())
        dc!!.registerObserver(this)
        peer.createOffer(Sdp(),MediaConstraints())
    }

    private inner class Sdp(val done:()->Unit = {}) : SdpObserver {
        override fun onCreateSuccess(sdp: SessionDescription) = post {
            pc?.setLocalDescription(Sdp {
                signal(edgeJson("t" to "rtc.offer","kind" to "hub","sessionId" to id,"sdp" to sdp.description))
            },sdp)
        }
        override fun onSetSuccess() = post(done)
        override fun onCreateFailure(reason:String) = post(failed)
        override fun onSetFailure(reason:String) = post(failed)
    }

    fun handle(env:JSONObject) {
        when (env.optString("t")) {
            "rtc.ice_servers" -> start(env.optJSONArray("iceServers") ?: JSONArray())
            "rtc.answer" -> pc?.setRemoteDescription(Sdp {
                answered = true
                remote.forEach { pc?.addIceCandidate(it) }
                remote.clear()
            },SessionDescription(SessionDescription.Type.ANSWER,env.getString("sdp")))
            "rtc.ice" -> {
                val c = IceCandidate(env.optString("sdpMid"),env.optInt("sdpMLineIndex"),env.getString("candidate"))
                if (answered) pc?.addIceCandidate(c) else remote.add(c)
            }
            "rtc.close" -> failed()
        }
    }

    private fun write(bytes:ByteArray) {
        check(dc?.send(DataChannel.Buffer(ByteBuffer.wrap(bytes),true)) == true)
    }
    fun send(bytes:ByteArray) = write(noise.encrypt(bytes))
    override fun onMessage(buffer:DataChannel.Buffer) {
        val bytes = ByteArray(buffer.data.remaining())
        buffer.data.get(bytes)
        post {
            if (established) receive(noise.decrypt(bytes)) else {
                noise.finish(bytes)
                established = true
                ready()
            }
        }
    }
    override fun onStateChange() {
        val state = dc?.state()
        post {
            if (state == DataChannel.State.OPEN) write(noise.start("{}".toByteArray()))
            if (state == DataChannel.State.CLOSED) failed()
        }
    }
    override fun onIceCandidate(c:IceCandidate) = post {
        signal(edgeJson("t" to "rtc.ice","sessionId" to id,"sdpMid" to c.sdpMid,
            "sdpMLineIndex" to c.sdpMLineIndex,"candidate" to c.sdp))
    }
    override fun onConnectionChange(state:PeerConnection.PeerConnectionState) = post {
        when (state) {
            PeerConnection.PeerConnectionState.DISCONNECTED, PeerConnection.PeerConnectionState.FAILED,
            PeerConnection.PeerConnectionState.CLOSED -> failed()
            else -> Unit
        }
    }
    override fun onBufferedAmountChange(previous:Long) {}
    override fun onSignalingChange(state:PeerConnection.SignalingState) {}
    override fun onIceConnectionChange(state:PeerConnection.IceConnectionState) {}
    override fun onIceConnectionReceivingChange(receiving:Boolean) {}
    override fun onIceGatheringChange(state:PeerConnection.IceGatheringState) {}
    override fun onIceCandidatesRemoved(candidates:Array<out IceCandidate>) {}
    override fun onAddStream(stream:MediaStream) {}
    override fun onRemoveStream(stream:MediaStream) {}
    override fun onDataChannel(channel:DataChannel) {}
    override fun onRenegotiationNeeded() {}
    fun close() {
        closed = true
        dc?.unregisterObserver()
        dc?.close()
        dc?.dispose()
        pc?.dispose()
    }
}
