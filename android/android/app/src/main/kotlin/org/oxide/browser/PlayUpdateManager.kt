// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.google.android.play.core.appupdate.AppUpdateInfo
import com.google.android.play.core.appupdate.AppUpdateManager
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Automatic Google Play update checks (Play In-App Updates API).
 *
 * How it works:
 * - A daily WorkManager job (network required) plus a throttled check on
 *   app launch ask Google Play — through the Play Store app on the
 *   phone, for package com.oxide.orin — whether a newer Oxide version
 *   has been rolled out to this user.
 * - Only when Play actually reports an update does Oxide post a
 *   notification. Tapping it opens Oxide and starts Play's flexible
 *   in-app update flow (consent dialog, background download); when the
 *   download finishes, a second notification/dialog offers restart to
 *   install. Nothing is downloaded or installed without the user's tap.
 * - The check itself is between the phone and Google Play; Oxide has no
 *   server and sends no telemetry. It only works for installs that came
 *   from Google Play — sideloaded builds get an "unavailable" result and
 *   Dart falls back to the monthly calendar reminder.
 *
 * State (enabled, language, last check, last notified version, snooze)
 * lives in its own prefs file so the background worker can run in a
 * process Dart has not started in. Dart mirrors the toggle + app
 * language through setNativeConfig on every settings push.
 */
object PlayUpdateManager {
    private const val PREFS = "oxide_play_updates"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_LANGUAGE = "language"
    private const val KEY_LAST_CHECK_MS = "last_check_ms"
    private const val KEY_LAST_STATE = "last_state"
    private const val KEY_LAST_VERSION = "last_version_code"
    private const val KEY_NOTIFIED_VERSION = "notified_version_code"
    private const val KEY_NOTIFIED_AT_MS = "notified_at_ms"
    private const val KEY_SNOOZED_UNTIL_MS = "snoozed_until_ms"

    /** Launch checks are throttled; the daily worker and manual checks are not. */
    private const val CHECK_THROTTLE_MS = 6L * 60 * 60 * 1000

    /** Re-notify about the same version at most weekly (snooze length). */
    private const val RENOTIFY_MS = 7L * 24 * 60 * 60 * 1000

    /** Notification tap action waiting for Dart ("start" / "complete"). */
    @Volatile
    var pendingAction: String? = null

    /** Install-state pushes to Dart, wired by MainActivity. */
    @Volatile
    var onInstallState: ((Map<String, Any?>) -> Unit)? = null

    private var manager: AppUpdateManager? = null
    private var listenerRegistered = false

    private fun prefs(ctx: Context) =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun enabled(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_ENABLED, true)

    /**
     * Mirrors the Dart toggle + app language and (re)schedules the daily
     * background check. Called from setNativeConfig, so it must stay
     * cheap and idempotent: WorkManager KEEP policy, prefs writes only.
     */
    fun configure(ctx: Context, enabled: Boolean?, language: String?) {
        val p = prefs(ctx)
        val editor = p.edit()
        if (enabled != null) editor.putBoolean(KEY_ENABLED, enabled)
        if (!language.isNullOrBlank()) editor.putString(KEY_LANGUAGE, language)
        editor.apply()
        val on = enabled(ctx)
        PlayUpdateWorker.schedule(ctx, on)
        if (!on) UpdateReminderNotifier.cancel(ctx)
    }

    /** Context localized to the in-app language, for notification text. */
    fun localized(ctx: Context): Context {
        val code = prefs(ctx).getString(KEY_LANGUAGE, null) ?: return ctx
        if (code == "en") return ctx
        return try {
            val config = Configuration(ctx.resources.configuration)
            config.setLocale(Locale.forLanguageTag(code))
            ctx.createConfigurationContext(config)
        } catch (_: Throwable) {
            ctx
        }
    }

    private fun appUpdateManager(ctx: Context): AppUpdateManager {
        val existing = manager
        if (existing != null) return existing
        val created = AppUpdateManagerFactory.create(ctx.applicationContext)
        manager = created
        if (!listenerRegistered) {
            listenerRegistered = true
            created.registerListener(installListener(ctx.applicationContext))
        }
        return created
    }

    private fun installListener(appCtx: Context) = InstallStateUpdatedListener { state ->
        val status = state.installStatus()
        DebugLog.add("updates", "play install status=$status", persist = false)
        when (status) {
            InstallStatus.DOWNLOADED -> {
                // Ready to install: notification (works from background)
                // plus a Dart event so a foreground user gets the dialog.
                val version = prefs(appCtx).getInt(KEY_LAST_VERSION, 0)
                notifyIfDue(appCtx, "downloaded", version, force = true)
                onInstallState?.invoke(mapOf("state" to "downloaded"))
            }
            InstallStatus.INSTALLED -> {
                UpdateReminderNotifier.cancel(appCtx)
                onInstallState?.invoke(mapOf("state" to "installed"))
            }
            InstallStatus.FAILED, InstallStatus.CANCELED -> {
                onInstallState?.invoke(mapOf("state" to "failed"))
            }
            InstallStatus.DOWNLOADING -> {
                onInstallState?.invoke(
                    mapOf(
                        "state" to "downloading",
                        "bytesDownloaded" to state.bytesDownloaded(),
                        "totalBytes" to state.totalBytesToDownload(),
                    )
                )
            }
            else -> Unit
        }
    }

