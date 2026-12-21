package dev.paopen.pa_mobile

import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import android.util.Base64
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import kotlin.concurrent.thread

/** Rust owns QUIC and route selection. Only the serial owner touches Noise and Hub. */
internal class HubPeer(
    val id: String,
    pair: JSONObject,
    private val serial: Executor,
    private val signal: (JSONObject) -> Unit,
    private val ready: () -> Unit,
    private val receive: (ByteArray) -> Unit,
    private val routeChanged: () -> Unit,
    private val failed: () -> Unit,
) {
    private val noise = NativeNoise(Base64.decode(pair.getString("privateKey"), Base64.URL_SAFE),
        Base64.decode(pair.getJSONObject("remote").getString("pk"), Base64.URL_SAFE))
    private val device = pair.getJSONObject("device").getString("id")
    private val outgoing = ArrayBlockingQueue<Pair<Int, ByteArray>>(128)
    private var socket: ParcelFileDescriptor? = null
    private var writer: Thread? = null
    private var established = false
    private var closed = false
    var path = "offline"
        private set

    private external fun startNative(fd: Int)

    private fun post(block: () -> Unit) = serial.execute {
        if (!closed) try { block() } catch (_: Exception) { failed() }
    }

    fun start() {
        if (!available) return post(failed)
        val (local, remote) = ParcelFileDescriptor.createSocketPair()
        socket = local
        startNative(remote.detachFd())
        val outbound = ParcelFileDescriptor.dup(local.fileDescriptor)
        writer = thread(name = "iroh-writer") {
            val stream = DataOutputStream(ParcelFileDescriptor.AutoCloseOutputStream(outbound))
            try {
                while (true) {
                    val (kind, data) = outgoing.take()
                    stream.writeByte(kind)
                    stream.writeInt(data.size)
                    stream.write(data)
                }
            } catch (_: InterruptedException) {
                // Owner stopped this path.
            } catch (_: IOException) {
                post(failed)
            } finally { stream.close() }
        }
        thread(name = "iroh-reader") {
            try {
                DataInputStream(ParcelFileDescriptor.AutoCloseInputStream(local)).use { stream ->
                    while (true) {
                        val kind = stream.readUnsignedByte()
                        val size = stream.readInt()
                        if (size !in 0..(if (kind == 6) 2097152 else 32768)) throw IOException("bad Iroh packet")
                        val data = ByteArray(size)
                        stream.readFully(data)
                        post { packet(kind, data) }
                    }
                }
            } catch (_: IOException) { post(failed) }
        }
    }

    private fun packet(kind: Int, data: ByteArray) {
        when (kind) {
            1 -> signal(edgeJson("t" to "hub.iroh", "id" to id, "data" to String(data)))
            2, 3 -> {
                val first = path == "offline"
                path = if (kind == 2) "iroh-direct" else "iroh-relay"
                if (first) put(0, noise.start(edgeJson("deviceId" to device).toString().toByteArray()))
                else routeChanged()
            }
            6 -> if (established) { if (data.isEmpty()) video = false; HubBrowser.frame(data) }
            8 -> if (established) PaCallRuntime.play(data)
            0 -> if (established) receive(noise.decrypt(data)) else {
                noise.finish(data)
                established = true
                ready()
            }
            else -> failed()
        }
    }

    fun handle(env: JSONObject) {
        when (env.optString("t")) {
            "hub.iroh.addr" -> put(1, env.getString("data").toByteArray())
            "hub.iroh.closed" -> if (!established) failed()
        }
    }

    private fun put(kind: Int, data: ByteArray) {
        check(!closed && outgoing.offer(kind to data))
    }
    fun send(bytes: ByteArray, localOnly: Boolean = false) = put(if (localOnly) 4 else 0, noise.encrypt(bytes))

    fun capture(frame: ByteArray) {
        if (outgoing.size < 8) outgoing.offer(8 to frame)
    }

    private var video = false
    fun subscribe() {
        if (!video) { put(6, byteArrayOf()); video = true }
    }

    fun close() {
        closed = true
        writer?.interrupt()
        socket?.fileDescriptor?.takeIf { it.valid() }?.let { fd ->
            runCatching { Os.shutdown(fd, OsConstants.SHUT_RDWR) }
        }
    }

    companion object {
        private val available by lazy { runCatching { System.loadLibrary("pa_iroh") }.isSuccess }
    }
}
