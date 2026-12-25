// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

/**
 * Creates an AES-256-GCM AndroidKeyStore key, preferring StrongBox
 * (discrete secure element, API 28+) and falling back to the regular
 * Keystore (TEE where the device provides one) when StrongBox is
 * absent or refuses. Only the generation path is affected: an existing
 * key under [alias] is returned untouched, so upgrading the app never
 * rotates a key that stored ciphertext depends on.
 *
 * [configure] adds caller-specific requirements (e.g. the vault's
 * per-use biometric auth) to the spec before generation.
 */
internal object HardwareKeyStore {
    fun aesGcmKey(
        alias: String,
        configure: (KeyGenParameterSpec.Builder) -> Unit = {},
    ): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }

        fun generate(strongBox: Boolean): SecretKey {
            val builder = KeyGenParameterSpec.Builder(
                alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
            if (strongBox && Build.VERSION.SDK_INT >= 28) {
                builder.setIsStrongBoxBacked(true)
            }
            configure(builder)
            val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            gen.init(builder.build())
            return gen.generateKey()
        }

        if (Build.VERSION.SDK_INT >= 28) {
            try {
                return generate(strongBox = true)
            } catch (e: StrongBoxUnavailableException) {
                // No secure element on this device: fall through to the
                // regular Keystore. A half-created alias must not shadow
                // the fallback generation.
                runCatching {
                    KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                        .deleteEntry(alias)
                }
            }
        }
        return generate(strongBox = false)
    }
}

/**
 * Phase-1 encrypted local store for history, bookmarks and settings.
 *
 * One AES-256-GCM secret key lives in AndroidKeyStore (StrongBox where
 * available, see [HardwareKeyStore]) and never leaves the native side:
 * Dart sends the JSON it already holds in memory and receives an
 * opaque envelope string (`oxe1.<iv>.<ciphertext>`, base64url) to keep
 * in SharedPreferences under the same key the plaintext used to occupy.
 * The preferences key name is bound as GCM additional authenticated
 * data, so an envelope copied under a different key (another profile,
 * the `_bak` copy, settings vs history) does not decrypt there.
 *
 * Unlike the password vault this key needs no biometric per use:
 * history/bookmarks/settings must load at start-up and in the
 * background, and the threat it answers is offline extraction of the
 * app's private storage (device image, leaked backup of the prefs
 * file), not someone holding the unlocked phone. The vault keeps its
 * stronger biometric-bound key; the sync phrase keeps [SecureStore].
 */
object LocalStoreCrypto {
    private const val ALIAS = "oxide_local_data_key_v1"
    private const val TRANSFORM = "AES/GCM/NoPadding"
    private const val ENVELOPE_PREFIX = "oxe1."

    /** Refuse absurd payloads rather than allocating unbounded buffers. */
    private const val MAX_CHARS = 8_000_000

    private val KEY_NAME = Regex("^[A-Za-z0-9_.\\-]{1,160}$")

    private fun aad(keyName: String): ByteArray =
        "oxide-local-v1:$keyName".toByteArray(Charsets.UTF_8)

    @Synchronized
    fun encrypt(keyName: String, plaintext: String): String {
        require(KEY_NAME.matches(keyName)) { "bad_key_name" }
        require(plaintext.length <= MAX_CHARS) { "too_large" }
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, HardwareKeyStore.aesGcmKey(ALIAS))
        cipher.updateAAD(aad(keyName))
        val plain = plaintext.toByteArray(Charsets.UTF_8)
        val ct = try {
            cipher.doFinal(plain)
        } finally {
            plain.fill(0)
        }
        val flags = Base64.URL_SAFE or Base64.NO_WRAP
        return ENVELOPE_PREFIX +
            Base64.encodeToString(cipher.iv, flags) + "." +
            Base64.encodeToString(ct, flags)
    }

    @Synchronized
    fun decrypt(keyName: String, envelope: String): String {
        require(KEY_NAME.matches(keyName)) { "bad_key_name" }
        require(envelope.length <= MAX_CHARS + 1024) { "too_large" }
        require(envelope.startsWith(ENVELOPE_PREFIX)) { "bad_envelope" }
        val parts = envelope.removePrefix(ENVELOPE_PREFIX).split(".")
        require(parts.size == 2) { "bad_envelope" }
        val flags = Base64.URL_SAFE or Base64.NO_WRAP
        val iv = Base64.decode(parts[0], flags)
        val ct = Base64.decode(parts[1], flags)
        require(iv.size in 12..16) { "bad_envelope" }
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(
            Cipher.DECRYPT_MODE,
            HardwareKeyStore.aesGcmKey(ALIAS),
            GCMParameterSpec(128, iv),
        )
        cipher.updateAAD(aad(keyName))
        // AEADBadTagException on tamper / wrong key name: propagates,
        // the caller treats the stored value as corrupt and must not
        // overwrite it.
        val plain = cipher.doFinal(ct)
        return try {
            String(plain, Charsets.UTF_8)
        } finally {
            plain.fill(0)
        }
    }

    /**
     * Creates the key if absent and reports where it lives, honestly:
     * `securityLevel` is `strongbox`, `tee`, `software` or `unknown`.
     * A software-backed key (emulator / broken Keystore) is reported as
     * such, never dressed up as hardware.
     */
    @Synchronized
    fun status(): Map<String, Any> {
        val key = HardwareKeyStore.aesGcmKey(ALIAS)
        var level = "unknown"
        var hardware = false
        var strongBox = false
        runCatching {
            val factory = SecretKeyFactory.getInstance(key.algorithm, "AndroidKeyStore")
            val info = factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo
            if (Build.VERSION.SDK_INT >= 31) {
                when (info.securityLevel) {
                    KeyProperties.SECURITY_LEVEL_STRONGBOX -> {
                        level = "strongbox"; hardware = true; strongBox = true
                    }
                    KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> {
                        level = "tee"; hardware = true
                    }
                    KeyProperties.SECURITY_LEVEL_SOFTWARE -> level = "software"
                    else -> level = "unknown"
                }
            } else {
                @Suppress("DEPRECATION")
                hardware = info.isInsideSecureHardware
                level = if (hardware) "tee" else "software"
            }
        }
        return mapOf(
            "ok" to true,
            "available" to true,
            "hardwareBacked" to hardware,
            "strongBox" to strongBox,
            "securityLevel" to level,
            "keySize" to 256,
        )
    }
}
