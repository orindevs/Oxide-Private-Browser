// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

/**
 * Password vault storage (vault).
 * - AES-256-GCM key in AndroidKeyStore, unusable without a strong biometric (per-use auth).
 * - The whole login list is one encrypted JSON blob in SharedPreferences.
 * - Every read and write shows a BiometricPrompt bound to the cipher (CryptoObject).
 * - Biometric enrollment changes invalidate the key; the app then offers a reset.
 */
object VaultBridge {
    private const val PREFS = "oxide_vault"
    private const val KEY_CT = "ct"
    private const val KEY_IV = "iv"
    private const val ALIAS = "oxide_vault_key"
    private const val TRANSFORM = "AES/GCM/NoPadding"
    private const val AUTH = BiometricManager.Authenticators.BIOMETRIC_STRONG

    fun available(ctx: Context): Boolean =
        BiometricManager.from(ctx).canAuthenticate(AUTH) == BiometricManager.BIOMETRIC_SUCCESS

    /**
     * Tab lock gates a screen, not a Keystore key, so it must work on
     * devices whose face unlock is only BIOMETRIC_WEAK (common on Vivo /
     * Oppo / Xiaomi) and on PIN/pattern-only devices. Requiring
     * BIOMETRIC_STRONG here made the toggle refuse to turn on — reported
     * as "biometric lock wasn't working" — even though the device had a
     * perfectly good lock. The vault key above stays STRONG-only.
     */
    private const val TAB_LOCK_AUTH =
        BiometricManager.Authenticators.BIOMETRIC_WEAK or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL

    fun tabLockAvailable(ctx: Context): Boolean = tabLockAuthenticators(ctx) != null

