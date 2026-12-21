package dev.paopen.pa_mobile

import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import kotlin.concurrent.thread

/** Bounded local IPC to the process-owned Rust DeviceSession. */
internal class HubPeer(
    private val serial: Executor,
    private val event: (Int,ByteArray) -> Unit,
    private val failed: () -> Unit,
) {
    private val outgoing = ArrayBlockingQueue<Pair<Int, ByteArray>>(128)
    private var socket: ParcelFileDescriptor? = null
    private var writer: Thread? = null
    private var closed = false

    private external fun startNative(fd: Int)

    private fun post(block: () -> Unit) = serial.execute {
        if (!closed) try { block() } catch (_: Exception) { failed() }
    }

    fun start(binding: JSONObject) {
        if (!available) return post(failed)
        val (local, remote) = ParcelFileDescriptor.createSocketPair()
        socket = local
        startNative(remote.detachFd())
        put(1, binding.toString().toByteArray())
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
                        if (size !in 0..(if (kind == 6) 2097152 else 12582912)) throw IOException("bad Iroh packet")
                        val data = ByteArray(size)
                        stream.readFully(data)
                        post { event(kind, data) }
                    }
                }
            } catch (_: IOException) { post(failed) }
        }
    }

    fun send(e:JSONObject) = put(if(e.optString("t")=="local.file") 10 else 0,e.toString().toByteArray())

    private fun put(kind: Int, data: ByteArray) {
        check(!closed && outgoing.offer(kind to data))
    }

    fun capture(frame: ByteArray) {
        if (outgoing.size < 8) outgoing.offer(8 to frame)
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
