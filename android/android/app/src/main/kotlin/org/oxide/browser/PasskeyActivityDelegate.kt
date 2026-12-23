package org.oxide.browser

import android.app.Activity
import android.app.AlertDialog
import android.app.PendingIntent
import android.content.Intent
import android.os.Handler
import android.os.Looper
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Passkeys / WebAuthn (Issue 4: Google passkey 2-step showed no prompt).
 *
 * GeckoView 162 does the WebAuthn ceremony itself, but it cannot show the
 * system credential UI on its own:
 * - A passkey held by Google Play services (the usual Google-account case)
 * goes through Fido2PrivilegedApiClient, which hands GeckoView a
 * [PendingIntent]. GeckoView then calls
 * [GeckoRuntime.ActivityDelegate.onStartActivityForResult] and waits for
 * the embedder to launch it and return the result Intent.
 * - On Android 14+ a passkey held by another credential provider goes
 * through Credential Manager inside GeckoView and needs no delegate.
 *
 * Oxide never set an activity delegate, so the Play-services path failed
 * inside GeckoView before any prompt could appear (accounts.google.com sat
 * on "verifying" with nothing to tap). This delegate is that missing half:
 * it launches the PendingIntent from the foreground Activity and completes
 * the GeckoResult exactly once with the result, or exceptionally when the
 * user cancels / there is no Activity / the launch fails, which GeckoView
 * surfaces to the page as a cancelled WebAuthn request.
 *
 * No origin, relying-party id or credential data is logged.
 */
object PasskeyActivityDelegate : GeckoRuntime.ActivityDelegate {

    /** Request code for the system passkey prompt. MainActivity routes its result here. */
    const val REQUEST_PASSKEY = 4005

    private val main = Handler(Looper.getMainLooper())

    /** The one passkey prompt in flight, if any. Guarded by [lock]. */
    private var pending: GeckoResult<Intent>? = null
    private val lock = Any()

    override fun onStartActivityForResult(intent: PendingIntent): GeckoResult<Intent> {
        val result = GeckoResult<Intent>()
        synchronized(lock) {
            if (pending != null) {
                // One system prompt at a time: a second request cannot share
                // the first prompt's result, so it is refused at once.
                DebugLog.add("passkey", "[passkey] refused: a prompt is already open")
                result.completeExceptionally(IllegalStateException("A passkey prompt is already open"))
                return result
            }
            pending = result
        }
        // The credential UI is a separate screen: burn-on-exit must not wipe
        // while it is open (same rule as the file picker).
        ExternalLaunch.begin()
        val launch = Runnable {
            val activity = ActivityHolder.current()
            if (activity == null) {
                DebugLog.add("passkey", "[passkey] no foreground activity")
                finish(result) {
                    it.completeExceptionally(IllegalStateException("No foreground activity for the passkey prompt"))
                }
                return@Runnable
            }
            try {
                @Suppress("DEPRECATION")
                activity.startIntentSenderForResult(
                    intent.intentSender,
                    REQUEST_PASSKEY,
                    null,
                    0,
                    0,
                    0,
                )
                DebugLog.add("passkey", "[passkey] system prompt launched")
            } catch (e: Exception) {
                // ActivityNotFoundException / SendIntentException on devices
                // whose Play services FIDO UI does not resolve: answer the
                // page instead of crashing the process.
                DebugLog.add("passkey", "[passkey] launch failed: ${e.javaClass.simpleName}")
                finish(result) { it.completeExceptionally(e) }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) launch.run() else main.post(launch)
        return result
    }

    /** MainActivity passes the system prompt's result here. Completes the pending request once. */
    fun onActivityResult(resultCode: Int, data: Intent?) {
        val result = synchronized(lock) {
            val p = pending
            pending = null
            p
        } ?: return
        ExternalLaunch.cancelOne()
        if (resultCode == Activity.RESULT_OK && data != null) {
            DebugLog.add("passkey", "[passkey] prompt returned a credential")
            result.complete(data)
        } else {
            DebugLog.add("passkey", "[passkey] prompt cancelled (resultCode=$resultCode)")
            result.completeExceptionally(IllegalStateException("Passkey prompt was cancelled"))
        }
    }

    /** Activity finishing while a prompt is open: answer GeckoView so the page is not left waiting. */
    fun cancelPending() {
        val result = synchronized(lock) {
            val p = pending
            pending = null
            p
        } ?: return
        ExternalLaunch.cancelOne()
        result.completeExceptionally(IllegalStateException("Activity finished during the passkey prompt"))
    }

    /** Completes [result] only if it is still the pending request (exactly-once). */
    private fun finish(result: GeckoResult<Intent>, complete: (GeckoResult<Intent>) -> Unit) {
        val stillPending = synchronized(lock) {
            if (pending === result) {
                pending = null
                true
            } else {
                false
            }
        }
        if (stillPending) {
            ExternalLaunch.cancelOne()
            complete(result)
        }
    }

    /**
     * WebAuthn related-origin consent (GeckoView 161+ PromptDelegate): the
     * site's origin differs from the passkey's relying-party id, so the user
     * must agree before GeckoView continues. Without an override the prompt
     * is dismissed and the sign-in silently fails. The origin and rpId are
     * shown to the user (that is the point of the consent) but never logged.
     */
    fun relatedOrigin(
        prompt: GeckoSession.PromptDelegate.WebAuthnRelatedOriginPrompt,
        done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>,
    ) {
        val answered = AtomicBoolean(false)
        fun answer(allow: Boolean) {
            if (answered.compareAndSet(false, true)) {
                done.complete(prompt.confirm(if (allow) AllowOrDeny.ALLOW else AllowOrDeny.DENY))
            }
        }
        val show = Runnable {
            val activity = ActivityHolder.current()
            if (activity == null) {
                answer(false)
                return@Runnable
            }
            val verb = if (prompt.isCreate) "create a passkey" else "use a passkey"
            try {
                AlertDialog.Builder(activity)
                    .setTitle("Use passkey for another site?")
                    .setMessage(
                        "${prompt.origin} wants to $verb registered for ${prompt.rpId}. " +
                            "Only allow this if you trust both sites.",
                    )
                    .setPositiveButton("Allow") { _, _ -> answer(true) }
                    .setNegativeButton("Deny") { _, _ -> answer(false) }
                    .setOnCancelListener { answer(false) }
                    .setOnDismissListener { answer(false) }
                    .show()
            } catch (_: Exception) {
                answer(false)
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) show.run() else main.post(show)
    }
}