    /**
     * Best authenticator mask this device can actually prompt with, or
     * null when there is no usable lock at all.
     *
     * The combined WEAK|DEVICE_CREDENTIAL check alone is not reliable:
     * some OEM builds (reported on the Private Home toggle) answer it
     * with NONE_ENROLLED / NO_HARDWARE — or throw — even though a PIN
     * and/or a weak face unlock is set up, so the toggle refused to
     * turn on. Probe each authenticator separately and fall back to
     * KeyguardManager.isDeviceSecure (a PIN/pattern/password is set),
     * which is exactly what a DEVICE_CREDENTIAL prompt needs.
     */
    fun tabLockAuthenticators(ctx: Context): Int? {
        val manager = runCatching { BiometricManager.from(ctx) }.getOrNull()
        fun can(mask: Int): Boolean = runCatching {
            manager?.canAuthenticate(mask) == BiometricManager.BIOMETRIC_SUCCESS
        }.getOrDefault(false)
        if (can(TAB_LOCK_AUTH)) return TAB_LOCK_AUTH
        val deviceSecure = runCatching {
            (ctx.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)
                ?.isDeviceSecure == true
        }.getOrDefault(false)
        if (deviceSecure) return BiometricManager.Authenticators.DEVICE_CREDENTIAL
        if (can(BiometricManager.Authenticators.DEVICE_CREDENTIAL)) {
            return BiometricManager.Authenticators.DEVICE_CREDENTIAL
        }
        if (can(BiometricManager.Authenticators.BIOMETRIC_WEAK)) {
            return BiometricManager.Authenticators.BIOMETRIC_WEAK
        }
        if (can(BiometricManager.Authenticators.BIOMETRIC_STRONG)) {
            return BiometricManager.Authenticators.BIOMETRIC_STRONG
        }
        return null
    }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= 30) {
            spec.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            spec.setUserAuthenticationValidityDurationSeconds(-1)
        }
        gen.init(spec.build())
        return gen.generateKey()
    }

    private fun prompt(
        activity: FragmentActivity,
        cipher: Cipher,
        title: String,
        onSuccess: (Cipher) -> Unit,
        onFail: (String) -> Unit
    ) {
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                val c = result.cryptoObject?.cipher
                if (c != null) onSuccess(c) else onFail("no_crypto")
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                onFail("auth_error:$errorCode")
            }
        }
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .setSubtitle("Oxide Password Vault")
            .setNegativeButtonText("Cancel")
            .setAllowedAuthenticators(AUTH)
            .build()
        // (Bug B): a prompt that cannot be shown must fail closed, not throw into the UI thread.
        try {
            BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback)
                .authenticate(info, BiometricPrompt.CryptoObject(cipher))
        } catch (t: Throwable) {
            DebugLog.add("vault", "biometric prompt threw ${t.javaClass.simpleName}", persist = false)
            onFail("prompt_error")
        }
    }

    /** Returns the decrypted JSON list ("" when the vault is empty). */
    fun read(activity: FragmentActivity, onDone: (Result<String>) -> Unit) {
        val prefs = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ct = prefs.getString(KEY_CT, null)
        val iv = prefs.getString(KEY_IV, null)
        if (ct.isNullOrEmpty() && iv.isNullOrEmpty()) {
            onDone(Result.success("[]"))
            return
        }
        if (ct.isNullOrEmpty() || iv.isNullOrEmpty()) {
            // Half a vault is corruption, not an empty vault. Reporting ""
            // would let the next save overwrite the surviving ciphertext.
            onDone(Result.failure(IllegalStateException("corrupt_vault")))
            return
        }
        try {
            val cipher = Cipher.getInstance(TRANSFORM)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)))
            prompt(activity, cipher, "Unlock vault",
                onSuccess = { c ->
                    runCatching {
                        val plain = c.doFinal(Base64.decode(ct, Base64.NO_WRAP))
                        try {
                            String(plain, Charsets.UTF_8)
                        } finally {
                            plain.fill(0)
                        }
                    }.let { onDone(it) }
                },
                onFail = { reason -> onDone(Result.failure(IllegalStateException(reason))) })
        } catch (t: Throwable) {
            onDone(Result.failure(vaultFailure(t)))
        }
    }

    fun write(activity: FragmentActivity, json: String, onDone: (Result<Unit>) -> Unit) {
        // Never overwrite a half-present vault; reset is the recovery path.
        val existing = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val hasCt = !existing.getString(KEY_CT, null).isNullOrEmpty()
        val hasIv = !existing.getString(KEY_IV, null).isNullOrEmpty()
        if (hasCt != hasIv) {
            onDone(Result.failure(IllegalStateException("corrupt_vault")))
            return
        }
        try {
            val cipher = Cipher.getInstance(TRANSFORM)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            prompt(activity, cipher, "Save to vault",
                onSuccess = { c ->
                    // Encrypt and commit() off the main thread, and only report
                    // success once the write is durable. apply() could lose a save the
                    // user was told had succeeded if the process died right after.
                    Thread {
                        val result = runCatching {
                            val plain = json.toByteArray(Charsets.UTF_8)
                            val ct = try {
                                c.doFinal(plain)
                            } finally {
                                plain.fill(0)
                            }
                            val committed = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                                .putString(KEY_CT, Base64.encodeToString(ct, Base64.NO_WRAP))
                                .putString(KEY_IV, Base64.encodeToString(c.iv, Base64.NO_WRAP))
                                .commit()
                            if (!committed) throw IllegalStateException("vault_write_failed")
                        }
                        Handler(Looper.getMainLooper()).post { onDone(result.map { }) }
                    }.start()
                },
                onFail = { reason -> onDone(Result.failure(IllegalStateException(reason))) })
        } catch (t: Throwable) {
            onDone(Result.failure(vaultFailure(t)))
        }
    }

    /** Biometric enrollment changed: the key is gone for good. Report a stable code. */
    private fun vaultFailure(t: Throwable): Throwable =
        if (t is android.security.keystore.KeyPermanentlyInvalidatedException) {
            IllegalStateException("key_invalidated")
        } else {
            t
        }

    /**
     * Confirmation before deleting every saved login (Clear Browsing Data).
     * No CryptoObject: it opens nothing, it only stops an accidental or unattended wipe.
     * Calls back with "ok", "biometrics_unavailable", or "auth_error:<code>".
     */
    /** Single-use, short-lived authorization minted only by a successful
     *  [confirmClear] biometric prompt; [reset] requires it. */
    @Volatile private var resetAuthorizedUntilMs = 0L

    fun confirmClear(activity: FragmentActivity, onDone: (String) -> Unit) =
        confirmPrompt(activity, "Delete all saved logins?", "This removes every saved password. It cannot be undone.", { reason ->
            if (reason == "ok") resetAuthorizedUntilMs = System.currentTimeMillis() + 60_000L
            onDone(reason)
        })

    /**
     * Biometric Tab Lock. Shows a fingerprint or face prompt before private tabs are shown again.
     * No CryptoObject: it opens nothing, it only gates the screen. Same reasons as confirmClear.
     */
    fun confirmUnlock(activity: FragmentActivity, onDone: (String) -> Unit) {
        // Prompt with the mask this device actually supports (see
        // tabLockAuthenticators); the combined mask alone can be
        // refused by OEM builds even when a PIN/face lock exists.
        val mask = tabLockAuthenticators(activity)
        if (mask == null) {
            onDone("biometrics_unavailable")
            return
        }
        confirmPrompt(
            activity, "Unlock private tabs",
            "Use your fingerprint, face, or device PIN to show your private tabs.",
            onDone, mask,
        )
    }

    private fun confirmPrompt(
        activity: FragmentActivity, title: String, subtitle: String, onDone: (String) -> Unit,
        authenticators: Int = AUTH,
    ) {
        // (grid crash hardening): a biometric call that throws must answer once, never crash the app.
        val available = runCatching {
            BiometricManager.from(activity).canAuthenticate(authenticators) == BiometricManager.BIOMETRIC_SUCCESS
        }.getOrElse { t ->
            DebugLog.add("vault", "biometric check threw ${t.javaClass.simpleName}", persist = false)
            false
        } || (authenticators and BiometricManager.Authenticators.DEVICE_CREDENTIAL != 0 &&
            runCatching {
                (activity.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)
                    ?.isDeviceSecure == true
            }.getOrDefault(false))
        if (!available) {
            onDone("biometrics_unavailable")
            return
        }
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                onDone("ok")
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                onDone("auth_error:$errorCode")
            }
        }
        try {
            val builder = BiometricPrompt.PromptInfo.Builder()
                .setTitle(title)
                .setSubtitle(subtitle)
                .setAllowedAuthenticators(authenticators)
            // A negative button is forbidden when DEVICE_CREDENTIAL is
            // allowed; the system provides its own cancel/PIN path.
            if (authenticators and BiometricManager.Authenticators.DEVICE_CREDENTIAL == 0) {
                builder.setNegativeButtonText("Cancel")
            }
            val info = builder.build()
            BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback).authenticate(info)
        } catch (t: Throwable) {
            // The prompt could not be shown. Answer once, so the caller fails closed and nothing crashes.
            DebugLog.add("vault", "biometric prompt threw ${t.javaClass.simpleName}", persist = false)
            onDone("prompt_error")
        }
    }

    /**
     * Deletes all stored logins and the Keystore key (used after biometric re-enrollment).
     * The ciphertext clear is committed to disk BEFORE the key is deleted, and the
     * result is reported. The old order (async clear, immediate key delete) could leave
     * ciphertext whose key was gone, which then failed as generic corruption. If the clear
     * cannot be made durable, the key is kept so the vault stays readable and reset can be
     * retried. Returns true only when both halves are gone.
     */
    fun reset(ctx: Context): Boolean {
        // Native authentication gate: only a fresh confirmClear success
        // authorizes deleting the vault, whatever Dart asked for.
        if (System.currentTimeMillis() > resetAuthorizedUntilMs) return false
        resetAuthorizedUntilMs = 0L
        val cleared = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().commit()
        if (!cleared) return false
        return runCatching {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS)
        }.isSuccess
    }
}
