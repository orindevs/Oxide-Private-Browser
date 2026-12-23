package org.oxide.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One-time step when the GeckoView engine first runs.
 *
 * The app's own data (vault, tabs, groups, bookmarks, history, settings, filter lists) is kept.
 * The old WebView cookies and site storage are not moved, because the engine owns them. They are
 * cleared once so no old sign-in lingers, and the user sees a one-time notice that sites will ask
 * them to sign in again.
 */
object EngineMigration {
    private const val PREFS = "oxide_engine"
    private const val KEY_DONE = "gecko_migrated_v1"
    private const val KEY_NOTICE = "gecko_notice_pending"

    /** A clear that never reports must not wedge the retry guard for the process lifetime. */
    private const val CLEAR_TIMEOUT_MS = 15_000L
    private val inFlight = AtomicBoolean(false)
    private val main = Handler(Looper.getMainLooper())

    /**
     * Starts the one-time clear if it has not succeeded yet. Returns true when a clear was started
     * now. migration is marked done (and the notice armed) only after the legacy clear
     * reports no errors; on failure or timeout nothing is marked, so the next engine start retries
     * instead of leaving old sign-ins behind while claiming they were cleared.
     */
    fun runOnce(context: Context): Boolean {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(KEY_DONE, false)) return false
        if (!inFlight.compareAndSet(false, true)) return false
        val settled = AtomicBoolean(false)
        val timeout = Runnable {
            if (settled.compareAndSet(false, true)) {
                inFlight.set(false)
                DebugLog.add("app", "engine migration clear timed out; will retry", persist = true)
            }
        }
        main.postDelayed(timeout, CLEAR_TIMEOUT_MS)
        BurnManager.clearLegacyWebData(app, cookies = true, cache = true, siteData = true) { errors ->
            if (!settled.compareAndSet(false, true)) return@clearLegacyWebData
            main.removeCallbacks(timeout)
            inFlight.set(false)
            if (errors.isEmpty()) {
                // commit(), not apply(): the done flag must be durable before we stop retrying.
                val saved = runCatching {
                    prefs.edit().putBoolean(KEY_DONE, true).putBoolean(KEY_NOTICE, true).commit()
                }.getOrDefault(false)
                if (!saved) {
                    DebugLog.add("app", "engine migration state not saved; will retry", persist = true)
                }
            } else {
                // Error tags only (no addresses): safe to persist for diagnosis.
                DebugLog.add("app", "engine migration clear failed: ${errors.joinToString(",")}", persist = true)
            }
        }
        return true
    }

    /** True once after the migration ran. Reading it clears it, so the notice shows only once. */
    fun takeNotice(context: Context): Boolean {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pending = prefs.getBoolean(KEY_NOTICE, false)
        if (pending) prefs.edit().putBoolean(KEY_NOTICE, false).apply()
        return pending
    }
}