    /**
     * Asks Play whether an update is available. [force] bypasses the
     * launch throttle (manual check, notification tap, daily worker).
     * When [notify] is true and Play reports an available/downloaded
     * update, the system notification is posted (once per version per
     * week, never while snoozed or turned off).
     *
     * Result map: {ok, state, availableVersionCode, flexibleAllowed,
     * priority, stalenessDays, suppressed, pendingAction}. States:
     * available / downloaded / in_progress / not_available / unavailable
     * (not a Play install, no Play Store, or the check failed).
     */
    fun check(
        ctx: Context,
        force: Boolean,
        notify: Boolean,
        consumePending: Boolean = true,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        val appCtx = ctx.applicationContext
        // The notification-tap action is consumed by the first foreground
        // check that reports it, so it can never auto-start a flow later.
        val pending = if (consumePending) pendingAction.also { pendingAction = null }
        else pendingAction
        val now = System.currentTimeMillis()
        if (!force) {
            val p = prefs(appCtx)
            val lastCheck = p.getLong(KEY_LAST_CHECK_MS, 0L)
            val lastState = p.getString(KEY_LAST_STATE, null)
            if (lastState != null && now - lastCheck in 0 until CHECK_THROTTLE_MS) {
                callback(resultMap(appCtx, lastState, p.getInt(KEY_LAST_VERSION, 0), pending))
                return
            }
        }
        val mgr = try {
            appUpdateManager(appCtx)
        } catch (_: Throwable) {
            callback(resultMap(appCtx, "unavailable", 0, pending))
            return
        }
        try {
            mgr.appUpdateInfo
                .addOnSuccessListener { info ->
                    val state = stateOf(info)
                    val version = info.availableVersionCode()
                    prefs(appCtx).edit()
                        .putLong(KEY_LAST_CHECK_MS, System.currentTimeMillis())
                        .putString(KEY_LAST_STATE, state)
                        .putInt(KEY_LAST_VERSION, version)
                        .apply()
                    if (notify && (state == "available" || state == "downloaded")) {
                        notifyIfDue(appCtx, state, version, force = false)
                    }
                    if (state == "not_available") {
                        // Play says we are current: any stale notice goes.
                        UpdateReminderNotifier.cancel(appCtx)
                    }
                    callback(
                        resultMap(appCtx, state, version, pending) + mapOf(
                            "flexibleAllowed" to info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE),
                            "priority" to info.updatePriority(),
                            "stalenessDays" to (info.clientVersionStalenessDays() ?: -1),
                        )
                    )
                }
                .addOnFailureListener { e ->
                    // Sideloaded build, no Play Store, offline, ... The
                    // monthly calendar reminder is Dart's fallback.
                    DebugLog.add(
                        "updates",
                        "play check unavailable: ${e.javaClass.simpleName}",
                        persist = false,
                    )
                    prefs(appCtx).edit()
                        .putLong(KEY_LAST_CHECK_MS, System.currentTimeMillis())
                        .putString(KEY_LAST_STATE, "unavailable")
                        .apply()
                    callback(resultMap(appCtx, "unavailable", 0, pending))
                }
        } catch (_: Throwable) {
            callback(resultMap(appCtx, "unavailable", 0, pending))
        }
    }

    private fun stateOf(info: AppUpdateInfo): String = when {
        info.installStatus() == InstallStatus.DOWNLOADED -> "downloaded"
        info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE -> "available"
        info.updateAvailability() == UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS ||
            info.installStatus() == InstallStatus.DOWNLOADING ||
            info.installStatus() == InstallStatus.PENDING -> "in_progress"
        info.updateAvailability() == UpdateAvailability.UPDATE_NOT_AVAILABLE -> "not_available"
        else -> "unavailable"
    }

    private fun resultMap(
        ctx: Context,
        state: String,
        version: Int,
        pending: String?,
    ): Map<String, Any?> {
        val p = prefs(ctx)
        val snoozedUntil = p.getLong(KEY_SNOOZED_UNTIL_MS, 0L)
        return mapOf(
            "ok" to true,
            "state" to state,
            "availableVersionCode" to version,
            "flexibleAllowed" to (state == "available"),
            "suppressed" to (System.currentTimeMillis() < snoozedUntil),
            "pendingAction" to pending,
        )
    }

    /** Posts the update notification if due. True when posted. */
    fun notifyIfDue(ctx: Context, state: String, version: Int, force: Boolean): Boolean {
        if (!enabled(ctx)) return false
        val p = prefs(ctx)
        val now = System.currentTimeMillis()
        if (!force && now < p.getLong(KEY_SNOOZED_UNTIL_MS, 0L)) return false
        val notifiedVersion = p.getInt(KEY_NOTIFIED_VERSION, 0)
        val notifiedAt = p.getLong(KEY_NOTIFIED_AT_MS, 0L)
        if (!force && version != 0 && version == notifiedVersion &&
            now - notifiedAt in 0 until RENOTIFY_MS
        ) {
            return false
        }
        val shown = UpdateReminderNotifier.showPlayUpdate(ctx, downloaded = state == "downloaded")
        if (shown) {
            p.edit()
                .putInt(KEY_NOTIFIED_VERSION, version)
                .putLong(KEY_NOTIFIED_AT_MS, now)
                .apply()
        }
        return shown
    }

    /** "Remind me later": no dialog/notification for a week. */
    fun snooze(ctx: Context) {
        prefs(ctx).edit()
            .putLong(KEY_SNOOZED_UNTIL_MS, System.currentTimeMillis() + RENOTIFY_MS)
            .apply()
        UpdateReminderNotifier.cancel(ctx)
    }

    /**
     * Starts Play's flexible update flow (consent dialog, then background
     * download). Fetches a fresh AppUpdateInfo first — each info object
     * can start a flow only once. Result: {ok, state} where state is
     * started / downloaded / not_available / unavailable.
     */
    fun startFlexible(
        activity: Activity,
        launcher: ActivityResultLauncher<IntentSenderRequest>,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        val appCtx = activity.applicationContext
        val mgr = try {
            appUpdateManager(appCtx)
        } catch (_: Throwable) {
            callback(mapOf("ok" to false, "state" to "unavailable"))
            return
        }
        try {
            mgr.appUpdateInfo
                .addOnSuccessListener { info ->
                    when {
                        info.installStatus() == InstallStatus.DOWNLOADED ->
                            callback(mapOf("ok" to true, "state" to "downloaded"))
                        info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE &&
                            info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE) -> {
                            val started = try {
                                mgr.startUpdateFlowForResult(
                                    info,
                                    launcher,
                                    AppUpdateOptions.newBuilder(AppUpdateType.FLEXIBLE).build(),
                                )
                                true
                            } catch (_: Throwable) {
                                false
                            }
                            if (started) {
                                UpdateReminderNotifier.cancel(appCtx)
                                // A fresh consent supersedes an old snooze.
                                prefs(appCtx).edit().remove(KEY_SNOOZED_UNTIL_MS).apply()
                            }
                            callback(
                                mapOf(
                                    "ok" to started,
                                    "state" to if (started) "started" else "unavailable",
                                )
                            )
                        }
                        info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE ->
                            // Flexible not allowed for this release: the
                            // Play listing is the way through.
                            callback(mapOf("ok" to false, "state" to "available"))
                        else -> callback(mapOf("ok" to true, "state" to "not_available"))
                    }
                }
                .addOnFailureListener {
                    callback(mapOf("ok" to false, "state" to "unavailable"))
                }
        } catch (_: Throwable) {
            callback(mapOf("ok" to false, "state" to "unavailable"))
        }
    }

    /** Installs a downloaded flexible update and restarts Oxide. */
    fun complete(ctx: Context): Boolean = try {
        appUpdateManager(ctx.applicationContext).completeUpdate()
        UpdateReminderNotifier.cancel(ctx)
        true
    } catch (_: Throwable) {
        false
    }

    /** Play consent dialog result, from MainActivity's launcher. */
    fun onFlowResult(resultCode: Int) {
        DebugLog.add("updates", "play flow result=$resultCode", persist = false)
        if (resultCode != Activity.RESULT_OK) {
            // Canceled or failed: let the user continue; the daily check
            // will notify again after the snooze/renotify window.
            onInstallState?.invoke(mapOf("state" to "canceled"))
        }
    }
}

