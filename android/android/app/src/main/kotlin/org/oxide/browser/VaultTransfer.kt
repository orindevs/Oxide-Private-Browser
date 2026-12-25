package org.oxide.browser

import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Passphrase-encrypted login export and import. No Android types, so it can be checked on the JVM.
 * Key: PBKDF2-HMAC-SHA256 (600 000 rounds, random 16-byte salt) from the user's passphrase.
 * MIN_PASSPHRASE is mirrored in Dart (VaultLimits.minPassphrase); raise both together.
 * Cipher: AES-256-GCM with a random 12-byte IV. The file is JSON with hex fields.
 * A wrong passphrase or a changed file fails the GCM tag check and returns null.
 */
object VaultTransfer {
    const val FORMAT = "oxide-vault"
    const val ITERATIONS = 600_000 // OWASP PBKDF2-HMAC-SHA256 floor; decrypt reads the stored count
    private const val MIN_ITERATIONS = 100_000
    private const val MAX_ITERATIONS = 2_000_000
    private const val SALT_BYTES = 16
    private const val IV_BYTES = 12
    const val MIN_PASSPHRASE = 8

    fun encrypt(plain: String, passphrase: String): String {
        require(passphrase.length >= MIN_PASSPHRASE) { "passphrase too short" }
        val rnd = SecureRandom()
        val salt = ByteArray(SALT_BYTES).also { rnd.nextBytes(it) }
        val iv = ByteArray(IV_BYTES).also { rnd.nextBytes(it) }
        val key = deriveKey(passphrase, salt, ITERATIONS)
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
            val plainBytes = plain.toByteArray(Charsets.UTF_8)
            val ct = try {
                cipher.doFinal(plainBytes)
            } finally {
                plainBytes.fill(0)
            }
            "{\"format\":\"$FORMAT\",\"version\":1,\"kdf\":\"PBKDF2-SHA256\",\"iterations\":$ITERATIONS," +
                "\"salt\":\"${hex(salt)}\",\"iv\":\"${hex(iv)}\",\"data\":\"${hex(ct)}\"}"
        } finally {
            key.fill(0)
        }
    }

    /** Returns the plain text, or null when the file is not an Oxide export or the passphrase is wrong. */
    fun decrypt(blob: String, passphrase: String): String? {
        var key: ByteArray? = null
        return try {
            if (field(blob, "format") != FORMAT || !Regex("\"version\"\\s*:\\s*1\\b").containsMatchIn(blob)) return null
            val iterations = Regex("\"iterations\"\\s*:\\s*(\\d+)").find(blob)?.groupValues?.get(1)?.toInt() ?: return null
            if (iterations < MIN_ITERATIONS || iterations > MAX_ITERATIONS) return null
            val salt = unhex(field(blob, "salt") ?: return null)
            val iv = unhex(field(blob, "iv") ?: return null)
            val data = unhex(field(blob, "data") ?: return null)
            if (salt.size != SALT_BYTES || iv.size != IV_BYTES) return null
            key = deriveKey(passphrase, salt, iterations)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
            val plainBytes = cipher.doFinal(data)
            try {
                String(plainBytes, Charsets.UTF_8)
            } finally {
                plainBytes.fill(0)
            }
        } catch (e: Exception) {
            null
        } finally {
            key?.fill(0)
        }
    }

    private fun field(blob: String, name: String): String? =
        Regex("\"$name\"\\s*:\\s*\"([^\"]*)\"").find(blob)?.groupValues?.get(1)

    private fun deriveKey(passphrase: String, salt: ByteArray, iterations: Int): ByteArray {
        val chars = passphrase.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, 256)
        return try {
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            chars.fill('\u0000')
        }
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    private fun unhex(s: String): ByteArray {
        require(s.length % 2 == 0 && s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) { "bad hex" }
        return ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
    }
}
