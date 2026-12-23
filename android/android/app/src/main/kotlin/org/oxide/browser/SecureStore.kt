// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Small encrypted key/value store for the Oxide Sync recovery phrase (sync).
 * AES-256-GCM key in AndroidKeyStore. The key does not require biometrics, so sync runs in the background.
 * Values are stored as ciphertext in SharedPreferences and are never written in plaintext.
 */
object SecureStore {
    private const val PREFS = "oxide_secure"
    private const val ALIAS = "oxide_secure_key"
    private const val TRANSFORM = "AES/GCM/NoPadding"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    /**
     * Stores [value] durably: commit(), not apply(), so success is only reported once the
     * write is on disk. Returns false when the disk write failed; the caller must
     * not tell the user the value (e.g. the sync phrase) is saved in that case.
     */
    fun put(ctx: Context, name: String, value: String): Boolean {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val plain = value.toByteArray(Charsets.UTF_8)
        val ct = try {
            cipher.doFinal(plain)
        } finally {
            plain.fill(0)
        }
        return ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("$name.ct", Base64.encodeToString(ct, Base64.NO_WRAP))
            .putString("$name.iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .commit()
    }

    fun get(ctx: Context, name: String): String? {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ct = prefs.getString("$name.ct", null)
        val iv = prefs.getString("$name.iv", null)
        if (ct.isNullOrEmpty() && iv.isNullOrEmpty()) return null
        // Half-present (ciphertext xor IV) is corruption, not "no value": reporting null
        // would let a fresh create/join silently overwrite the surviving half.
        if (ct.isNullOrEmpty() || iv.isNullOrEmpty()) throw IllegalStateException("corrupt_secure_store")
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)))
        return String(cipher.doFinal(Base64.decode(ct, Base64.NO_WRAP)), Charsets.UTF_8)
    }

    /** Durable delete: returns false when the removal did not reach disk. */
    fun delete(ctx: Context, name: String): Boolean =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .remove("$name.ct").remove("$name.iv").commit()
}