/**
 * Daily background Play update check. This is what makes the
 * notification arrive even when Oxide has not been opened since the
 * update was released: WorkManager wakes the app about once a day
 * (network required), asks Play, and posts the notification only when
 * Play reports a newer version for this user.
 */
class PlayUpdateWorker(
    appContext: Context,
    params: WorkerParameters,
) : Worker(appContext, params) {

    override fun doWork(): Result {
        val context = applicationContext
        if (!PlayUpdateManager.enabled(context)) return Result.success()
        val latch = CountDownLatch(1)
        var state = "unavailable"
        PlayUpdateManager.check(context, force = true, notify = true, consumePending = false) { result ->
            state = result["state"] as? String ?: "unavailable"
            latch.countDown()
        }
        // Play answers through the Play Store service; give it time, but
        // never hold the worker hostage.
        latch.await(30, TimeUnit.SECONDS)
        DebugLog.add("updates", "daily play check: $state", persist = false)
        return if (state == "unavailable" && runAttemptCount < MAX_RETRIES) {
            Result.retry()
        } else {
            Result.success()
        }
    }

    companion object {
        private const val WORK_NAME = "oxide_play_update_daily_check"
        private const val MAX_RETRIES = 2

        fun schedule(context: Context, enabled: Boolean) {
            val workManager = try {
                WorkManager.getInstance(context.applicationContext)
            } catch (_: Throwable) {
                return
            }
            if (!enabled) {
                workManager.cancelUniqueWork(WORK_NAME)
                return
            }
            val request = PeriodicWorkRequestBuilder<PlayUpdateWorker>(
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
    }
}
