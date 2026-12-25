// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebStorage
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Native wipe used by the Burn button, the notification action, and burn-on-exit. */
object BurnManager {
    const val PREFS = "oxide_native"
    const val KEY_BURN_ON_EXIT = "burn_on_exit"

    /** The delay, in ms, between the app going to the background and a burn-on-exit wipe. */
    const val KEY_BURN_DELAY_MS = "burn_on_exit_delay_ms"
    const val DEFAULT_BURN_DELAY_MS = 60_000L

    /** The longest a burn waits for the storage callbacks before it reports a timeout. */
    private const val WIPE_TIMEOUT_MS = 15_000L

    /**
     * Legacy cache-file deletion runs here. The framework WebView stores
     * (CookieManager, WebStorage) must NOT: they are bound to the UI thread
     * that created the WebView provider, and calling them from this worker
     * (a thread with no Looper) could silently never deliver the
     * removeAllCookies callback, so every Burn waited out the full
     * [WIPE_TIMEOUT_MS] and reported failure.
     */
    private val legacyWorker = Executors.newSingleThreadExecutor()

    /** Legacy wipe budget: far under [WIPE_TIMEOUT_MS], so a stuck legacy callback cannot hold a Burn hostage. */
    private const val LEGACY_TIMEOUT_MS = 8_000L
    private val main = Handler(Looper.getMainLooper())
    /** Bumped per burn; a late/timed-out completion from an older burn
     *  must not stop Tor or the notice for a newer private/Tor session. */
    private val burnGeneration = java.util.concurrent.atomic.AtomicLong(0)

