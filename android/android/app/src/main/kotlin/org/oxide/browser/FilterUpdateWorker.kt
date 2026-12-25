package org.oxide.browser

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

/**
 * Daily filter-list auto-update (opt-out: Settings > Oxide Shields >
 * "Update filter lists daily", default on).
 *
 * One periodic WorkManager job, 24 h period with a 6 h flex window, network
 * required. Each run downloads the same set Force Update would
 * ([FilterDownloader.downloadItems]: the Dart-pushed set, or the native
 * default catalog) with conditional requests, then rebuilds and swaps the
 * shield engine — legacy snapshot and adblock-rust (serialized cache
 * included) — off the main thread.
 *
 * Privacy rules, same as every other Oxide fetcher:
 * - While Tor is active the run defers (retry with backoff, bounded) rather
 * than fetching list hosts over clearnet or linking the fetch to Tor use.
 * The lists simply update on a later run when Tor is off.
 * - No account, no telemetry: the only network traffic is HTTPS GETs to the
 * list hosts the user already enabled, with ETag/If-Modified-Since.
 * - A manual Force Update in flight is never disturbed: downloads serialize
 * on FilterDownloader's lock and this worker reports no UI progress.
 */
class FilterUpdateWorker(
    appContext: Context,
    params: WorkerParameters,
) : Worker(appContext, params) {

    override fun doWork(): Result {
        val context = applicationContext
        if (!FilterDownloader.autoUpdateEnabled(context)) {
            // Opted out after scheduling; the toggle also cancels the job,
            // this is the belt-and-braces check for a run already queued.
            return Result.success()
        }
        if (TorRouteExtension.isTorActive()) {
            // Defer, bounded: after a few retries give up until the next
            // daily period instead of waking up forever behind Tor.
            return if (runAttemptCount < MAX_TOR_DEFERRALS) Result.retry() else Result.success()
        }
        val items = FilterDownloader.downloadItems(context)
        if (items.isEmpty()) return Result.success()

        val results = FilterDownloader.download(context, items, proxy = null, reportProgress = false)
        if (results.any { it["deferredTor"] == true }) {
            // Tor started mid-run: remaining lists were not fetched
            // clearnet. Retry later (bounded), like Tor at entry.
            return if (runAttemptCount < MAX_TOR_DEFERRALS) Result.retry() else Result.success()
        }
        val anyOk = results.any { it["ok"] == true }
        val anyFailed = results.any { it["ok"] != true && it["cancelled"] != true }
        if (!anyOk) {
            // Nothing fetched (offline mid-run, hosts down): retry with
            // backoff, bounded, then wait for tomorrow.
            return if (runAttemptCount < MAX_FAILURE_RETRIES) Result.retry() else Result.failure()
        }

        // Rebuild + swap. The process may have been started by WorkManager
        // with no UI and no engine yet; create and publish one so the fresh
        // lists (and the serialized Rust cache) are ready for the next launch.
        val engine = ShieldExtension.engine ?: ShieldFilterEngine().also { created ->
            created.attach(context)
            if (ShieldExtension.engine == null) ShieldExtension.engine = created
        }
        val rules = engine.reload(context)
        if (rules >= 0) {
            FilterDownloader.recordUpdate(context, engine.rulesLoaded)
            DebugLog.add(
                "shield",
                "daily filter update: ${results.count { it["ok"] == true }}/${results.size} lists, " +
                    "${results.count { it["notModified"] == true }} unchanged, ${engine.rulesLoaded} rules",
            )
        } else {
            DebugLog.add("shield", "daily filter update: reload failed, previous lists kept")
        }
        // Partial failure still updated what it could; the failed lists keep
        // their previous copies and are retried tomorrow. Only a total
        // failure (handled above) earns a backoff retry.
        if (anyFailed) {
            DebugLog.add("shield", "daily filter update: some lists failed; previous copies kept")
        }
        return Result.success()
    }

    companion object {
        private const val WORK_NAME = "oxide_filter_list_daily_update"
        private const val MAX_TOR_DEFERRALS = 4
        private const val MAX_FAILURE_RETRIES = 3

        /**
         * Enqueues (or cancels) the daily job to match [enabled]. KEEP policy:
         * calling this on every launch/config push never resets the 24 h
         * clock. Turning the setting off cancels; turning it back on starts
         * a fresh period.
         */
        fun schedule(context: Context, enabled: Boolean) {
            val workManager = try {
                WorkManager.getInstance(context.applicationContext)
            } catch (_: Throwable) {
                // WorkManager unavailable (should not happen with the default
                // initializer): manual Force Update still works.
                return
            }
            if (!enabled) {
                workManager.cancelUniqueWork(WORK_NAME)
                return
            }
            val request = PeriodicWorkRequestBuilder<FilterUpdateWorker>(
                24, TimeUnit.HOURS,
                6, TimeUnit.HOURS,
            )
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.MINUTES)
                .build()
            workManager.enqueueUniquePeriodicWork(
                WORK_NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request,
            )
        }

        /** Schedules from the persisted opt-out pref (default on). */
        fun scheduleFromPrefs(context: Context) {
            schedule(context, FilterDownloader.autoUpdateEnabled(context))
        }
    }
}
