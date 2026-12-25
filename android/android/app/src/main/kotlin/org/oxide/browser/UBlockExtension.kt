package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.util.Log
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import org.mozilla.geckoview.WebExtensionController
import java.util.concurrent.atomic.AtomicBoolean

/**
 * uBlock Origin (GPL-, Raymond Hill), the full ad and tracker blocker.
 *
 * - Default ON (owner choice, superseding the earlier suggestion-only rule): a fresh install and
 * an existing user who never chose get uBlock installed+enabled in the background. The ensure
 * runs after the first page stops ([installAfterFirstPage]), or after [IDLE_ENSURE_DELAY_MS] on
 * Home if no page is opened, so onboarding/Home never wait for it. Offline, Tor-on, or any other
 * install failure leaves Oxide Shield blocking and retries later (backoff in-process, again at
 * next launch, and at once when Tor turns off).
 * - An explicit user OFF always wins. It is persisted by AddonManager (ublockChoice) the moment
 * the user toggles uBlock off — including while the default install is still pending — and the
 * ensure then never installs, enables, or retries. A copy found installed-but-disabled from
 * before the default-on regime (never chosen, never seen under it) is read as that old opt-out
 * and recorded as OFF; a default install that landed disabled is re-enabled instead.
 * - Installed from its AMO file (https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi)
 * with INSTALLATION_METHOD_ONBOARDING for the default/onboarding/retry paths, or
 * INSTALLATION_METHOD_MANAGER from the Extensions toggle. The bundled assets/ublock.xpi is not
 * installed or registered. Both paths use list() first and never ensureBuiltIn.
 * - Memory: Shield stands down (freeing the Rust engine+snapshot) BEFORE uBlock is installed or
 * enabled, because Gecko starts uBlock's list compile immediately; the two engines are never
 * resident together (OOM). A failed install/enable restores Shield.
 * - Private access for uBlock: setAllowedInPrivateBrowsing(uBlock, true) after install and on startup, combined with
 * the "Extensions in private tabs" master switch (AddonManager.effectivePrivate).
 * - Tor: uBlock stays enabled in Standard, Private and Tor tabs. Installing it while Tor is on is
 * refused (the AMO fetch has no Tor route) and retried after Tor turns off.
 * - Cold start: page loads do not wait for uBlock (PageScripts.gate). [whenReady] is kept.
 * - The default/onboarding install prompt is auto-approved only through a single-use token bound
 * to this ID (AddonManager.beginAutoApprove). The Extensions toggle install shows the prompt sheet.
 */
object UBlockExtension {
    /** uBlock's AMO file. Installed through install(uri, method); the bundled XPI is not used any more. */
    const val STORE_URL = "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"
    const val ID = "uBlock0@raymondhill.net"
    private const val TAG = "OxideUBlock"
    /** WebExtensionController.EnableSource.APP (GeckoView 162). */
    private const val SOURCE_APP = 2
    /** Longest a page load waits for uBlock on a cold start. */
    const val READY_TIMEOUT_MS = 2000L
    /** Home-idle fallback: ensure uBlock even if the user never opens a page. */
    const val IDLE_ENSURE_DELAY_MS = 30_000L
    /** Default-install retry backoff; the last delay repeats while the process lives. */
    private val RETRY_DELAYS_MS = longArrayOf(60_000L, 300_000L, 900_000L, 1_800_000L)

    @Volatile
    private var extension: WebExtension? = null

    /**
     * Cached "uBlock Origin is installed and enabled" for the Shield
     * stand-down (ShieldFilterEngine.standDownActive). Updated on every path
     * that learns the state: startup list(), install, enable/disable and
     * uninstall (AddonManager reports those through [noteEnabledState]), and
     * the add-on list rows. Starts false: until uBlock is known to be
     * blocking, Oxide Shield blocks — never the other way round. It is also
     * set true just BEFORE an install/enable starts, so Shield frees its
     * engine before uBlock compiles its lists; a failure restores it.
     */
    @Volatile
    var installedAndEnabled: Boolean = false
        private set

