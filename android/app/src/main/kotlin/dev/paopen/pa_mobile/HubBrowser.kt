package dev.paopen.pa_mobile

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/** Feed Annex B access units to the hardware decoder, never across the Dart bridge. */
internal object HubBrowser {
    private val main = Handler(Looper.getMainLooper())
    private val decode = Executors.newSingleThreadExecutor()
    private val pending = AtomicInteger()
    private lateinit var channel: MethodChannel
    @Volatile private var current: Screen? = null

    fun register(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "dev.paopen.pa_mobile/browser")
        channel.setMethodCallHandler { method, result ->
            val id = method.argument<String>("id")!!
            when (method.method) {
                "open" -> {
                    current?.close()
                    val screen = Screen(id, engine.renderer.createSurfaceTexture(),
                        method.argument<Int>("width")!!, method.argument<Int>("height")!!)
                    current = screen
                    result.success(screen.texture.id())
                }
                "close" -> {
                    current?.takeIf { it.id == id }?.let { current = null; it.close() }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
    fun frame(bytes: ByteArray) {
        val screen = current ?: return
        if (bytes.isEmpty()) return screen.event("failed")
        if (pending.get() >= 5) return
        pending.incrementAndGet()
        decode.execute {
            try {
                if (current === screen) screen.feed(bytes)
            } catch (_: IllegalStateException) {
                screen.event("failed")
            } finally { pending.decrementAndGet() }
        }
    }
    private class Screen(val id: String, val texture: TextureRegistry.SurfaceTextureEntry,
                         val width: Int, val height: Int) {
        val surface = Surface(texture.surfaceTexture().apply { setDefaultBufferSize(width, height) })
        private var codec: MediaCodec? = null
        private var shown = false
        private val info = MediaCodec.BufferInfo()
        fun event(name: String) {
            main.post { if (current === this) channel.invokeMethod(name, id) }
        }
        fun feed(bytes: ByteArray) {
            if (bytes.size < 3) return
            val n = bytes[1].toInt() and 255
            if (bytes.size <= n+2 || String(bytes, 2, n) != id) return
            if (codec == null) {
                if (bytes[0].toInt() != 1) return
                val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
                format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 2097152)
                val created = try { MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC) }
                    catch (_: java.io.IOException) { return event("failed") }
                codec = created
                created.configure(format, surface, null, 0)
                created.start()
            }
            val decoder = codec!!
            val index = decoder.dequeueInputBuffer(5000)
            if (index >= 0) {
                val length = bytes.size - n - 2
                val input = decoder.getInputBuffer(index)!!
                if (length > input.capacity()) return event("failed")
                input.put(bytes, n+2, length)
                decoder.queueInputBuffer(index, 0, length, System.nanoTime()/1000, 0)
            }
            while (true) {
                val out = decoder.dequeueOutputBuffer(info, if (shown) 0L else 10000L)
                if (out == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
                if (out < 0) break
                decoder.releaseOutputBuffer(out, true)
                if (!shown) { shown = true; event("rendered") }
            }
        }
        fun close() = decode.execute {
            codec?.release()
            surface.release()
            main.post { texture.release() }
        }
    }
}
