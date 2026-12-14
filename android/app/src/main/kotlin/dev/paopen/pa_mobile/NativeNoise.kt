package dev.paopen.pa_mobile

import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/** Single-use Noise_IK_25519_ChaChaPoly_SHA256 initiator. Accessed on the connection queue. */
internal class NativeNoise(privateKey: ByteArray, private val host: ByteArray) {
    private val local = X25519PrivateKeyParameters(privateKey)
    private val ephemeral = X25519PrivateKeyParameters(SecureRandom())
    private var chain = "Noise_IK_25519_ChaChaPoly_SHA256".toByteArray()
    private var hash = chain
    private lateinit var writer: CipherState
    private lateinit var reader: CipherState

    private fun mix(bytes: ByteArray) {
        hash = MessageDigest.getInstance("SHA-256").digest(hash + bytes)
    }

    private fun hkdf(secret: ByteArray): Pair<ByteArray, ByteArray> {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(chain, "HmacSHA256"))
        mac.init(SecretKeySpec(mac.doFinal(secret), "HmacSHA256"))
        val first = mac.doFinal(byteArrayOf(1))
        return first to mac.doFinal(first + 2.toByte())
    }

    private fun agree(key: X25519PrivateKeyParameters, remote: ByteArray): CipherState {
        val secret = ByteArray(32)
        key.generateSecret(X25519PublicKeyParameters(remote), secret, 0)
        val (ck, k) = hkdf(secret)
        chain = ck
        return CipherState(k)
    }

    fun start(payload: ByteArray): ByteArray {
        mix("pa-remote-v1".toByteArray())
        mix(host)
        val pub = ephemeral.generatePublicKey().encoded
        mix(pub)
        val static = agree(ephemeral, host).process(true, local.generatePublicKey().encoded, hash)
        mix(static)
        val body = agree(local, host).process(true, payload, hash)
        mix(body)
        return pub + static + body
    }

    fun finish(reply: ByteArray) {
        require(reply.size >= 48)
        val remote = reply.copyOf(32)
        mix(remote)
        agree(ephemeral, remote)
        agree(local, remote).process(false, reply.copyOfRange(32, reply.size), hash)
        val (tx, rx) = hkdf(byteArrayOf())
        writer = CipherState(tx)
        reader = CipherState(rx)
    }

    fun encrypt(bytes: ByteArray) = writer.process(true, bytes)
    fun decrypt(bytes: ByteArray) = reader.process(false, bytes)

    private class CipherState(key: ByteArray) {
        private val material = KeyParameter(key)
        private var counter = 0L
        fun process(encrypt: Boolean, input: ByteArray, ad: ByteArray = byteArrayOf()): ByteArray {
            val iv = ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN).putInt(0).putLong(counter++).array()
            val cipher = ChaCha20Poly1305()
            cipher.init(encrypt, AEADParameters(material, 128, iv, ad))
            val output = ByteArray(cipher.getOutputSize(input.size))
            val written = cipher.processBytes(input, 0, input.size, output, 0)
            cipher.doFinal(output, written)
            return output
        }
    }
}
