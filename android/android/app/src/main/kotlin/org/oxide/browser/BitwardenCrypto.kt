// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Bitwarden-compatible client crypto for the fetch-on-tap login mode.
 * The server (Bitwarden cloud or self-hosted Vaultwarden) only ever
 * holds ciphertext; decryption happens here, in memory, for the one
 * login the user picks. Nothing is persisted: the master password,
 * master key and user key exist only for the duration of one fetch.
 *
 * Supported: PBKDF2-HMAC-SHA256 accounts and EncString type 2
 * (AES-256-CBC + HMAC-SHA256), which is what current Bitwarden and
 * Vaultwarden servers issue. Argon2id accounts are reported honestly
 * by the Dart layer instead of being half-supported here.
 */
internal object BitwardenCrypto {
    private fun b64(bytes: ByteArray): String =
        Base64.encodeToString(bytes, Base64.NO_WRAP)

    private fun unb64(text: String): ByteArray = Base64.decode(text, Base64.DEFAULT)

    private fun pbkdf2(password: ByteArray, salt: ByteArray, iterations: Int, bits: Int): ByteArray {
        // PBEKeySpec takes chars; Bitwarden feeds raw bytes. Passwords
        // here are the master password (UTF-8) or the master key, both
        // handled byte-exactly by mapping bytes to chars 1:1 through
        // ISO-8859-1, which SecretKeyFactory's PBKDF2 encodes back to
        // the same bytes on Android (UTF-8 for chars < 128, and the
        // provider uses the low byte for the rest). To avoid relying
        // on that, derive manually with HMAC-SHA256 instead.
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(password, "HmacSHA256"))
        val out = ByteArray(bits / 8)
        var offset = 0
        var block = 1
        while (offset < out.size) {
            mac.reset()
            mac.update(salt)
            mac.update(
                byteArrayOf(
                    (block ushr 24).toByte(),
                    (block ushr 16).toByte(),
                    (block ushr 8).toByte(),
                    block.toByte(),
                ),
            )
            var u = mac.doFinal()
            val t = u.copyOf()
            for (i in 1 until iterations) {
                mac.reset()
                u = mac.doFinal(u)
                for (j in t.indices) t[j] = (t[j].toInt() xor u[j].toInt()).toByte()
            }
            val take = minOf(t.size, out.size - offset)
            System.arraycopy(t, 0, out, offset, take)
            offset += take
            block++
        }
        return out
    }

    private fun hkdfExpand(prk: ByteArray, info: String, length: Int): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(prk, "HmacSHA256"))
        val out = ByteArray(length)
        var previous = ByteArray(0)
        var offset = 0
        var counter = 1
        while (offset < length) {
            mac.reset()
            mac.update(previous)
            mac.update(info.toByteArray(Charsets.UTF_8))
            mac.update(counter.toByte())
            previous = mac.doFinal()
            val take = minOf(previous.size, length - offset)
            System.arraycopy(previous, 0, out, offset, take)
            offset += take
            counter++
        }
        return out
    }

    /** Master key = PBKDF2-HMAC-SHA256(password, email-lowercase, iterations). */
    fun masterKey(email: String, password: String, iterations: Int): ByteArray =
        pbkdf2(
            password.toByteArray(Charsets.UTF_8),
            email.trim().lowercase().toByteArray(Charsets.UTF_8),
            iterations,
            256,
        )

    /** Login hash sent to the server: PBKDF2(masterKey, password, 1), base64. */
    fun masterPasswordHash(masterKey: ByteArray, password: String): String =
        b64(pbkdf2(masterKey, password.toByteArray(Charsets.UTF_8), 1, 256))

    /** HKDF-stretched master key: enc(32) || mac(32). */
    private fun stretched(masterKey: ByteArray): ByteArray =
        hkdfExpand(masterKey, "enc", 32) + hkdfExpand(masterKey, "mac", 32)

    /** Decrypts an EncString type 2 with a 64-byte enc||mac key. */
    fun decryptEncString(encString: String, key64: ByteArray): String =
        String(decryptEncStringBytes(encString, key64), Charsets.UTF_8)

    fun decryptEncStringBytes(encString: String, key64: ByteArray): ByteArray {
        require(key64.size == 64) { "bad key" }
        val body = encString.substringAfter('.', "")
        val parts = body.split('|')
        require(encString.startsWith("2.") && parts.size == 3) { "unsupported encstring" }
        val iv = unb64(parts[0])
        val cipherText = unb64(parts[1])
        val macGiven = unb64(parts[2])
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key64.copyOfRange(32, 64), "HmacSHA256"))
        mac.update(iv)
        val macExpected = mac.doFinal(cipherText)
        require(MessageDigest.isEqual(macExpected, macGiven)) { "mac mismatch" }
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            SecretKeySpec(key64.copyOfRange(0, 32), "AES"),
            IvParameterSpec(iv),
        )
        return cipher.doFinal(cipherText)
    }

    /** Encrypts to an EncString type 2 with a 64-byte enc||mac key. */
    fun encryptEncString(plainText: String, key64: ByteArray): String {
        require(key64.size == 64) { "bad key" }
        val iv = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(
            Cipher.ENCRYPT_MODE,
            SecretKeySpec(key64.copyOfRange(0, 32), "AES"),
            IvParameterSpec(iv),
        )
        val cipherText = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key64.copyOfRange(32, 64), "HmacSHA256"))
        mac.update(iv)
        val macBytes = mac.doFinal(cipherText)
        return "2.${b64(iv)}|${b64(cipherText)}|${b64(macBytes)}"
    }

    /**
     * Full unlock: returns the login hash for the token request and
     * the decrypted user key (base64, 64 bytes) for field decryption.
     * [protectedKey] is the account's EncString from the token/sync
     * response. Both values live only in memory for one fetch.
     */
    fun unlock(
        email: String,
        password: String,
        iterations: Int,
        protectedKey: String,
    ): Map<String, String> {
        val master = masterKey(email, password, iterations)
        // The protected key decrypts to the raw 64-byte user key.
        val userKey = decryptEncStringBytes(protectedKey, stretched(master))
        require(userKey.size == 64) { "bad user key" }
        return mapOf(
            "loginHash" to masterPasswordHash(master, password),
            "userKey" to b64(userKey),
        )
    }

    fun loginHashOnly(email: String, password: String, iterations: Int): String =
        masterPasswordHash(masterKey(email, password, iterations), password)
}