    fun burnOnExitEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_BURN_ON_EXIT, true)

    fun burnDelayMs(context: Context): Long =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(KEY_BURN_DELAY_MS, DEFAULT_BURN_DELAY_MS)

    /**
     * Selective purge used by Clear Browsing Data, the Burn button, and burn-on-exit. Clears GeckoView's own store
     * and any left-over data from the old WebView engine. [done] receives the error tags, once every clear has
     * finished (an empty list means all succeeded). It is called on the main thread.
     */
    fun clearSelected(
        context: Context,
        cookies: Boolean,
        cache: Boolean,
        siteData: Boolean,
        done: (List<String>) -> Unit,
    ) {
        val report = withTimeout(done)
        val collector = WipeCollector(report)
        collector.add { found ->
            // Legacy deletion is asynchronous (cookie removal); report only from its completion.
            clearLegacyWebData(context, cookies, cache, siteData, found)
        }
        collector.add { found -> GeckoEngine.clearData(context, cookies, cache, siteData, found) }
        collector.start()
    }

    /**
     * Left-over data from the old WebView engine (framework stores only; the WebView engine itself is removed, plan
     * 12.25). Used by burn and by the one-time engine migration (EngineMigration), so an upgrade does not keep old
     * sign-ins on the device. Does not start GeckoView. Asynchronous: see [done] below.
     *
     * [done] runs exactly once, only after cookie removal has completed (its callback, not the
     * removeAllCookies call itself) and the cache deletion result is known. The Boolean in the cookie
     * callback only says whether any cookie existed to remove, so its arrival — not its value — is the
     * completion signal; flush() then persists the removal. Errors are reported, never swallowed.
     * Framework stores run on the main thread, cache files on [legacyWorker]; a callback that never
     * arrives reports "legacy_timeout" after [LEGACY_TIMEOUT_MS] instead of holding the caller.
     * [done] runs exactly once, on whichever of those threads reports last (or the main thread on timeout).
     */
    fun clearLegacyWebData(
        context: Context,
        cookies: Boolean,
        cache: Boolean,
        siteData: Boolean,
        done: (List<String>) -> Unit,
    ) {
        // Exactly once, whichever path reports first: both halves done, or
        // the legacy timeout. A late callback after a timeout is dropped.
        val once = AtomicBoolean(false)
        val timer = Runnable {
            if (once.compareAndSet(false, true)) done(listOf("legacy_timeout"))
        }
        main.postDelayed(timer, LEGACY_TIMEOUT_MS)
        val collector = WipeCollector { errors ->
            main.removeCallbacks(timer)
            if (once.compareAndSet(false, true)) done(errors)
        }
        // Framework stores on the main thread (see legacyWorker): WebStorage
        // is synchronous there, and removeAllCookies delivers its callback
        // on the thread that called it, which must have a Looper.
        collector.add { report ->
            if (!cookies && !siteData) {
                report(emptyList())
                return@add
            }
            if (!main.post {
                    val errors = mutableListOf<String>()
                    if (siteData) {
                        runCatching { WebStorage.getInstance().deleteAllData() }
                            .onFailure { errors += "site_data:${it.javaClass.simpleName}" }
                    }
                    if (!cookies) {
                        report(errors)
                        return@post
                    }
                    runCatching {
                        val cm = CookieManager.getInstance()
                        cm.removeAllCookies {
                            runCatching { cm.flush() }
                                .onFailure { errors += "cookies_flush:${it.javaClass.simpleName}" }
                            report(errors)
                        }
                    }.onFailure {
                        errors += "cookies:${it.javaClass.simpleName}"
                        report(errors)
                    }
                }
            ) {
                report(listOf("legacy:main_unavailable"))
            }
        }
        // Cache files on the worker: plain file IO, no framework store.
        collector.add { report ->
            if (!cache) {
                report(emptyList())
                return@add
            }
            try {
                legacyWorker.execute {
                    val errors = mutableListOf<String>()
                    runCatching {
                        val dir = File(context.cacheDir, "WebView")
                        if (dir.exists() && !dir.deleteRecursively()) {
                            // deleteRecursively() is also false when only
                            // empty directories survive (no data left);
                            // only a surviving file is a failure.
                            val fileLeft = runCatching {
                                dir.walkTopDown().any { it.isFile }
                            }.getOrDefault(true)
                            if (fileLeft) errors += "cache:delete_failed"
                        }
                    }.onFailure { errors += "cache:${it.javaClass.simpleName}" }
                    report(errors)
                }
            } catch (t: Throwable) {
                report(listOf("cache:${t.javaClass.simpleName}"))
            }
        }
        collector.start()
    }

    /** Full web-data wipe on exit. Closes private/Tor contexts, clears default web data, stops Tor, and cleans temp files. */
    fun wipeWebData(context: Context, done: (List<String>) -> Unit = {}) = wipeAllOnExit(context, done)

    private fun wipeAllOnExit(context: Context, done: (List<String>) -> Unit) {
        // Diagnostic logs are a browsing trace; Burn clears them.
        runCatching { DebugLog.clear() }
        val errors = ArrayList<String>()
        TabManager.closeTabs({ it.kind != TabManager.Kind.NORMAL }, listOf(TabManager.PRIVATE_CONTEXT_ID)) { closeErrors ->
            errors.addAll(closeErrors)
            clearSelected(context, cookies = true, cache = true, siteData = true) { clearErrors ->
                errors.addAll(clearErrors)
                main.post {
                    TorProxyManager.live?.stop()
                    BurnForegroundService.stop(context)
                    // Burn must never take a standard tab's background video
                    // with it: if one is playing, its media foreground
                    // service stays (re-asserted) after the burn notice goes.
                    if (MediaPlayback.canBackgroundPlay()) PlaybackService.start(context)
                    runCatching { DownloadEngine.sweepStaging(context) }
                    runCatching { GeckoPrint.cleanStale(context) }
                    done(errors)
                }
            }
        }
    }

    /**
     * Burn in Standard mode. Clears GeckoView cookies, cache and site storage (the default storage only as far as the
     * GeckoView call reaches). It does not read or change TabManager: PRIVATE and TOR tabs are closed separately, and
     * their contexts are wiped on close. [done] receives the result map once every clear has finished.
     */
    fun burnStandard(context: Context, done: (Map<String, Any?>) -> Unit) {
        clearSelected(context, cookies = true, cache = true, siteData = true) { errors ->
            done(mapOf("ok" to errors.isEmpty(), "errors" to errors))
        }
    }

    /**
     * Burn Session. Closes every PRIVATE and TOR tab and wipes their contexts, clears the web data, and only then stops
     * Tor and the persistent notice. [done] receives the result once all of that has finished. Its
     * [GeckoResult]-style callbacks are all completed, including on error.
     */
    /** Set by MainActivity; tells Dart a burn finished, so the app can refresh its state. Main thread. */
    @Volatile
    var onFinished: ((Map<String, Any?>) -> Unit)? = null

    fun burnAll(context: Context, tor: TorProxyManager?, done: (Map<String, Any?>) -> Unit) {
        runCatching { DebugLog.clear() }
        val errors = ArrayList<String>()
        // The shared PRIVATE context is always cleared, even if the tab list was lost (for example after a restart).
        TabManager.closeTabs({ it.kind != TabManager.Kind.NORMAL }, listOf(TabManager.PRIVATE_CONTEXT_ID)) { closeErrors ->
            errors.addAll(closeErrors)
            clearSelected(context, cookies = true, cache = true, siteData = true) { clearErrors ->
                errors.addAll(clearErrors)
                // Stop Tor only after every clear has finished. The real manager is used when it is known.
                main.post {
                    (tor ?: TorProxyManager.live)?.stop()
                    BurnForegroundService.stop(context)
                    // Burn must never take a standard tab's background video
                    // with it: if one is playing, its media foreground
                    // service stays (re-asserted) after the burn notice goes.
                    if (MediaPlayback.canBackgroundPlay()) PlaybackService.start(context)
                    val result = mapOf("ok" to errors.isEmpty(), "errors" to errors)
                    done(result)
                    onFinished?.invoke(result)
                }
            }
        }
    }

    /**
     * Notification Burn (session only, decided). Closes every PRIVATE and TOR tab, wipes their contexts, and then
     * stops the real Tor manager. The standard web data is NOT cleared; that is Burn Now. [done] receives the result once
     * the close has finished, and Dart is told through [onFinished].
     */
    fun burnSession(context: Context, tor: TorProxyManager?, done: (Map<String, Any?>) -> Unit) {
        // Burn Now -> stuck splash: this path had no timeout, unlike
        // burnAll's clearSelected. If a context wipe never reported (for
        // example Gecko runtime creation stalling on the main thread in a
        // process where the runtime was not up yet), the foreground service
        // never stopped, Dart was never told, and opening the app sat on
        // the splash behind the stalled main thread. Report exactly once,
        // at most WIPE_TIMEOUT_MS after the start; the tabs themselves are
        // already closed synchronously inside closeTabs, and a late wipe
        // completion after a timeout is ignored here (the wipe still ran).
        runCatching { DebugLog.clear() }
        val generation = burnGeneration.incrementAndGet()
        val report = withTimeout { closeErrors ->
            main.post {
                // A newer burn, or private/Tor tabs opened after this burn
                // started, own Tor and the notice now: do not stop either.
                if (generation == burnGeneration.get() && !TabManager.hasPrivateOrTorTabs()) {
                    (tor ?: TorProxyManager.live)?.stop()
                    BurnForegroundService.stop(context)
                }
                val result = mapOf("ok" to closeErrors.isEmpty(), "errors" to closeErrors)
                done(result)
                onFinished?.invoke(result)
            }
        }
        TabManager.closeTabs({ it.kind != TabManager.Kind.NORMAL }, listOf(TabManager.PRIVATE_CONTEXT_ID), report)
    }

    /**
     * Wraps [done] so it is called once, and at most [WIPE_TIMEOUT_MS] after the start. A clear that never reports
     * is therefore a failure, not a success.
     */
    private fun withTimeout(done: (List<String>) -> Unit): (List<String>) -> Unit {
        val once = AtomicBoolean(false)
        val timer = Runnable {
            if (once.compareAndSet(false, true)) done(listOf("timeout"))
        }
        main.postDelayed(timer, WIPE_TIMEOUT_MS)
        return { errors ->
            main.removeCallbacks(timer)
            if (once.compareAndSet(false, true)) done(errors)
        }
    }
}
