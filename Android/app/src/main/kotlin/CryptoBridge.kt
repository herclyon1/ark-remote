package ark.remote

import android.util.Base64
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/// Native digests for Logic/Stamina.swift `Hash` on Android (OSS #39): replaces hand-rolled
/// MD5 / SHA-256 / HMAC-SHA256 with Android JDK MessageDigest and javax.crypto.Mac.
internal object CryptoBridge {
    private val hexChars = "0123456789abcdef".toCharArray()

    fun start() {
        ArkRemoteAppDelegate.shared.registerCrypto(
            md5Hex = { msgB64 -> digestHex("MD5", decode(msgB64)) },
            sha256Hex = { msgB64 -> digestHex("SHA-256", decode(msgB64)) },
            hmacSHA256Hex = { keyB64, msgB64 -> hmacHex(decode(keyB64), decode(msgB64)) },
        )
    }

    private fun decode(b64: String): ByteArray =
        if (b64.isEmpty()) ByteArray(0) else Base64.decode(b64, Base64.NO_WRAP)

    private fun digestHex(alg: String, bytes: ByteArray): String =
        toHex(MessageDigest.getInstance(alg).digest(bytes))

    private fun hmacHex(key: ByteArray, msg: ByteArray): String {
        // JCA SecretKeySpec forbids an empty key array; per RFC 2104, an empty key is 0-padded to block size (64B).
        val keyBytes = if (key.isEmpty()) ByteArray(64) else key
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(keyBytes, "HmacSHA256"))
        return toHex(mac.doFinal(msg))
    }

    private fun toHex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = hexChars[v ushr 4]
            out[i * 2 + 1] = hexChars[v and 0x0F]
        }
        return String(out)
    }
}