    /** Records an enable/disable/uninstall outcome reported by AddonManager. */
    fun noteEnabledState(enabled: Boolean) {
        if (installedAndEnabled != enabled) {
            installedAndEnabled = enabled
            DebugLog.add("shield", "uBlock installed+enabled=$enabled; shield stand-down ${shieldShouldStandDown()}")
        }
        // Always reconcile (idempotent): a persisted stand-down from last
        // run must be undone even when this process never saw uBlock on,
        // and standing down must free the Shield engine before uBlock's
        // list compile peaks on top of it (OOM/LMK crash on enable).
        runCatching { ShieldExtension.engine?.onStandDownChanged() }
    }

    /** True while Shield should stand down for uBlock (setting override included). */
    fun shieldShouldStandDown(): Boolean =
        installedAndEnabled && OxideNativeFlags.shieldStandDownWithUblock

    /** Tor state requested by the app. Recorded only: uBlock stays enabled during Tor. */
    @Volatile
    private var torActive: Boolean = false

    /** The runtime uBlock was installed into, used to apply changes later. */
    @Volatile
    private var runtimeRef: GeckoRuntime? = null

    // Cold-start gate. Guarded by [this]; only touched on the main thread except [whenReady]'s callers.
    private val waiting = ArrayList<() -> Unit>()
    private var settled = false
    private var timerSet = false
    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }

    // Default-install retry state. Main thread only.
    private var retryAttempt = 0
    private var retryRunnable: Runnable? = null

    /**
     * Startup ensure (default-on): list() first, then reconcile with the
     * user's explicit choice (AddonManager.ublockChoice):
     * - present + enabled: leave on (unless the choice is OFF, then disable);
     * - present + disabled: enable, unless OFF — or never-chosen and never
     * seen under the default-on regime, which is a pre-default opt-out and
     * is recorded as OFF and left off;
     * - missing: install in the background, unless OFF.
     * Never blocks the caller; failures retry later with Shield blocking.
     */
    fun install(runtime: GeckoRuntime) {
        runtimeRef = runtime
        BootLogger.log("ext", "uBlock install() list start") // BOOT_DEBUG (temporary)
        try {
            runtime.webExtensionController.list().accept(
                { extensions ->
                    val ext = extensions?.firstOrNull { it.id == ID }
                    BootLogger.log("ext", "uBlock install() list end: count=${extensions?.size ?: 0} found=${ext != null}") // BOOT_DEBUG
                    reconcileDefault(runtime, ext)
                },
                { error ->
                    // Unknown state: keep the previous stand-down state (the
                    // persisted flag covers a relaunch) rather than standing
                    // Shield back up on top of a possibly-running uBlock.
                    Log.w(TAG, "uBlock list failed: ${error?.message}")
                    BootLogger.log("ext", "uBlock install() list failed: ${error?.javaClass?.simpleName}") // BOOT_DEBUG
                    DebugLog.add("ext", "uBlock list failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                    scheduleDefaultRetry(runtime)
                    settle("list failed")
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "uBlock list threw: ${t.javaClass.simpleName}")
            scheduleDefaultRetry(runtime)
            settle("list failed")
        }
    }

    /** The default-on decision table, applied to one list() result. */
    private fun reconcileDefault(runtime: GeckoRuntime, ext: WebExtension?) {
        val choice = AddonManager.ublockChoice()
        if (ext == null) {
            if (choice == AddonManager.UBlockChoice.OFF) {
                noteEnabledState(false)
                DebugLog.add("ext", "uBlock not installed; user opted out, leaving it out")
                settle("not installed")
                return
            }
            if (TorRouteExtension.isTorActive()) {
                // The AMO fetch cannot go through Tor; retry when Tor is off.
                DebugLog.add("ext", "uBlock default install deferred: Tor is on")
                scheduleDefaultRetry(runtime)
                settle("default install deferred")
                return
            }
            DebugLog.add("ext", "uBlock missing; installing by default in the background")
            installFromStore(runtime, WebExtensionController.INSTALLATION_METHOD_ONBOARDING, autoApprove = true) { ok, error ->
                if (ok) {
                    retryAttempt = 0
                    settle("installed by default")
                } else {
                    DebugLog.add("ext", "uBlock default install failed ($error); Shield keeps blocking, will retry")
                    scheduleDefaultRetry(runtime)
                    settle("default install pending")
                }
            }
            return
        }
        val wasSeen = AddonManager.ublockSeenInstalled()
        AddonManager.markUblockSeenInstalled()
        val enabled = ext.metaData?.enabled == true
        when {
            enabled && choice == AddonManager.UBlockChoice.OFF -> {
                // The recorded OFF wins over a copy that is somehow still on
                // (e.g. an earlier disable failed). Shield stays up.
                extension = ext
                disableForOptOut(runtime, ext)
            }
            enabled -> useExtension(runtime, ext, "found", enableIfDisabled = false)
            choice == AddonManager.UBlockChoice.OFF ->
                useExtension(runtime, ext, "found", enableIfDisabled = false)
            choice == AddonManager.UBlockChoice.ON ->
                useExtension(runtime, ext, "found", enableIfDisabled = true)
            !wasSeen -> {
                // Installed but disabled from before default-on, with no
                // recorded choice: that disabled state is the old opt-out.
                // Record it so the distinction survives, and leave it off.
                AddonManager.recordUblockChoice(false)
                DebugLog.add("ext", "uBlock was turned off before default-on; respecting that choice")
                useExtension(runtime, ext, "found", enableIfDisabled = false)
            }
            else -> {
                // Our own default install landed disabled (never chosen):
                // turn it on, as the default promises.
                DebugLog.add("ext", "uBlock default install is disabled; enabling it")
                useExtension(runtime, ext, "found", enableIfDisabled = true)
            }
        }
    }

    /** Disables a still-enabled uBlock after an explicit OFF; failure keeps Shield stood down. */
    private fun disableForOptOut(runtime: GeckoRuntime, ext: WebExtension) {
        try {
            runtime.webExtensionController.disable(ext, SOURCE_APP).accept(
                { _ ->
                    noteEnabledState(false)
                    DebugLog.add("ext", "uBlock disabled to match the user's off choice")
                    settle("disabled by user")
                },
                { error ->
                    // Still on: say so, so Shield stays stood down; the OFF
                    // choice is retried at next launch.
                    noteEnabledState(true)
                    DebugLog.add("ext", "uBlock opt-out disable failed: ${error?.javaClass?.simpleName}")
                    settle("opt-out disable failed")
                },
            )
        } catch (t: Throwable) {
            noteEnabledState(true)
            DebugLog.add("ext", "uBlock opt-out disable threw: ${t.javaClass.simpleName}")
            settle("opt-out disable failed")
        }
    }

    /**
     * The user explicitly asks for uBlock (Extensions switch/Try again).
     * Records the explicit ON, then list() first: the AMO file is installed
     * only when uBlock is missing, through INSTALLATION_METHOD_ONBOARDING
     * with its prompt auto-approved through a token bound to uBlock's ID.
     * Success is reported only after private access has actually been applied.
     */
    fun installIfMissing(runtime: GeckoRuntime, onDone: (Map<String, Any?>) -> Unit) {
        runtimeRef = runtime
        AddonManager.recordUblockChoice(true)
        cancelDefaultRetry()
        try {
            runtime.webExtensionController.list().accept(
                { extensions ->
                    val present = extensions?.firstOrNull { it.id == ID }
                    if (present != null) {
                        // The user explicitly asked for uBlock, so a disabled one is turned back on.
                        AddonManager.markUblockSeenInstalled()
                        useExtension(runtime, present, "found", enableIfDisabled = true) { applied ->
                            onDone(
                                if (applied) mapOf("ok" to true, "present" to true)
                                else mapOf("ok" to false, "present" to true, "error" to "private_access_failed"),
                            )
                        }
                    } else {
                        installFromStore(runtime, WebExtensionController.INSTALLATION_METHOD_ONBOARDING, autoApprove = true) { ok, error ->
                            onDone(
                                if (ok) mapOf("ok" to true, "present" to false)
                                else mapOf("ok" to false, "present" to false, "error" to (error ?: "install_failed")),
                            )
                        }
                    }
                },
                { error ->
                    DebugLog.add("ext", "uBlock list before install failed: ${error?.javaClass?.simpleName}")
                    onDone(mapOf("ok" to false, "error" to "list_failed"))
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "uBlock list before install threw: ${t.javaClass.simpleName}")
            onDone(mapOf("ok" to false, "error" to "list_failed"))
        }
    }

    /**
     * The user turns uBlock on in Extensions while it is missing. AddonManager.setEnabled calls this only after
     * list() showed no uBlock (and after recording the explicit ON). Installs from the AMO file through the
     * manager method: the prompt sheet applies, with no auto-approval.
     */
    fun installFromToggle(runtime: GeckoRuntime, onDone: (Boolean) -> Unit) {
        runtimeRef = runtime
        installFromStore(runtime, WebExtensionController.INSTALLATION_METHOD_MANAGER, autoApprove = false) { ok, _ -> onDone(ok) }
    }

    // One store install at a time: a default ensure, a retry and a toggle can
    // race, and Gecko must never run two uBlock installs (two list compiles)
    // at once. Later callers wait for the in-flight result. Main thread only.
    private var installInFlight = false
    private val installWaiters = ArrayList<(Boolean, String?) -> Unit>()

    private fun installFromStore(
        runtime: GeckoRuntime,
        method: String,
        autoApprove: Boolean,
        onDone: (Boolean, String?) -> Unit,
    ) {
        // Gecko fetches the AMO file with no proxy parameter and there is no
        // Tor-routed install path, so refuse while Tor is on (error "tor_active")
        // instead of revealing the real IP. Reusing an installed uBlock (list/enable)
        // touches no network and is not refused.
        if (TorRouteExtension.isTorActive()) {
            onDone(false, "tor_active")
            return
        }
        if (installInFlight) {
            installWaiters.add(onDone)
            return
        }
        installInFlight = true
        transitioning = true
        synchronized(this) { settled = false }
        // Stand Shield down BEFORE Gecko installs uBlock: the install starts
        // uBlock's background page and list compile at once, and the full
        // Shield engine must already be freed (OOM). Restored on failure.
        val wasEnabled = installedAndEnabled
        noteEnabledState(true)
        // Single-use, bound to uBlock's ID, and always removed: on finish, on a synchronous throw,
        // or when the token expires. It can never approve another extension or a later install.
        val token = if (autoApprove) AddonManager.beginAutoApprove(setOf(ID), privateAccess = true) else null
        val settledOnce = AtomicBoolean(false)
        val finish = { ok: Boolean, error: String?, restoreStandDown: Boolean ->
            if (settledOnce.compareAndSet(false, true)) {
                AddonManager.endAutoApprove(token)
                if (restoreStandDown) noteEnabledState(wasEnabled)
                installInFlight = false
                transitioning = false
                settle("install finished")
                val waiters = installWaiters.toList()
                installWaiters.clear()
                onDone(ok, error)
                waiters.forEach { runCatching { it(ok, error) } }
            }
        }
        try {
            runtime.webExtensionController.install(STORE_URL, method).accept(
                { ext ->
                    when {
                        ext == null -> {
                            DebugLog.add("ext", "uBlock install returned no extension")
                            finish(false, "install_failed", true)
                        }
                        ext.id != ID -> {
                            // The AMO file must carry uBlock's ID. Any other ID is
                            // removed again and is not used; a failed removal is reported, not swallowed.
                            DebugLog.add("ext", "uBlock install returned an unexpected id; removing it")
                            try {
                                runtime.webExtensionController.uninstall(ext).accept(
                                    { _ -> finish(false, "unexpected_id", true) },
                                    { error ->
                                        DebugLog.add("ext", "unexpected-id uninstall failed: ${error?.javaClass?.simpleName}")
                                        finish(false, "unexpected_id_uninstall_failed", true)
                                    },
                                )
                            } catch (t: Throwable) {
                                DebugLog.add("ext", "unexpected-id uninstall threw: ${t.javaClass.simpleName}")
                                finish(false, "unexpected_id_uninstall_failed", true)
                            }
                        }
                        TorRouteExtension.isTorActive() -> {
                            // Tor started during the AMO fetch. The fetch
                            // itself cannot be cancelled in GeckoView, but
                            // the copy is not enabled/used: disable it,
                            // restore Shield, and retry after Tor.
                            AddonManager.markUblockProvenance(true)
                            extension = ext
                            try {
                                runtime.webExtensionController.disable(ext, SOURCE_APP).accept(
                                    { _ -> finish(false, "tor_active", true) },
                                    { _ -> finish(false, "tor_active", true) },
                                )
                            } catch (t: Throwable) {
                                finish(false, "tor_active", true)
                            }
                            scheduleDefaultRetry(runtime)
                        }
                        AddonManager.ublockChoice() == AddonManager.UBlockChoice.OFF -> {
                            // The user opted out while this install was in
                            // flight: the recorded OFF wins, so the copy that
                            // just landed is disabled again at once.
                            AddonManager.markUblockSeenInstalled()
                            extension = ext
                            try {
                                runtime.webExtensionController.disable(ext, SOURCE_APP).accept(
                                    { _ -> finish(false, "opted_out", true) },
                                    { _ -> finish(false, "opted_out", false) },
                                )
                            } catch (t: Throwable) {
                                finish(false, "opted_out", false)
                            }
                        }
                        else -> {
                            AddonManager.markUblockProvenance(true)
                            useExtension(runtime, ext, "installed", enableIfDisabled = true) { applied ->
                                AddonManager.markUblockSeenInstalled()
                                // private_access_failed still leaves uBlock on,
                                // so Shield stays stood down (no restore).
                                if (applied) finish(true, null, false)
                                else finish(false, "private_access_failed", false)
                            }
                        }
                    }
                },
                { error ->
                    Log.w(TAG, "uBlock install failed: ${error?.message}")
                    DebugLog.add("ext", "uBlock install failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                    finish(false, error?.message ?: "install_failed", true)
                },
            )
        } catch (t: Throwable) {
            // A synchronous throw must never leave auto-approval switched on.
            DebugLog.add("ext", "uBlock install threw: ${t.javaClass.simpleName}")
            finish(false, "install_failed", true)
        }
    }

    private var waitingRuntime: GeckoRuntime? = null
    private var idleEnsureRunnable: Runnable? = null

    /**
     * The ensure waits until the first page has stopped ([firstPageStopped]),
     * so the install never runs during the first load or onboarding. If the
     * user stays on Home, the idle fallback ensures uBlock after
     * [IDLE_ENSURE_DELAY_MS] instead — still in the background, never blocking.
     */
    fun installAfterFirstPage(runtime: GeckoRuntime) {
        waitingRuntime = runtime
        val idle = Runnable {
            idleEnsureRunnable = null
            val rt = waitingRuntime ?: return@Runnable
            waitingRuntime = null
            DebugLog.add("ext", "uBlock ensure from Home idle fallback")
            install(rt)
        }
        idleEnsureRunnable = idle
        mainHandler.postDelayed(idle, IDLE_ENSURE_DELAY_MS)
    }

    /** Called by GeckoEngine when a page stops. The first call starts the ensure that was deferred. */
    fun firstPageStopped() {
        val runtime = waitingRuntime ?: return
        waitingRuntime = null
        idleEnsureRunnable?.let { mainHandler.removeCallbacks(it) }
        idleEnsureRunnable = null
        install(runtime)
    }

    /** Schedules the next default-install retry (offline/Tor/failure), unless opted out. */
    private fun scheduleDefaultRetry(runtime: GeckoRuntime) {
        if (AddonManager.ublockChoice() == AddonManager.UBlockChoice.OFF) return
        cancelDefaultRetry()
        val delay = RETRY_DELAYS_MS[minOf(retryAttempt, RETRY_DELAYS_MS.lastIndex)]
        retryAttempt++
        val runnable = Runnable {
            retryRunnable = null
            if (AddonManager.ublockChoice() == AddonManager.UBlockChoice.OFF) return@Runnable
            DebugLog.add("ext", "uBlock default install retry")
            install(runtime)
        }
        retryRunnable = runnable
        mainHandler.postDelayed(runnable, delay)
    }

    private fun cancelDefaultRetry() {
        retryRunnable?.let { mainHandler.removeCallbacks(it) }
        retryRunnable = null
    }

    /**
     * The user opted out: no pending default install or retry may run again.
     * An install already in flight cannot be cancelled in Gecko, but its
     * completion checks the recorded OFF and disables the copy at once.
     */
    fun cancelDefaultInstall() {
        cancelDefaultRetry()
        retryAttempt = 0
    }

    /**
     * Runs [action] once uBlock is installed and enabled (or has failed). Runs at once if that
     * already happened. If nothing settles within [READY_TIMEOUT_MS], the action runs anyway.
     */
    /** True while an install/enable transition has Shield stood down but
     *  uBlock is not yet confirmed blocking. Page loads should gate on
     *  [whenReady] during this window (GeckoEngine load path). */
    @Volatile
    var transitioning: Boolean = false
        private set

    fun whenReady(action: () -> Unit) {
        synchronized(this) {
            if (transitioning || !settled) {
                waiting.add(action)
                if (!timerSet) {
                    timerSet = true
                    mainHandler.postDelayed({ settle("timeout") }, READY_TIMEOUT_MS)
                }
                return
            }
        }
        action()
    }

    private fun settle(reason: String) {
        val toRun: List<() -> Unit>
        synchronized(this) {
            if (settled) return
            settled = true
            if (reason == "timeout") DebugLog.add("ext", "uBlock not ready after $READY_TIMEOUT_MS ms; loading pages anyway")
            toRun = waiting.toList()
            waiting.clear()
        }
        toRun.forEach { runCatching { it() } }
    }

    /**
     * Adopts [ext] as uBlock: applies its private access, and enables it only when it is already enabled
     * or [enableIfDisabled] says so (fresh install, explicit ask, or the default-on reconcile).
     * A copy the user turned off is left off. [onPrivateApplied], when given,
     * reports whether the private-access apply actually succeeded.
     */
    private fun useExtension(
        runtime: GeckoRuntime,
        ext: WebExtension,
        how: String,
        enableIfDisabled: Boolean,
        onPrivateApplied: ((Boolean) -> Unit)? = null,
    ) {
        extension = ext
        // Called on every launch, for both a fresh install and an extension found by list().
        // Private tabs keep ad blocking after a restart. Error handler: an unhandled GeckoResult error crashes the app.
        // Master switch AND the uBlock row choice (AddonManager.effectivePrivate; uBlock defaults to on).
        BootLogger.log("ext", "uBlock $how: private step, allowed=${AddonManager.effectivePrivate(ID)}") // BOOT_DEBUG
        AddonManager.applyPrivate(runtime, ext) { applied -> onPrivateApplied?.invoke(applied) }
        DebugLog.add("ext", "uBlock $how (${ext.id})")
        if (ext.metaData?.enabled == true) {
            // Already enabled (fresh install, or found at startup): do not
            // enable again. A redundant enable restarts uBlock's background
            // page and recompiles its lists — a memory spike at exactly the
            // moment Shield is also resident.
            noteEnabledState(true)
            settle("already enabled")
        } else if (enableIfDisabled) {
            apply(runtime)
        } else {
            noteEnabledState(false)
            DebugLog.add("ext", "uBlock is off (user switch); leaving it off")
            settle("disabled by user")
        }
    }

    /** Called by the app when Tor starts or stops. Recorded only: uBlock stays enabled during Tor, and an off uBlock stays off. */
    fun setTorActive(runtime: GeckoRuntime, on: Boolean) {
        torActive = on
        if (!on && retryRunnable != null) {
            // A default install deferred for Tor can go now, not at backoff.
            cancelDefaultRetry()
            mainHandler.post { install(runtime) }
        }
    }

    /** Tor is starting. Recorded only. */
    fun beginTor() {
        torActive = true
    }

    /** True while Tor is starting or running. Read by tests and logs; it does not switch uBlock off. */
    fun torRecorded(): Boolean = torActive

    private var enableInFlight = false

    private fun apply(runtime: GeckoRuntime) {
        val ext = extension ?: return
        if (enableInFlight) return
        enableInFlight = true
        transitioning = true
        synchronized(this) { settled = false }
        // Stand Shield down BEFORE Gecko starts uBlock's background page and
        // list compile; a failed enable restores Shield (and retries later
        // while the choice is not OFF).
        noteEnabledState(true)
        val controller = runtime.webExtensionController
        // Source must be EnableSource.APP (2). 0 is not valid and crashed the app on.
        // Each call has an error handler: an unhandled GeckoResult error crashes the main thread.
        val onError = { error: Throwable? ->
            enableInFlight = false
            transitioning = false
            settle("enable failed")
            noteEnabledState(false)
            DebugLog.add("ext", "uBlock enable failed: ${error?.javaClass?.simpleName}: ${error?.message}")
            scheduleDefaultRetry(runtime)
            settle("apply failed")
        }
        BootLogger.log("ext", "uBlock enable start") // BOOT_DEBUG
        try {
            controller.enable(ext, SOURCE_APP).accept(
                { _ -> BootLogger.log("ext", "uBlock enable ok"); enableInFlight = false; transitioning = false; retryAttempt = 0; noteEnabledState(true); settle("applied") }, // BOOT_DEBUG
                { error -> BootLogger.log("ext", "uBlock enable error: ${error?.javaClass?.simpleName}"); onError(error) }, // BOOT_DEBUG
            )
        } catch (t: Throwable) {
            onError(t)
        }
    }
}
