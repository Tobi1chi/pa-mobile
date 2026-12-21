package dev.paopen.pa_mobile

import android.util.Base64
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.HttpUrl.Companion.toHttpUrl
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

/** A single path attempt. All encryption, callbacks and cancellation are ordered by the owner. */
internal class NativeTunnel(
    private val binding: JSONObject,
    val relay: Boolean,
    private val queue: Executor,
    private val opened: () -> Unit,
    private val received: (ByteArray) -> Unit,
    private val failed: (String, Int?) -> Unit,
) : WebSocketListener() {
    private val remote = binding.getJSONObject("remote")
    private val noise = NativeNoise(
        Base64.decode(binding.getString("privateKey"), Base64.URL_SAFE),
        Base64.decode(remote.getString("pk"), Base64.URL_SAFE),
    )
    private var socket: WebSocket? = null
    private var ready = false

    fun start() {
        val client = http.newBuilder().connectTimeout(if (relay) 10L else 4L, TimeUnit.SECONDS)
        val url = remote.getString(if (relay) "relay" else "lan").toHttpUrl().newBuilder()
        val request = Request.Builder()
        if (relay) {
            url.addPathSegment("room").addPathSegment(remote.getString("room")).addQueryParameter("role", "peer")
            if (remote.has("rtok")) request.header("Authorization", "Bearer " + remote.getString("rtok"))
        } else {
            url.addPathSegments("pa-remote/noise")
            if (remote.has("fp")) {
                val trust = LanCertificate(remote.getString("fp"))
                val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
                client.sslSocketFactory(ssl.socketFactory, trust)
                    // The QR pins the full leaf, including self-signed certificates for a LAN IP.
                    .hostnameVerifier { _, session -> trust.matches(session.peerCertificates.first() as X509Certificate) }
            }
        }
        socket = client.build().newWebSocket(request.url(url.build()).build(), this)
    }

    private fun dispatch(socket: WebSocket, fn: () -> Unit) {
        queue.execute {
            if (socket !== this.socket) return@execute
            try { fn() } catch (_: Exception) { failed(if (ready) "frame_error" else "handshake_error", null) }
        }
    }

    override fun onOpen(webSocket: WebSocket, response: Response) = dispatch(webSocket) {
        val device = binding.getJSONObject("device").getString("id")
        write(noise.start(edgeJson("deviceId" to device, "client" to "pa-mobile").toString().toByteArray()))
    }

    override fun onMessage(webSocket: WebSocket, bytes: ByteString) = dispatch(webSocket) {
        check(!relay)
        read(bytes.toByteArray())
    }

    override fun onMessage(webSocket: WebSocket, text: String) = dispatch(webSocket) {
        check(relay)
        val frame = JSONObject(text)
        when (frame.getString("t")) {
            "ping" -> check(webSocket.send("""{"t":"pong"}"""))
            "blob" -> read(Base64.decode(frame.getString("blob"), Base64.NO_WRAP))
        }
    }

    private fun read(bytes: ByteArray) {
        if (ready) {
            received(noise.decrypt(bytes))
        } else {
            noise.finish(bytes)
            ready = true
            opened()
        }
    }

    private fun write(bytes: ByteArray) {
        val ws = checkNotNull(socket)
        check(if (relay) ws.send(edgeJson("t" to "blob", "blob" to Base64.encodeToString(bytes, Base64.NO_WRAP)).toString())
            else ws.send(bytes.toByteString()))
    }

    fun send(bytes: ByteArray) = write(noise.encrypt(bytes))

    fun cancel() {
        socket?.cancel()
        socket = null
    }

    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = dispatch(webSocket) {
        val kind = when (t) {
            is java.net.UnknownHostException -> "dns_error"
            is java.net.SocketTimeoutException -> "socket_timeout"
            is javax.net.ssl.SSLException -> "tls_error"
            else -> "socket_error"
        }
        failed(kind, response?.code)
    }
    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) =
        dispatch(webSocket) { failed("socket_close", code) }
    override fun onClosed(webSocket: WebSocket, code: Int, reason: String) =
        dispatch(webSocket) { failed("socket_close", code) }

    private class LanCertificate(private val fingerprint: String) : X509TrustManager {
        fun matches(cert: X509Certificate) = cert.encoded.toByteString().sha256().hex().equals(fingerprint, true)
        override fun checkServerTrusted(chain: Array<out X509Certificate>, authType: String) {
            if (!matches(chain.first())) throw CertificateException("LAN certificate changed")
        }
        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String) {
            throw CertificateException("client certificate unsupported")
        }
        override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
    }

    companion object {
        private val http = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .retryOnConnectionFailure(false).build()
    }
}
