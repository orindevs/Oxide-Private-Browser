// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.Manifest
import android.app.role.RoleManager
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.content.Context
import android.content.res.Configuration
import android.util.Rational
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import android.provider.Settings
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import androidx.browser.customtabs.CustomTabsIntent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Oxide Browser — MainActivity (native bridge).
 * Exposes the platform channel used by lib/services/platform_service.dart.
 */
/** Guards the crash-flush handler so it is installed once per process (see installCrashFlush). */
private val crashFlushLock = Any()
private var crashFlushInstalled = false

class MainActivity : FlutterFragmentActivity() {

    companion object {
        /** 9.6: names used by the launcher shortcuts in res/xml/shortcuts.xml. */
        private val SHORTCUTS = setOf("new-private-tab", "new-onion-tab", "search", "burn")

        const val METHOD_CHANNEL = "org.oxide.browser/platform"
        private val APP_ICON_ALIASES = mapOf(
            "ember" to "org.oxide.browser.LauncherEmber",
            "white" to "org.oxide.browser.LauncherWhite",
            "black" to "org.oxide.browser.LauncherBlack",
        )
        /** Add to Home screen shortcut extra: the pinned https address. */
        const val EXTRA_PINNED_URL = "oxide_pinned_url"
        /** Media notification tap: Dart tab id of the playing tab to open. */
        const val EXTRA_OPEN_MEDIA_TAB = "oxide_open_media_tab"
        /** Play update notification tap: "start" or "complete" (PlayUpdateManager). */
        const val EXTRA_PLAY_UPDATE_ACTION = "oxide_play_update_action"
        /** BOOT_DEBUG (temporary): Dart boot log lines and the first-frame signal. Remove before release. */
        const val BOOT_CHANNEL = "org.oxide.browser/boot"
        /**
         * Startup watchdog (production, not just BOOT_DEBUG): resumed with
         * no Dart first frame for this long means the Flutter surface is
         * dead (second-launch black screen). the watchdog only shows
         * the native recovery screen. It never auto-restarts: the earlier builds
         * automatic trampoline+killProcess loop is itself a prime suspect
         * for the stuck splash on the owner's Vivo/Android 17 (see onCreate).
         * The recovery screen's Restart button is user-tapped from the
         * foreground, the one place a cold-process restart is reliable.
         */
        private const val BOOT_WATCHDOG_MS = 8000L
        const val EVENT_SHIELD = "org.oxide.browser/shield_events"
        const val EVENT_TOR = "org.oxide.browser/tor_events"
        const val EVENT_PERMISSION = "org.oxide.browser/permission_events"
        private const val REQ_DEFAULT_BROWSER = 4001
        private const val REQ_PICK_DESTINATION = 4003
        /** Repeated burn shortcuts inside this window are coalesced into one confirmation. */
        private const val BURN_SHORTCUT_COALESCE_MS = 15_000L

        @Volatile
        private var pendingPickResultHolder: MethodChannel.Result? = null

        /** Mode ("tree"/"create"/"open") of the pending pick, so onActivityResult
         * can take only the grants that mode needs. */
        @Volatile
        private var pendingPickModeHolder: String? = null

        /**
         * URIs the system picker actually returned in this process, with the
         * access the pick granted (uri -> (writeAllowed, expiryMs)). This is the
         * provenance readTextFromUri/writeTextToUri check: Dart-supplied URIs
         * that were never picked (or persisted, see isGrantedTextUri) are refused.
         * Bounded and expiring; guarded by itself.
         */
        private val pickerGrantedUris = LinkedHashMap<String, Pair<Boolean, Long>>()
        private const val PICKER_GRANT_TTL_MS = 60L * 60 * 1000
        private const val MAX_PICKER_GRANTS = 32
        /** External VIEW URLs longer than this are refused, like the other capture paths. */
        private const val MAX_EXTERNAL_URL_CHARS = 8192

        /**
         * Second launch in a live process (radical simplification).
         *
         * earlier builds treated any second MainActivity creation in one process
         * (activity destroyed by Back/swipe-away/system reclaim while a
         * foreground service or Gecko children kept the process alive) as
         * doomed: it started RestartActivity in a `:restart` process from
         * onCreate -- before super.onCreate, before resume, window never
         * drawn -- then finish()+killProcess() immediately. The owner's
         * Vivo/Android 17 still stuck on splash/black in earlier builds, while
         * the Pixel/Android 14 emulator passed every variant it could
         * force. That automatic path has several OEM-fragile steps, any
         * one of which leaves a splash with no activity behind it:
         * - startActivity is async; killing the launching process in the
         * same breath can get the pending trampoline launch dropped
         * with the dying task on OEM task managers.
         * - the trampoline delayed its relaunch 400 ms from onResume and
         * cancelled it onPause, with a 4 s deadline that could fire
         * from the background, where Android's background-activity-
         * launch rules silently drop startActivity (no exception, so
         * the old code marked itself relaunched and finished).
         * - CLEAR_TASK intents in both directions plus a `:restart`
         * taskAffinity are nonstandard task behaviour for OEM recents.
         *
         * There is no cached FlutterEngine anywhere in this app, and
         * shouldDestroyEngineWithHost() is true, so a recreated activity
         * gets a brand-new FlutterFragment, engine and Dart isolate from
         * the standard FlutterFragmentActivity lifecycle -- exactly what
         * every stock Flutter app does on Back-then-relaunch in a live
         * process. this therefore creates normally on every launch. The
         * only recreate special-casing left is: discard saved fragment
         * state (super.onCreate(null), so no stale FlutterFragment is
         * restored), re-arm the first-frame watchdog, and log it. If the
         * surface still does not paint, the watchdog shows the native
         * recovery screen instead of a stuck splash or a restart loop.
         *
         * This flag only detects the recreate for those three things; it
         * never blocks or redirects a launch.
         */
        @Volatile
        private var mainActivityEverCreatedInProcess = false

        /** A configuration-change recreate is the standard path: keep its saved state. */
        @Volatile
        private var mainActivityConfigRecreatePending = false

        /** Dart first frame is per-process: a recreated activity must not wait for a signal Dart sent once. */
        @Volatile
        private var dartFirstFrameInProcess = false

        /** Shield list build is scheduled once per process (see scheduleShieldLoad). */
        @Volatile
        private var shieldLoadScheduledInProcess = false
    }

    private val main = Handler(Looper.getMainLooper())

    /** Play flexible-update consent dialog result (PlayUpdateManager). */
    private val playUpdateLauncher =
        registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
            PlayUpdateManager.onFlowResult(result.resultCode)
        }
    private var shieldSink: EventChannel.EventSink? = null
    private var torSink: EventChannel.EventSink? = null
    // The pending pickDestination result lives in the companion object, so an activity recreation
    // while the picker is open can still complete the Dart future from the new instance.
    private var pendingPickResult: MethodChannel.Result?
        get() = pendingPickResultHolder
        set(value) { pendingPickResultHolder = value }

    /** Platform channel to Dart, kept so native can push an external link. */
    private var platformChannel: MethodChannel? = null

    /** Battery Saver flips glass to solid live; unregister in onDestroy. */
    private var powerSaveReceiver: BroadcastReceiver? = null

    /** {powerSave, reduceTransparency}: either one forces solid glass in Dart. */
    /** Session artwork as small JPEG bytes for the Home Now Playing
     * thumbnail; null when the site reports no artwork. Cached by
     * bitmap identity so the 2s Home poll does not re-encode. */
    private var homeArtworkSource: android.graphics.Bitmap? = null
    private var homeArtworkBytes: ByteArray? = null

    /** Small JPEG for a history thumbnail; null when no artwork. */
    private fun artworkBytes(source: android.graphics.Bitmap?): ByteArray? {
        val bmp = source ?: return null
        val scaled = if (bmp.width > 160 || bmp.height > 160) {
            val scale = 160f / maxOf(bmp.width, bmp.height)
            android.graphics.Bitmap.createScaledBitmap(
                bmp,
                maxOf(1, (bmp.width * scale).toInt()),
                maxOf(1, (bmp.height * scale).toInt()),
                true,
            )
        } else {
            bmp
        }
        val out = java.io.ByteArrayOutputStream()
        return if (scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 75, out)) {
            out.toByteArray()
        } else {
            null
        }
    }

    private fun homeMediaArtworkBytes(): ByteArray? {
        val bmp = MediaPlayback.artwork() ?: return null
        if (bmp === homeArtworkSource) return homeArtworkBytes
        val scaled = if (bmp.width > 320 || bmp.height > 320) {
            val scale = 320f / maxOf(bmp.width, bmp.height)
            android.graphics.Bitmap.createScaledBitmap(
                bmp,
                maxOf(1, (bmp.width * scale).toInt()),
                maxOf(1, (bmp.height * scale).toInt()),
                true,
            )
        } else {
            bmp
        }
        val out = java.io.ByteArrayOutputStream()
        val ok = scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, out)
        homeArtworkSource = bmp
        homeArtworkBytes = if (ok) out.toByteArray() else null
        return homeArtworkBytes
    }

    private fun glassSystemState(): Map<String, Any?> {
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val powerSave = pm?.isPowerSaveMode == true
        // No single AOSP key: OEM "reduce transparency / blur" toggles use
        // these names; absent keys read as 0. Remove-animations and
        // high-contrast already reach Dart via AccessibilityFeatures.
        val cr = contentResolver
        val reduceTransparency = listOf("reduce_transparency", "reduce_transparency_and_blur")
            .any { key ->
                (try { Settings.Secure.getInt(cr, key, 0) } catch (_: Throwable) { 0 }) != 0 ||
                (try { Settings.Global.getInt(cr, key, 0) } catch (_: Throwable) { 0 }) != 0 ||
                (try { Settings.System.getInt(cr, key, 0) } catch (_: Throwable) { 0 }) != 0
            }
        return mapOf("ok" to true, "powerSave" to powerSave, "reduceTransparency" to reduceTransparency)
    }

    private fun pushGlassSystemState() {
        platformChannel?.invokeMethod("glassSystemState", glassSystemState())
    }

    /** This instance's identity on the page bridge. A destroyed instance cannot tear down the bridge
     * that a newer instance has taken over, which was the cause of the grey screen after a relaunch. */
    private val bridgeOwnerId: String = java.util.UUID.randomUUID().toString()

    /**
     * Pending external intents, queued in arrival order so a second link/search/shortcut never
     * overwrites an earlier one Dart has not pulled yet. Saved in instance state, so process-death
     * recreation does not lose them. Dart pulls one at a time with takeExternalLink and friends.
     */
    private val pendingExternalUrls = ArrayDeque<String>()
    /**
     * Legacy queue for Add to Home screen taps saved by an older build. The
     * pinned-shortcut extra cannot be authenticated (any app can send it to
     * the exported activity), so pinned URLs now go through the normal
     * external-link policy in [pendingExternalUrls] instead of forcing a
     * standard tab; anything restored into this queue is moved there too.
     */
    private val pendingPinnedUrls = ArrayDeque<String>()
    private val pendingWebSearches = ArrayDeque<String>()
    private val pendingShortcuts = ArrayDeque<String>()
    /** Media notification taps: playing tab ids Dart should select as-is. */
    private val pendingMediaTabs = ArrayDeque<String>()
    /** When the last burn shortcut was accepted, for coalescing (elapsedRealtime). */
    private var lastBurnShortcutAtMs = -BURN_SHORTCUT_COALESCE_MS
    /** True once the launching intent was captured, so recreation never captures it a second time. */
    private var externalIntentCaptured = false

    private fun enqueuePending(queue: ArrayDeque<String>, value: String) {
        if (queue.lastOrNull() == value) return
        queue.addLast(value)
        while (queue.size > 8) queue.removeFirst()
    }

    /**
     * (crash diagnosis): an uncaught exception is written to the persistent Debug Log (class, message, top
     * 15 frames) before the process ends. It chains to the handlers installed earlier (BootLogger and DebugLog), so
     * their behaviour is unchanged. Installed once per process, even if the activity is recreated.
     */
    private fun installCrashFlush() {
        synchronized(crashFlushLock) {
            if (crashFlushInstalled) return
            crashFlushInstalled = true
        }
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val header = "uncaught ${error.javaClass.name} on ${thread.name}: ${error.message}"
                val frames = error.stackTrace.take(15).map { "  at $it" }
                DebugLog.recordCrash(listOf("[crash-main] $header") + frames.map { "[crash-main]$it" })
                BootLogger.log("crash", "uncaught ${error.javaClass.name} (main handler)")
            } catch (_: Throwable) {
                // Logging must never hide the original crash.
            }
            previous?.uncaughtException(thread, error)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Keep the branded splash as the window background from the very
        // first moment, before Flutter swaps in NormalTheme: a slow or
        // failed start must never be plain black.
        try { window.setBackgroundDrawableResource(R.drawable.launch_background) } catch (_: Throwable) {}
        val configRecreate = mainActivityConfigRecreatePending
        mainActivityConfigRecreatePending = false
        val recreatedInProcess = mainActivityEverCreatedInProcess && !configRecreate
        if (recreatedInProcess) {
            // Fresh Dart isolate below: its first frame has not happened
            // yet, whatever the previous instance reported. Re-arming the
            // watchdog is what turns a dead surface into the recovery
            // screen instead of a stuck splash.
            dartFirstFrameInProcess = false
        }
        // always the standard FlutterFragmentActivity lifecycle, on
        // first launch and on recreate in a live process alike. No
        // trampoline, no killProcess, no CLEAR_TASK (see the
        // mainActivityEverCreatedInProcess comment for why the automatic
        // cold-restart path was removed). On a non-config recreate the
        // saved state is discarded so FragmentManager cannot restore a
        // stale FlutterFragment/engine binding; our own pending external
        // intents are still restored from the bundle below.
        super.onCreate(if (recreatedInProcess) null else savedInstanceState)
        mainActivityEverCreatedInProcess = true
        try { window.setBackgroundDrawableResource(R.drawable.launch_background) } catch (_: Throwable) {}
        // BOOT_DEBUG (temporary): boot log first, so this launch is recorded even if the setup below fails.
        BootLogger.init(applicationContext)
        BootLogger.installCrashHandler()
        BootLogger.log(
            "main",
            "onCreate owner=${bridgeOwnerId.take(8)} isTaskRoot=$isTaskRoot savedState=${savedInstanceState != null} recreated=$recreatedInProcess " +
                "hasGeckoRuntime=${GeckoEngine.hasRuntime()}",
        )
        bootWatchdogStart()
        // Temporary debug log (DebugLog.kt): loads the saved lines and records how the last run ended.
        DebugLog.init(applicationContext)
        installCrashFlush()
        // Dialogs and print need the foreground Activity (held weakly).
        ActivityHolder.set(this)
        DownloadEngine.sweepStaging(applicationContext) // No partial downloads from an earlier run
        BurnManager.onFinished = { result -> platformChannel?.invokeMethod("burnFinished", result) }
        GeckoPrint.cleanStale(applicationContext) // Remove print files left by an earlier run
        PdfViewerBridge.wipeStaleTemp(applicationContext) // Remove PDF viewer copies left by an earlier run
        // Restore pending external intents saved before recreation/process death. The launching
        // intent is captured only once: after that, the saved queue (possibly already consumed)
        // is the truth, so a handled link is never reopened and an unhandled one is never lost.
        if (savedInstanceState != null) {
            externalIntentCaptured = savedInstanceState.getBoolean("external_captured", false)
            savedInstanceState.getStringArrayList("pending_urls")?.let { urls ->
                pendingExternalUrls.addAll(urls.filter { it.length <= MAX_EXTERNAL_URL_CHARS })
            }
            // Legacy pinned queue: route through the external-link policy (see above).
            savedInstanceState.getStringArrayList("pending_pinned_urls")?.let { urls ->
                pendingExternalUrls.addAll(urls.filter { it.length <= 2048 })
            }
            savedInstanceState.getStringArrayList("pending_searches")?.let { pendingWebSearches.addAll(it) }
            savedInstanceState.getStringArrayList("pending_shortcuts")?.let { pendingShortcuts.addAll(it) }
            savedInstanceState.getStringArrayList("pending_media_tabs")?.let { pendingMediaTabs.addAll(it) }
        }
        if (!externalIntentCaptured) {
            externalIntentCaptured = true
            captureExternalLink(intent)
            captureSharedText(intent)
            captureWebSearch(intent)
            captureMediaTab(intent)
            capturePlayUpdateAction(intent)
        }
        SitePolicy.load(applicationContext)
        CnameResolver.updateServers(applicationContext)
        // Background audio: a page playing while covered/backgrounded (the
        // cover or tab switch landed before its play report) asks for the
        // media service through here; only the application context is held.
        val appContext = applicationContext
        MediaPlayback.onServiceStartNeeded = { PlaybackService.start(appContext) }
        // GeckoRuntime is created on demand by the first navigation, never
        // pre-warmed on the startup path (v40/v41): with an existing Gecko
        // profile, runtime creation + built-in addon reinstall can block
        // the main thread long enough to stick on the splash, and a cold
        // second launch only has to paint Flutter Home. Done on demand in
        // the main process only, never in Application.onCreate, because
        // the Gecko child processes also run Application.onCreate and must
        // not create a runtime.
    }

    /**
     * Starts the shield list build once per process, after the first frame
     * (or fallback). the scheduled flag is per-process, not
     * per-instance -- a recreated MainActivity in a live process used to
     * schedule a second full shield build 15 s after its first frame,
     * repeating the heap pressure the deferred load exists to avoid.
     */
    private fun scheduleShieldLoad() {
        synchronized(MainActivity::class.java) {
            if (shieldLoadScheduledInProcess) return
            shieldLoadScheduledInProcess = true
        }
        shieldEngine.loadBundledAsync(applicationContext) { }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean("external_captured", externalIntentCaptured)
        outState.putStringArrayList("pending_urls", ArrayList(pendingExternalUrls))
        outState.putStringArrayList("pending_pinned_urls", ArrayList(pendingPinnedUrls))
        outState.putStringArrayList("pending_searches", ArrayList(pendingWebSearches))
        outState.putStringArrayList("pending_shortcuts", ArrayList(pendingShortcuts))
        outState.putStringArrayList("pending_media_tabs", ArrayList(pendingMediaTabs))
    }

    // Trim only at RUNNING_CRITICAL and at BACKGROUND or above. Never at UI_HIDDEN.
    // The rule itself lives in TabManager.onMemoryPressure. Trim never wipes PRIVATE storage.
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level == android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
            level >= android.content.ComponentCallbacks2.TRIM_MEMORY_BACKGROUND
        ) TabManager.onMemoryPressure(level)
    }

    override fun onLowMemory() {
        super.onLowMemory()
        TabManager.onLowMemory()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (RuntimePermissions.onResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    // BOOT_DEBUG: lifecycle lines carry only names, timing and booleans (see BootLogger).
    override fun onRestart() {
        super.onRestart()
        BootLogger.log("main", "onRestart")
        bootWatchdogStart() // the surface may be reattaching
    }

    override fun onPause() {
        // Backgrounded: no page is foreground-visible, so a Burn-driven
        // shell rebuild onto the playing standard tab cannot stop its
        // background-audio service (see MediaPlayback.appInForeground).
        MediaPlayback.noteAppForeground(false)
        MainHeartbeat.stop()
        BootLogger.log("main", "onPause")
        bootResumed = false
        bootWatchdogCancel()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        MediaPlayback.noteAppForeground(true)
        BootLogger.log("main", "onResume firstFrameReady=$bootFirstFrameReady")
        bootResumed = true
        // The app is back, so a pending burn-on-exit is cancelled and external screens are closed.
        cancelBurnOnExit()
        ExternalLaunch.endAll()
        // The task-removal service runs only while burn-on-exit is on, so a swipe-away burns.
        if (BurnManager.burnOnExitEnabled(this)) BurnTaskService.start(applicationContext) else BurnTaskService.stop(applicationContext)
        bootWatchdogStart() // no-op once the first frame has been reported
        GeckoPageBridge.onActivityResume(bridgeOwnerId)
        // The active network may have changed, and with it the DNS servers the CNAME check uses.
        CnameResolver.updateServers(applicationContext)
        // Back in the app stops the media service only when the playing
        // page is the foreground visible page again. Returning to another
        // tab, Home, the tab grid, Settings or the lock keeps the
        // notification: the video tab is still background audio there.
        if (MediaPlayback.controlledForegroundVisible()) {
            PlaybackService.stop(applicationContext)
        }
        pushGlassSystemState() // Battery Saver / reduce-transparency may have changed
        MainHeartbeat.start() // Stall log while the app is in the foreground
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Recents/other-app return: onResume fires before the window is
        // visible/focused and before the TextureView surface exists
        // again, so the resume rebind alone can be dropped and the page
        // returns black. Focus gain is the reliable "surface is back"
        // signal; rebind then too (staged in GeckoSurface.resume).
        if (hasFocus) GeckoPageBridge.onActivityResume(bridgeOwnerId)
    }

    override fun onDestroy() {
        BootLogger.log("main", "onDestroy finishing=$isFinishing changing=$isChangingConfigurations")
        bootWatchdogCancel()
        ActivityHolder.clear(this)
        // A task being removed or finished while a burn is pending burns now. A rotation does not.
        // Page dialogs, the file picker and runtime-permission requests are answered when the
        // Activity finishes, so no Gecko prompt or Dart future is left waiting on a dead activity.
        if (isFinishing && !isChangingConfigurations) {
            PagePrompts.cancelAll()
            PasskeyActivityDelegate.cancelPending()
            RuntimePermissions.cancelAll()
            pendingPickResult?.let { pending ->
                pendingPickResult = null
                pendingPickModeHolder = null
                pending.success(mapOf("ok" to false, "reason" to "cancelled"))
            }
        }
        if (isFinishing && !isChangingConfigurations && burnOnExitRunnable != null) {
            cancelBurnOnExit()
            // Finishing is the exit the user asked to burn on, even if an external screen was open.
            ExternalLaunch.endAll()
            if (BurnManager.burnOnExitEnabled(this)) BurnManager.wipeWebData(applicationContext)
        }
        if (!isChangingConfigurations && burnOnExitRunnable != null) {
            // The activity is gone for good: the deferred runnable must not retain it. If nothing
            // external is open, the pending burn runs now instead of being lost.
            val shouldBurn = BurnManager.burnOnExitEnabled(this) && !ExternalLaunch.active
            cancelBurnOnExit()
            if (shouldBurn) BurnManager.wipeWebData(applicationContext)
        }
        if (isFinishing && !isChangingConfigurations) ReaderTts.shutdown()
        // A stale instance's destroy is ignored by the bridge when a newer instance owns it.
        powerSaveReceiver?.let { try { unregisterReceiver(it) } catch (_: Throwable) {} }
        powerSaveReceiver = null
        GeckoPageBridge.onActivityDestroy(bridgeOwnerId)
        // a later MainActivity in this same process creates normally
        // with a fresh engine (see mainActivityEverCreatedInProcess).
        // Only a configuration-change recreate is marked, so it keeps its
        // saved state instead of taking the discard-state path.
        if (isChangingConfigurations) {
            mainActivityConfigRecreatePending = true
        }
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        BootLogger.log("main", "onNewIntent") // BOOT_DEBUG
        setIntent(intent)
        captureExternalLink(intent)
        captureSharedText(intent)
        captureWebSearch(intent)
        captureMediaTab(intent)
        if (capturePlayUpdateAction(intent)) {
            platformChannel?.invokeMethod("playUpdateNotification", null)
        }
    }

    /**
     * Play update notification tap: remember "start"/"complete" for Dart
     * (cold start: the startup check reads it; warm start: the
     * playUpdateNotification signal above). Only those two values are
     * accepted, and they only ever trigger a Play update check/flow.
     */
    private fun capturePlayUpdateAction(intent: Intent?): Boolean {
        val action = intent?.getStringExtra(EXTRA_PLAY_UPDATE_ACTION) ?: return false
        intent.removeExtra(EXTRA_PLAY_UPDATE_ACTION)
        if (action != "start" && action != "complete") return false
        PlayUpdateManager.pendingAction = action
        return true
    }

    /**
     * Media notification/thumbnail tap: queue the playing tab's id so
     * Dart selects that exact existing tab — no new tab, no navigation,
     * no reload. The extra is untrusted, so Dart re-checks that the id
     * is an existing standard tab before selecting it.
     */
    private fun captureMediaTab(intent: Intent?) {
        val tabId = intent?.getStringExtra(EXTRA_OPEN_MEDIA_TAB)?.trim() ?: return
        intent.removeExtra(EXTRA_OPEN_MEDIA_TAB)
        if (tabId.isEmpty() || tabId.length > 128) return
        enqueuePending(pendingMediaTabs, tabId)
        platformChannel?.invokeMethod("openMediaTab", null)
    }

    /** Handles Android WEB_SEARCH intents by routing the query text as a search shortcut/URL. */
    private fun captureWebSearch(intent: Intent?) {
        if (intent == null || intent.action != Intent.ACTION_WEB_SEARCH) return
        val query = (intent.getStringExtra(android.app.SearchManager.QUERY) ?: intent.getStringExtra(Intent.EXTRA_TEXT))?.trim()
            ?: return
        if (query.isEmpty() || query.length > 2048) return
        enqueuePending(pendingWebSearches, query)
        intent.action = Intent.ACTION_MAIN
        platformChannel?.invokeMethod("externalLink", null)
    }

    /** 10.13: "Share to Oxide" sends text; the first http(s) link in it opens like any other external link. */
    private fun captureSharedText(intent: Intent?) {
        if (intent == null || intent.action != Intent.ACTION_SEND) return
        val mime = intent.type?.substringBefore(';')?.trim()?.lowercase()
        if (mime != "text/plain") return
        val text = intent.getStringExtra(Intent.EXTRA_TEXT) ?: return
        val url = Regex("""https?://[^\s<>\x22]+""").find(text)?.value ?: return
        if (url.length > 2048) return
        enqueuePending(pendingExternalUrls, url)
        intent.action = Intent.ACTION_MAIN
        platformChannel?.invokeMethod("externalLink", null)
    }

    /**
     * Pins a Home-screen shortcut (Add to Home screen) via
     * [android.content.pm.ShortcutManager.requestPinShortcut] (API 26+, our
     * minSdk). https only, real host, never .onion. The shortcut intent is an
     * explicit ACTION_VIEW to this activity carrying EXTRA_PINNED_URL. The
     * extra cannot be authenticated, so a tap is routed through the normal
     * external-link tab-kind policy on both cold and warm starts. The id is a
     * hash of the address, so pinning the same page again
     * updates its shortcut instead of piling up copies. Nothing is stored by
     * Oxide itself; the launcher owns the shortcut.
     */
    private fun pinToHome(url: String, title: String, iconBytes: ByteArray?): Map<String, Any?> {
        val uri = runCatching { Uri.parse(url) }.getOrNull()
            ?: return mapOf("ok" to false, "reason" to "bad_url")
        val host = uri.host?.lowercase() ?: ""
        if (uri.scheme?.lowercase() != "https" || host.isEmpty() || host.endsWith(".onion") || url.length > 2048) {
            return mapOf("ok" to false, "reason" to "not_https")
        }
        val manager = getSystemService(android.content.pm.ShortcutManager::class.java)
            ?: return mapOf("ok" to false, "reason" to "unsupported")
        if (!manager.isRequestPinShortcutSupported) {
            return mapOf("ok" to false, "reason" to "unsupported")
        }
        val label = title.ifEmpty { host }.take(40)
        // Site icon when Dart sent a decodable one; otherwise the app icon.
        val icon = iconBytes
            ?.takeIf { it.isNotEmpty() && it.size <= 512 * 1024 }
            ?.let { bytes ->
                runCatching {
                    android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                }.getOrNull()
            }
            ?.let { bitmap -> android.graphics.drawable.Icon.createWithBitmap(bitmap) }
            ?: run {
                val resId = resources.getIdentifier("ic_launcher", "mipmap", packageName)
                if (resId != 0) {
                    android.graphics.drawable.Icon.createWithResource(this, resId)
                } else {
                    android.graphics.drawable.Icon.createWithResource(
                        this, android.R.drawable.sym_def_app_icon
                    )
                }
            }
        val id = "pinned-" + java.security.MessageDigest.getInstance("SHA-256")
            .digest(url.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
            .take(32)
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            setClassName(packageName, "org.oxide.browser.MainActivity")
            addCategory(Intent.CATEGORY_DEFAULT)
            putExtra(EXTRA_PINNED_URL, url)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val info = android.content.pm.ShortcutInfo.Builder(this, id)
            .setShortLabel(label)
            .setLongLabel(label)
            .setIcon(icon)
            .setIntent(intent)
            .build()
        val requested = runCatching { manager.requestPinShortcut(info, null) }.getOrDefault(false)
        return if (requested) {
            mapOf("ok" to true)
        } else {
            mapOf("ok" to false, "reason" to "refused")
        }
    }

    /** Stores an ACTION_VIEW http(s) link and tells Dart. Other schemes are not handled here. */
    private fun captureExternalLink(intent: Intent?) {
        if (intent == null) return
        // Add to Home screen tap. Checked before the action/data so a
        // launcher that delivers the shortcut as a plain launch (data
        // dropped) still opens the site. https + real host + never .onion,
        // re-checked here because extras are untrusted input. There is no
        // sender authentication for launcher shortcuts — any app can spoof
        // this extra to the exported activity — so the URL is queued as a
        // normal external link and Dart's external-link tab-kind policy
        // applies, instead of forcing a history-recording standard tab.
        val pinned = intent.getStringExtra(EXTRA_PINNED_URL)
        if (pinned != null) {
            val pinnedUri = runCatching { Uri.parse(pinned) }.getOrNull()
            val pinnedHost = pinnedUri?.host?.lowercase() ?: ""
            if (pinnedUri != null &&
                pinnedUri.scheme?.lowercase() == "https" &&
                pinnedHost.isNotEmpty() && !pinnedHost.endsWith(".onion") &&
                pinned.length <= 2048
            ) {
                enqueuePending(pendingExternalUrls, pinned)
                intent.removeExtra(EXTRA_PINNED_URL)
                intent.action = Intent.ACTION_MAIN
                intent.data = null
                platformChannel?.invokeMethod("externalLink", null)
            }
            return
        }
        if (intent.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        val scheme = uri.scheme?.lowercase() ?: return
        if (scheme == "oxide") {
            captureShortcut(uri.host, intent)
            return
        }
        if (scheme != "http" && scheme != "https") return
        // Length cap, matching the pinned/shared/search paths: queued URLs are
        // persisted in instance state, so an unbounded one risks an oversized
        // bundle (TransactionTooLargeException) on save.
        val url = uri.toString()
        if (url.length > MAX_EXTERNAL_URL_CHARS) return
        enqueuePending(pendingExternalUrls, url)
        // Consume the intent so a later recreation does not handle it again.
        intent.action = Intent.ACTION_MAIN
        platformChannel?.invokeMethod("externalLink", null)
    }

    /**
     * Stores a launcher shortcut (oxide://<name>) and tells Dart. Unknown names are ignored.
     * These intents are untrusted (any app can send oxide://<name> to the exported
     * activity), so the two consequential shortcuts are gated here, before Dart sees them:
     * burn is coalesced (one pending confirmation at a time, repeats inside
     * [BURN_SHORTCUT_COALESCE_MS] dropped; Dart still shows its confirmation dialog), and
     * new-onion-tab is queued under the distinct name "new-onion-tab-confirm" so no Dart build
     * can auto-create an onion tab (which auto-starts Tor) from an external intent: Dart must
     * show a confirmation first and only then create the tab. An older Dart build does not know
     * the confirm name and ignores it, which fails closed.
     */
    private fun captureShortcut(host: String?, intent: Intent) {
        val name = host?.lowercase() ?: return
        if (name !in SHORTCUTS) return
        val queued = when (name) {
            "burn" -> {
                val now = android.os.SystemClock.elapsedRealtime()
                if ("burn" in pendingShortcuts || now - lastBurnShortcutAtMs < BURN_SHORTCUT_COALESCE_MS) {
                    intent.action = Intent.ACTION_MAIN
                    return
                }
                lastBurnShortcutAtMs = now
                "burn"
            }
            "new-onion-tab" -> {
                if ("new-onion-tab-confirm" in pendingShortcuts) {
                    intent.action = Intent.ACTION_MAIN
                    return
                }
                "new-onion-tab-confirm"
            }
            else -> name
        }
        enqueuePending(pendingShortcuts, queued)
        intent.action = Intent.ACTION_MAIN
        platformChannel?.invokeMethod("shortcut", null)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // Passkeys: the system credential prompt GeckoView asked us to launch.
        if (requestCode == PasskeyActivityDelegate.REQUEST_PASSKEY) {
            PasskeyActivityDelegate.onActivityResult(resultCode, data)
            return
        }
        // The page file input. It always completes its prompt.
        if (requestCode == PagePrompts.REQUEST_FILE) {
            PagePrompts.onFileResult(applicationContext, resultCode, data)
            return
        }
        if (requestCode == REQ_DEFAULT_BROWSER) {
            ExternalLaunch.cancelOne()
            return
        }
        if (requestCode != REQ_PICK_DESTINATION) return
        ExternalLaunch.cancelOne()
        val pending = pendingPickResult ?: return
        pendingPickResult = null
        val mode = pendingPickModeHolder
        pendingPickModeHolder = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            pending.success(mapOf("ok" to false, "reason" to "cancelled"))
            return
        }
        // Least privilege per mode: "open" (import) only reads, so no write or
        // persistable grant is taken for it — the app must not retain write
        // access to a document the user only picked to import. "tree"/"create"
        // persist the grant so library actions (open/hash/delete) survive a
        // restart. Only the read/write bits actually offered are taken, and
        // only when the result offers a persistable grant at all; failure is
        // logged (flags only, never the URI) and reported to Dart as
        // persisted=false instead of being silently swallowed.
        val offered = data?.flags ?: 0
        val flags = if (mode == "open") 0 else offered and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        val persisted = if (flags != 0 && offered and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0) {
            runCatching { contentResolver.takePersistableUriPermission(uri, flags) }.isSuccess
        } else {
            false
        }
        if (!persisted && mode != "open") {
            DebugLog.add("saf", "persistable URI grant not taken (offeredFlags=$offered); access may not survive restart")
        }
        // Provenance for readTextFromUri/writeTextToUri: this URI came from
        // the picker, with write access only for create/tree picks.
        recordPickerGrant(uri, writeAllowed = mode != "open")
        pending.success(mapOf("ok" to true, "uri" to uri.toString(), "persisted" to persisted))
    }

    /** Records a picker-returned URI as provenance for the text read/write handlers. */
    private fun recordPickerGrant(uri: Uri, writeAllowed: Boolean) {
        synchronized(pickerGrantedUris) {
            val now = System.currentTimeMillis()
            pickerGrantedUris.entries.removeAll { it.value.second < now }
            pickerGrantedUris.remove(uri.toString())
            pickerGrantedUris[uri.toString()] = writeAllowed to (now + PICKER_GRANT_TTL_MS)
            while (pickerGrantedUris.size > MAX_PICKER_GRANTS) {
                pickerGrantedUris.remove(pickerGrantedUris.keys.first())
            }
        }
    }

    /**
     * True when [uri] may be read (or, with [write], overwritten) as text:
     * content:// only (never file://, so app-private storage is unreachable),
     * and either the picker returned it in this process with enough access,
     * or a persisted SAF grant covers it. Anything else — a poisoned import
     * or settings entry naming an arbitrary URI — is refused.
     */
    private fun isGrantedTextUri(uri: Uri, write: Boolean): Boolean {
        if (uri.scheme != "content") return false
        val now = System.currentTimeMillis()
        synchronized(pickerGrantedUris) {
            pickerGrantedUris.entries.removeAll { it.value.second < now }
            val grant = pickerGrantedUris[uri.toString()]
            if (grant != null && (!write || grant.first)) return true
        }
        return runCatching {
            contentResolver.persistedUriPermissions.any { grant ->
                (if (write) grant.isWritePermission else grant.isReadPermission) &&
                    (uri == grant.uri || uri.toString().startsWith(grant.uri.toString() + "/"))
            }
        }.getOrDefault(false)
    }

    // The live manager is published so the Burn service can stop the same Tor.
    private val torManager by lazy { TorProxyManager(applicationContext).also { TorProxyManager.live = it } }

    // The pending burn-on-exit runnable, if any. Cancelled when the app returns.
    private var burnOnExitRunnable: Runnable? = null
    private var backgroundedAtMs = 0L
    private val shieldEngine by lazy { ShieldFilterEngine() }

    /**
     * v41 second-launch simplification, made explicit: the engine is
     * destroyed with this activity and never taken from FlutterEngineCache
     * (nothing in the app caches one; returning null also means a crafted
     * external intent cannot attach a cached engine via the
     * `cached_engine_id` extra). A recreated MainActivity therefore always
     * builds a fresh FlutterFragment + engine + Dart isolate through the
     * standard lifecycle, which is what makes the normal-create path in
     * onCreate sufficient -- no trampoline/killProcess needed.
     */
    override fun shouldDestroyEngineWithHost(): Boolean = true

    override fun getCachedEngineId(): String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        shieldEngine.attach(applicationContext)
        // Shield list build deferred past Dart's first frame (see
        // scheduleShieldLoad): building ~1M rules saturates the Java heap
        // (192 MB growth limit on the emulator; OOM + GC thrash ~30 s after
        // cold launch) and competes with splash/first paint.
        // Requests before the swap use the previous (empty) snapshot, as
        // before; a 10 s fallback covers a missed first-frame signal.
        main.postDelayed({ scheduleShieldLoad() }, 30_000)
        ShieldExtension.engine = shieldEngine
        // Daily filter-list auto-update (opt-out in Shield settings, default
        // on). KEEP policy: this never resets the 24 h period.
        FilterUpdateWorker.scheduleFromPrefs(applicationContext)
        // Daily Google Play update check (opt-out in About > Updates,
        // default on). Dart mirrors the toggle/language via
        // setNativeConfig; scheduling here covers a process Dart has
        // not pushed settings in yet.
        PlayUpdateManager.configure(applicationContext, null, null)
        PlayUpdateManager.onInstallState = { state ->
            main.post { platformChannel?.invokeMethod("playUpdateState", state) }
        }
        shieldEngine.onBlocked = { event ->
            main.post { shieldSink?.success(event) }
        }
        torManager.onStatus = { payload ->
            // Keep the native Tor flag in step with every status change, including
            // native-initiated teardowns (error after connect, bridge-restart-required) that
            // never pass through the startTor/stopTor handlers. Starting counts as running so
            // DNS-over-HTTPS stays off during bootstrap.
            val running = payload["state"] == "starting" || payload["state"] == "connected"
            if (OxideNativeFlags.torRunning != running) {
                OxideNativeFlags.torRunning = running
                GeckoEngine.applyTorState()
            }
            torSink?.success(payload)
        }

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // BOOT_DEBUG (temporary): Dart sends boot lines ("log") and the first-frame signal ("firstFrame").
        MethodChannel(messenger, BOOT_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "log" -> {
                    BootLogger.log(call.argument<String>("tag") ?: "dart", call.argument<String>("msg") ?: "")
                    result.success(true)
                }
                "firstFrame" -> {
                    BootLogger.log("dart", "firstFrameRendered")
                    bootFirstFrame()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        // GeckoView page bridge: the only web engine since the WebView removal.
        GeckoPageBridge.install(bridgeOwnerId, messenger, flutterEngine.platformViewsController.registry, applicationContext)
        AddonBridge.install(messenger, applicationContext)
        DebugLog.add("app", "engine configured, GeckoView ${GeckoEngine.GECKO_VIEW_VERSION}")
        val platform = MethodChannel(messenger, METHOD_CHANNEL)
        platform.setMethodCallHandler { call, result -> handle(call, result) }
        platformChannel = platform
        if (powerSaveReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) = pushGlassSystemState()
            }
            powerSaveReceiver = receiver
            registerReceiver(receiver, IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
        }
        pushGlassSystemState()
        // Reader TTS state pushes.
        ReaderTts.onState = { state -> platform.invokeMethod("ttsState", state) }

        EventChannel(messenger, EVENT_SHIELD).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { shieldSink = events }
            override fun onCancel(arguments: Any?) { shieldSink = null }
        })
        EventChannel(messenger, EVENT_PERMISSION).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { SitePolicy.promptSink = events }
            override fun onCancel(arguments: Any?) { SitePolicy.promptSink = null }
        })
        EventChannel(messenger, EVENT_TOR).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { torSink = events }
            override fun onCancel(arguments: Any?) { torSink = null }
        })
    }

    // App-icon variants -> launcher activity-alias class names.
    // Manifest defaults: LauncherEmber enabled, the mono aliases disabled,
    // so COMPONENT_ENABLED_STATE_DEFAULT means "on" only for ember.
    private fun pendingAppIcon(): String? =
        getSharedPreferences("app_icon", MODE_PRIVATE).getString("pending_variant", null)
            ?.takeIf { it in APP_ICON_ALIASES }

    private fun currentAppIcon(): String {
        // A picked icon whose old alias is not disabled yet (deferred to
        // background, below) is still the user's chosen icon.
        pendingAppIcon()?.let { return it }
        for ((variant, alias) in APP_ICON_ALIASES) {
            val state = packageManager.getComponentEnabledSetting(
                ComponentName(packageName, alias),
            )
            val on = state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (state == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT && variant == "ember")
            if (on) return variant
        }
        return "ember"
    }

    private fun setAliasEnabled(alias: String, enabled: Boolean) {
        packageManager.setComponentEnabledSetting(
            ComponentName(packageName, alias),
            if (enabled) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
            PackageManager.DONT_KILL_APP,
        )
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // Home's Back moves the app to the background, as the Android Home key does. The task stays
            // in Recents and the engine keeps running. The app is not closed.
            "moveToBackground" -> {
                moveTaskToBack(true)
                result.success(null)
            }
            // Selectable app icon: exactly one launcher alias is enabled.
            "getAppIcon" -> result.success(mapOf("ok" to true, "variant" to currentAppIcon()))
            "setAppIcon" -> {
                val variant = call.argument<String>("variant")
                if (variant == null || variant !in APP_ICON_ALIASES) {
                    result.success(mapOf("ok" to false, "reason" to "bad_variant"))
                } else {
                    // Enable the chosen alias now, but do NOT disable the
                    // old one while this task is in the foreground: the
                    // old alias is this task's launcher root, and
                    // disabling it finishes the task / closes the app on
                    // OriginOS and other OEM launchers despite
                    // DONT_KILL_APP, while the pinned Home icon (pointing
                    // at the old alias) never updates. The disable is
                    // deferred to onStop (applyPendingAppIcon), when the
                    // user has left the app and the launcher can swap the
                    // entry. Persisted so a process death before then
                    // still applies on the next backgrounding.
                    setAliasEnabled(APP_ICON_ALIASES.getValue(variant), true)
                    getSharedPreferences("app_icon", MODE_PRIVATE).edit()
                        .putString("pending_variant", variant).apply()
                    result.success(mapOf("ok" to true, "variant" to variant, "deferred" to true))
                }
            }
            // Temporary debug log (DebugLog.kt).
            // The newest [limit] lines when given (the HUD asks for a few), else all of them.
            "getDebugLogs" -> result.success(
                mapOf("ok" to true, "lines" to DebugLog.tail(call.argument<Int>("limit") ?: Int.MAX_VALUE)),
            )
            "getDiagnosticSnapshot" -> DiagnosticSnapshot.build(applicationContext) { snap ->
                result.success(mapOf("ok" to true) + snap)
            }
            // Dart errors (FlutterError and PlatformDispatcher) go to the same log, tag "flutter".
            "logFlutter" -> {
                DebugLog.add("flutter", (call.argument<String>("message") ?: "").take(600))
                result.success(null)
            }
            "clearDebugLogs" -> {
                DebugLog.clear()
                result.success(mapOf("ok" to true))
            }
            // Local media sniffing: finds from standard tabs only, in memory.
            // Optional tabId (WebExtension tab id) and/or pageUrl (host match).
            // A quick DOM scan of the page (all frames) runs first so
            // embedded/blob players show up too; it times out fast and
            // network finds stand either way.
            "mediaSniffed" -> {
                val sniffTabId = call.argument<Int>("tabId")
                val sniffPageUrl = call.argument<String>("pageUrl")
                MediaSnifferExtension.scan(sniffPageUrl) {
                    result.success(
                        mapOf(
                            "ok" to true,
                            "items" to MediaSnifferExtension.sniffed(
                                sniffTabId,
                                sniffPageUrl,
                            ),
                        )
                    )
                }
            }

            "getPlatformInfo" -> result.success(
                mapOf(
                    "ok" to true,
                    "platform" to "android",
                    "sdkInt" to Build.VERSION.SDK_INT,
                    "geckoVersion" to GeckoEngine.GECKO_VIEW_VERSION,
                    // Android's own low-RAM flag, used to suspend background tabs.
                    "lowRam" to ((getSystemService(android.app.ActivityManager::class.java))?.isLowRamDevice ?: false),
                    "phase" to "3"
                )
            )

            // Real Widevine state from Android MediaDrm (DrmSupport):
            // availability, security level, version, HDCP. No identifiers.
            "getDrmSupport" -> result.success(DrmSupport.probe())

            "requestDefaultBrowserRole" -> {
                if (Build.VERSION.SDK_INT < 29) {
                    result.success(mapOf("ok" to false, "reason" to "requires_api_29"))
                    return
                }
                val rm = getSystemService(RoleManager::class.java)
                if (rm == null || !rm.isRoleAvailable(RoleManager.ROLE_BROWSER)) {
                    result.success(mapOf("ok" to false, "reason" to "role_unavailable"))
                } else if (rm.isRoleHeld(RoleManager.ROLE_BROWSER)) {
                    result.success(mapOf("ok" to true, "launched" to false, "alreadyDefault" to true))
                } else {
                    @Suppress("DEPRECATION")
                    ExternalLaunch.begin()
                    startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_BROWSER), REQ_DEFAULT_BROWSER)
                    result.success(mapOf("ok" to true, "launched" to true))
                }
            }

            "setPrivateFlagSecure" -> {
                val enable = call.argument<Boolean>("enable") ?: false
                setFlagSecure(enable)
                result.success(mapOf("ok" to true, "secure" to enable))
            }

            // Dart: a full-screen in-app layer (Home, tab grid, Settings-
            // style route, private lock) covers/uncovered the page area.
            // Those paths never swap the Gecko surface, so this is how
            // native learns the playing page stopped being foreground:
            // start the media service at once when covered; stop it when
            // uncovered onto the playing page itself (uncovering onto a
            // different tab keeps the background-audio controls).
            "setMediaPageCovered" -> {
                val covered = call.argument<Boolean>("covered") ?: false
                if (MediaPlayback.notePageCovered(covered)) {
                    PlaybackService.start(applicationContext)
                } else if (!covered && MediaPlayback.controlledForegroundVisible()) {
                    PlaybackService.stop(applicationContext)
                }
                result.success(mapOf("ok" to true, "covered" to covered))
            }

            // Concept Home now-playing card reads/controls
            // Oxide's own media session (same state as the notification).
            // + host, session artwork thumbnail, seek — so
            // any tab's video/audio (YouTube etc.) shows on Home with
            // real metadata only; private/Tor tabs never report here
            // (MediaPlayback only ever tracks standard tabs).
            "homeMediaState" -> {
                val title = MediaPlayback.title()
                val host = MediaPlayback.host()
                val hasMedia = host.isNotEmpty() || title != "Oxide Browser"
                result.success(
                    mapOf(
                        "ok" to true,
                        "hasMedia" to hasMedia,
                        "title" to title,
                        "artist" to MediaPlayback.artist(),
                        "host" to host,
                        "playing" to MediaPlayback.isPlaying(),
                        "tabId" to MediaPlayback.controlledTabId(),
                        "url" to MediaPlayback.controlledUrl(),
                        "positionMs" to MediaPlayback.positionMs(),
                        "durationMs" to MediaPlayback.durationMs(),
                        "artwork" to if (hasMedia) homeMediaArtworkBytes() else null,
                    ),
                )
            }

            "homeMediaHistory" -> {
                // Media Queue playing-pages history, most recent first.
                // Entries auto-remove natively on Stop/tab close/no-next
                // track, so this list is always current when polled.
                val entries = MediaPlayback.historyPages().map { page ->
                    mapOf(
                        "hasMedia" to true,
                        "title" to page.notificationTitle(),
                        "artist" to page.mediaArtist().ifBlank { page.notificationHost() },
                        "host" to page.notificationHost(),
                        "playing" to MediaPlayback.isPagePlaying(page),
                        "tabId" to page.tabId(),
                        "url" to page.mediaPageUrl().ifBlank { page.currentAddress() },
                        "positionMs" to page.mediaPositionMs(),
                        "durationMs" to page.mediaDurationMs(),
                        "artwork" to artworkBytes(page.mediaArtwork()),
                    )
                }
                result.success(mapOf("ok" to true, "entries" to entries))
            }

            "homeMediaControl" -> {
                when (call.argument<String>("action")) {
                    "play" -> MediaPlayback.setPlayback(true)
                    "pause" -> MediaPlayback.setPlayback(false)
                    "stop" -> {
                        MediaPlayback.stopPlayback()
                        PlaybackService.stop(applicationContext)
                    }
                    "next" -> MediaPlayback.nextTrack()
                    "previous" -> MediaPlayback.previousTrack()
                    "seek" -> {
                        val pos = call.argument<Number>("positionMs")?.toLong()
                        if (pos != null && pos >= 0) MediaPlayback.seekTo(pos)
                    }
                }
                result.success(mapOf("ok" to true))
            }

            // New identity. Tor tabs lose their storage and reload once Tor is up. Circuits rotate.
            "newIdentity" -> {
                TabManager.clearTorTabs()
                torManager.newCircuit { ok, reason -> result.success(mapOf("ok" to ok, "reason" to reason)) }
            }

            "startTor" -> {
                // DNS over HTTPS is turned off as soon as Tor starts, not after bootstrap. Before, a
                // slow bootstrap (up to 120 s) left DoH on while Tor was starting. It comes back if Tor fails.
                OxideNativeFlags.torRunning = true
                GeckoEngine.applyTorState()
                torManager.start { payload ->
                    // Tor on: DNS over HTTPS stays off so lookups cannot leave Tor.
                    val ok = payload["ok"] == true
                    OxideNativeFlags.torRunning = ok || torManager.status.running
                    GeckoEngine.applyTorState()
                    result.success(payload)
                }
            }
            "fetchSuggestions" -> {
                val url = call.argument<String>("url") ?: ""
                val viaTor = call.argument<Boolean>("viaTor") ?: true
                if (!viaTor && (OxideNativeFlags.torRunning || torManager.status.running ||
                        TorRouteExtension.isTorActive())
                ) {
                    // Defence in depth, like the download/filter/sync handlers:
                    // a direct suggestion fetch while Tor is active would send
                    // the query and the real IP outside Tor.
                    result.success(mapOf("ok" to false, "reason" to "tor_active_direct_blocked"))
                } else if (!SuggestionFetcher.isAllowed(url)) {
                    result.success(mapOf("ok" to false, "reason" to "not_allowed"))
                } else {
                    val proxy = torManager.socksProxy()
                    if (viaTor && proxy == null) {
                        // Fail closed: never fall back to a direct request while Tor is on.
                        result.success(mapOf("ok" to false, "reason" to "tor_not_ready"))
                    } else {
                        Thread {
                            val body = SuggestionFetcher.fetch(url, if (viaTor) proxy else null, 4000)
                            runOnUiThread { result.success(mapOf("ok" to (body != null), "body" to (body ?: ""))) }
                        }.start()
                    }
                }
            }
            "stopTor" -> {
                torManager.stop()
                OxideNativeFlags.torRunning = false
                GeckoEngine.applyTorState()
                result.success(mapOf("ok" to true))
            }
            "newTorCircuit" -> torManager.newCircuit { ok, reason -> result.success(mapOf("ok" to ok, "reason" to reason)) }
            "onionCircuit" -> torManager.onionCircuit { payload -> result.success(payload) } // 15.3
            "exitCircuit" -> torManager.exitCircuit { payload -> result.success(payload) } // exit relay IP and country
            "getTorStatus" -> result.success(
                mapOf(
                    "ok" to true,
                    "running" to torManager.status.running,
                    "bootstrap" to torManager.status.bootstrapPercent,
                    "error" to torManager.status.error
                )
            )

            "getShieldStats" -> {
                val s = shieldEngine.stats()
                result.success(
                    mapOf(
                        "ok" to true,
                        "rulesLoaded" to s.rulesLoaded,
                        "domainRules" to s.domainRules,
                        "tokenRules" to s.tokenRules,
                        "requestsEvaluated" to s.requestsEvaluated,
                        "requestsBlocked" to s.requestsBlocked,
                        "bytesSavedEstimate" to s.bytesSavedEstimate,
                        // Let Dart warn when shields are not actually enforcing
                        // or the last rule load failed, instead of showing healthy stats.
                        "lastLoadFailed" to shieldEngine.lastLoadFailed,
                        "installed" to ShieldExtension.installed,
                        "installFailed" to ShieldExtension.installFailed,
                        // adblock-rust / stand-down / daily-update state for Shield settings.
                        "rustActive" to s.rustActive,
                        "rustVersion" to s.rustVersion,
                        "ublockStandDown" to s.ublockStandDown,
                        "filterAutoUpdate" to FilterDownloader.autoUpdateEnabled(applicationContext),
                        "lastFilterUpdateMs" to FilterDownloader.lastUpdateMs(applicationContext)
                    )
                )
            }

            "updateShieldRules" -> {
                // Local lists only: reload bundled + user lists from filesDir/filters. Built off the main thread.
                shieldEngine.reloadAsync(applicationContext) { added ->
                    // A failed reload reports added < 0 and keeps the old rules; say so.
                    main.post {
                        result.success(
                            mapOf(
                                "ok" to (added >= 0),
                                "rulesLoaded" to shieldEngine.rulesLoaded,
                                "added" to added,
                                "lastLoadFailed" to shieldEngine.lastLoadFailed
                            )
                        )
                    }
                }
            }

            "setSiteShield" -> {
                val host = call.argument<String>("host") ?: ""
                val enabled = call.argument<Boolean>("enabled") ?: true
                shieldEngine.setSiteException(host, allowed = !enabled)
                result.success(mapOf("ok" to true, "host" to host, "enabled" to enabled))
            }

            "replaceSiteShield" -> {
                // Whole-set replace on profile switch: only the active
                // profile's shield exceptions apply natively.
                val hosts = call.argument<List<String>>("hosts") ?: emptyList()
                shieldEngine.replaceSiteExceptions(hosts)
                result.success(mapOf("ok" to true))
            }

            "setNativeConfig" -> {
                applyNativeConfig(call)
                // No developer console on GeckoView (owner decision): remote debugging stays off.
                result.success(mapOf("ok" to true))
            }

            "takeOpenMediaTab" -> {
                val tabId = pendingMediaTabs.removeFirstOrNull()
                result.success(mapOf("ok" to (tabId != null), "tabId" to tabId))
            }

            "takeWebSearch" -> {
                val query = pendingWebSearches.removeFirstOrNull()
                result.success(mapOf("ok" to (query != null), "query" to query))
            }

            "takeExternalLink" -> {
                val url = pendingExternalUrls.removeFirstOrNull()
                result.success(mapOf("ok" to (url != null), "url" to url))
            }

            "takePinnedShortcut" -> {
                // Pinned URLs are queued as external links now (the extra is
                // spoofable, so it must not bypass the external-link policy).
                // Drain any legacy queue the same way and report none here;
                // Dart's drain loop then pulls it via takeExternalLink.
                while (pendingPinnedUrls.isNotEmpty()) {
                    enqueuePending(pendingExternalUrls, pendingPinnedUrls.removeFirst())
                }
                result.success(mapOf("ok" to false, "url" to null))
            }

            "takeShortcut" -> {
                val name = pendingShortcuts.removeFirstOrNull()
                // Burn and new-onion-tab-confirm must be confirmed by the user in Dart
                // before anything is wiped or Tor is started (see captureShortcut).
                val requiresConfirmation = name == "burn" || name == "new-onion-tab-confirm"
                result.success(
                    mapOf("ok" to (name != null), "name" to name, "requiresConfirmation" to requiresConfirmation)
                )
            }

            "openCustomTab" -> {
                // Opens a standard page in a Custom Tab (the phone's browser). Dart only calls this for
                // standard tabs. Onion and non-web addresses are refused here as well.
                val uri = Uri.parse(call.argument<String>("url") ?: "")
                val scheme = uri.scheme?.lowercase() ?: ""
                val host = uri.host?.lowercase() ?: ""
                val webOk = (scheme == "http" || scheme == "https") && host.isNotEmpty() && !host.endsWith(".onion")
                val launched = webOk && run {
                    ExternalLaunch.begin() // No burn while the Custom Tab is open
                    val ok = runCatching {
                        CustomTabsIntent.Builder().setShowTitle(true).build().launchUrl(this, uri)
                    }.isSuccess
                    if (!ok) ExternalLaunch.cancelOne()
                    ok
                }
                result.success(mapOf("ok" to launched))
            }

            "pinToHome" -> {
                // Add to Home screen: ShortcutManager.requestPinShortcut for an
                // https page (Dart gates on a standard tab; the scheme/host are
                // re-checked here so no other caller can pin a private, onion
                // or non-web address). The launcher shows its own confirmation.
                val url = call.argument<String>("url") ?: ""
                val title = (call.argument<String>("title") ?: "").trim()
                val iconBytes = call.argument<ByteArray>("iconBytes")
                result.success(pinToHome(url, title, iconBytes))
            }

            "respondPermission" -> {
                val id = (call.argument<Number>("id"))?.toLong() ?: -1L
                SitePolicy.answer(id, call.argument<Boolean>("allow") ?: false)
                result.success(mapOf("ok" to true))
            }

            "openAutofillPicker" -> {
                // Oxide does not fill forms itself. Android shows its autofill service picker
                // (system service, Bitwarden, Proton Pass, KeePassDX..).
                val opened = try {
                    ExternalLaunch.begin()
                    startActivity(
                        Intent(android.provider.Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE)
                            .setData(android.net.Uri.parse("package:$packageName"))
                    )
                    true
                } catch (e: Exception) {
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_SETTINGS))
                        true
                    } catch (e2: Exception) {
                        ExternalLaunch.cancelOne()
                        false
                    }
                }
                result.success(mapOf("ok" to opened))
            }

            // Reader TTS: Android TextToSpeech, chunk queue in ReaderTts.
            "ttsSpeak" -> {
                val chunks = (call.argument<List<*>>("chunks") ?: emptyList<Any?>())
                    .mapNotNull { it as? String }
                val rate = (call.argument<Number>("rate"))?.toFloat() ?: 1.0f
                val voiceName = call.argument<String>("voiceName")
                result.success(
                    mapOf("ok" to ReaderTts.speak(applicationContext, chunks, rate, voiceName)),
                )
            }
            "ttsVoices" -> {
                // Voice picker: list only; the engine init is the
                // same one Listen uses. Reply is async (engine warm-up).
                ReaderTts.voices(applicationContext) { voices ->
                    result.success(mapOf("ok" to true, "voices" to voices))
                }
            }
            "ttsPause" -> result.success(mapOf("ok" to ReaderTts.pause()))
            "ttsResume" -> result.success(mapOf("ok" to ReaderTts.resume(applicationContext)))
            "ttsStop" -> {
                ReaderTts.stop()
                result.success(mapOf("ok" to true))
            }
            "ttsSetRate" -> {
                ReaderTts.setRate((call.argument<Number>("rate"))?.toFloat() ?: 1.0f)
                result.success(mapOf("ok" to true))
            }

            "systemAccentColors" -> {
                // Material You wallpaper colours (Android 12+, API 31). The system palette
                // is read here, not in Dart. Older phones get ok=false and the app keeps Oxide Ember.
                if (android.os.Build.VERSION.SDK_INT < 31) {
                    result.success(mapOf("ok" to false, "reason" to "unsupported"))
                } else {
                    val ids = intArrayOf(
                        android.R.color.system_accent1_500,
                        android.R.color.system_accent2_500,
                        android.R.color.system_accent3_500,
                        android.R.color.system_accent1_200,
                    )
                    result.success(mapOf("ok" to true, "colors" to ids.map { getColor(it) }))
                }
            }

            "autofillStatus" -> {
                // Which autofill provider is active, for the Passwords & Autofill row.
                // AutofillManager (API 26+, our minSdk) says whether any provider is enabled. The
                // provider's package comes from the secure setting "autofill_service" ("pkg/Class"),
                // read-only. If that key is missing on a device, the row shows "Enabled" without a name.
                val enabled = try {
                    getSystemService(android.view.autofill.AutofillManager::class.java)
                        ?.hasEnabledAutofillServices() == true
                } catch (e: Exception) {
                    false
                }
                var label: String? = null
                if (enabled) {
                    val pkg = try {
                        android.provider.Settings.Secure.getString(contentResolver, "autofill_service")
                            ?.substringBefore('/')?.takeIf { it.isNotBlank() }
                    } catch (e: Exception) {
                        null
                    }
                    if (pkg != null) {
                        label = try {
                            packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
                        } catch (e: Exception) {
                            pkg
                        }
                    }
                }
                result.success(mapOf("ok" to true, "enabled" to enabled, "provider" to label))
            }

            "openDefaultAppsSettings" -> {
                // About > Set as Default Browser. Opens Android's default apps page.
                val opened = try {
                    startActivity(Intent(android.provider.Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
                    true
                } catch (e: Exception) {
                    false
                }
                result.success(mapOf("ok" to opened))
            }

            // Monthly security-update reminder (UpdateReminderNotifier).
            // Local only: Dart decides when a month has passed and passes
            // translated text; no version is ever checked online.
            "showUpdateReminderNotification" -> {
                val title = call.argument<String>("title") ?: ""
                val body = call.argument<String>("body") ?: ""
                val shown = title.isNotBlank() &&
                    UpdateReminderNotifier.show(applicationContext, title, body)
                result.success(mapOf("ok" to shown))
            }

            "cancelUpdateReminderNotification" -> {
                UpdateReminderNotifier.cancel(applicationContext)
                result.success(mapOf("ok" to true))
            }

            "openPlayStoreListing" -> {
                // Reminder "Update now" fallback / non-Play installs.
                // market:// first, https listing as fallback.
                result.success(
                    mapOf("ok" to UpdateReminderNotifier.openPlayStore(this))
                )
            }

            // Automatic Google Play update check (PlayUpdateManager):
            // daily worker + throttled launch check, notification only
            // when Play reports a newer version, flexible in-app flow.
            "checkPlayUpdate" -> {
                val force = call.argument<Boolean>("force") ?: false
                PlayUpdateManager.check(
                    applicationContext,
                    force = force,
                    notify = true,
                ) { update -> result.success(update) }
            }

            "startPlayUpdate" -> {
                PlayUpdateManager.pendingAction = null
                PlayUpdateManager.startFlexible(this, playUpdateLauncher) { update ->
                    result.success(update)
                }
            }

            "completePlayUpdate" -> {
                PlayUpdateManager.pendingAction = null
                result.success(
                    mapOf("ok" to PlayUpdateManager.complete(applicationContext))
                )
            }

            "snoozePlayUpdate" -> {
                PlayUpdateManager.pendingAction = null
                PlayUpdateManager.snooze(applicationContext)
                result.success(mapOf("ok" to true))
            }

            "clearSiteCookies" -> {
                // Shield popover, cookies of one host.
                val host = call.argument<String>("host") ?: ""
                GeckoEngine.clearSiteCookies(applicationContext, host) { err ->
                    result.success(mapOf("ok" to (err == null), "error" to err))
                }
            }

            "clearSiteData" -> {
                // Auto-Shred Sites. Cookies and site storage of one site, when its last tab closes.
                val domain = call.argument<String>("domain") ?: ""
                GeckoEngine.clearSiteData(domain) { err ->
                    result.success(mapOf("ok" to (err == null), "error" to err))
                }
            }

            "openPrivateDnsSettings" -> {
                // Oxide does not change DNS itself. Open Android's Private DNS page instead.
                val opened = try {
                    startActivity(Intent("android.settings.PRIVATE_DNS_SETTINGS"))
                    true
                } catch (e: Exception) {
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_WIRELESS_SETTINGS))
                        true
                    } catch (e2: Exception) {
                        false
                    }
                }
                result.success(mapOf("ok" to opened))
            }

            "getGlassSystemState" -> result.success(glassSystemState())
            "cancelFilterDownload" -> {
                FilterDownloader.cancelDownload()
                result.success(mapOf("ok" to true))
            }
            "downloadFilterLists" -> {
                // User-triggered only. Runs off the main thread; the engine reloads on the main thread.
                // When Tor is active, route through Tor SOCKS and fail closed if the proxy is unavailable.
                val raw = call.argument<List<Map<String, Any?>>>("items") ?: emptyList()
                val items = raw.mapNotNull { m ->
                    val url = m["url"] as? String
                    val file = m["file"] as? String
                    if (url == null || file == null) null else Pair(url, file)
                }
                val viaTor = OxideNativeFlags.torRunning
                val proxy = if (viaTor) torManager.socksProxy() else null
                if (viaTor && proxy == null) {
                    result.success(mapOf("ok" to false, "error" to "tor_not_connected"))
                } else {
                    FilterDownloader.onProgress = { index, total, bytes, totalBytes ->
                        main.post {
                            platformChannel?.invokeMethod(
                                "filterUpdateProgress",
                                mapOf(
                                    "index" to index, "total" to total,
                                    "bytes" to bytes, "totalBytes" to totalBytes,
                                ),
                            )
                        }
                    }
                    Thread {
                        val results = FilterDownloader.download(applicationContext, items, proxy)
                        FilterDownloader.onProgress = null
                        shieldEngine.reloadAsync(applicationContext) { added ->
                            if (added >= 0) {
                                FilterDownloader.recordUpdate(applicationContext, shieldEngine.rulesLoaded)
                            }
                            // Ok reflects the reload too, not just the downloads.
                            main.post {
                                result.success(
                                    mapOf(
                                        "ok" to (added >= 0),
                                        "results" to results,
                                        "rulesLoaded" to shieldEngine.rulesLoaded,
                                        "added" to added,
                                        "lastLoadFailed" to shieldEngine.lastLoadFailed
                                    )
                                )
                            }
                        }
                    }.start()
                }
            }

            "requestNotificationPermission" -> {
                // Android 13+ requires a runtime grant before background-audio
                // controls, download notices or the burn notification can show.
                // Resolve only after the user answers, so onboarding/start
                // flows do not navigate away under the system dialog.
                if (Build.VERSION.SDK_INT < 33) {
                    result.success(mapOf("ok" to true, "granted" to true))
                } else {
                    RuntimePermissions.ensure(
                        this,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    ) { granted ->
                        result.success(
                            mapOf(
                                "ok" to true,
                                "granted" to granted,
                                "requested" to true,
                            )
                        )
                    }
                }
            }

            "startBurnService" -> {
                // A refused background start must not be reported as a shown notice.
                val started = BurnForegroundService.start(
                    applicationContext, call.argument<String>("mode") ?: "private", call.argument<Int>("count") ?: 1
                )
                result.success(mapOf("ok" to started))
            }
            "stopBurnService" -> {
                BurnForegroundService.stop(applicationContext)
                result.success(mapOf("ok" to true))
            }

            // The reply is sent only after every clear has finished.
            "burnSession" -> BurnManager.burnAll(applicationContext, torManager) { result.success(it) }
            "burnStandard" -> BurnManager.burnStandard(applicationContext) { result.success(it) }

            // Include "ok" like every other reply; "available" is unchanged.
            "vaultAvailable" -> result.success(
                mapOf("ok" to true, "available" to VaultBridge.available(applicationContext))
            )

            // Tab lock accepts weak biometrics / device PIN (see VaultBridge);
            // vaultAvailable stays strong-only for the Keystore vault.
            "tabLockAvailable" -> result.success(
                mapOf("ok" to true, "available" to VaultBridge.tabLockAvailable(applicationContext))
            )

            "vaultRead" -> VaultBridge.read(this) { r ->
                r.fold(
                    onSuccess = { json -> result.success(mapOf("ok" to true, "json" to json)) },
                    onFailure = { e -> result.success(mapOf("ok" to false, "reason" to (e.message ?: "unknown"))) }
                )
            }

            "vaultWrite" -> {
                val json = call.argument<String>("json") ?: "[]"
                VaultBridge.write(this, json) { r ->
                    r.fold(
                        onSuccess = { result.success(mapOf("ok" to true)) },
                        onFailure = { e -> result.success(mapOf("ok" to false, "reason" to (e.message ?: "unknown"))) }
                    )
                }
            }

            "vaultExport" -> {
                // Encrypts the export text with the user's passphrase off the main thread. Nothing is written here.
                val text = call.argument<String>("text") ?: ""
                val pass = call.argument<String>("passphrase") ?: ""
                if (pass.length < VaultTransfer.MIN_PASSPHRASE) {
                    result.success(mapOf("ok" to false, "reason" to "passphrase_short"))
                } else {
                    Thread {
                        val out = runCatching { VaultTransfer.encrypt(text, pass) }.getOrNull()
                        main.post {
                            if (out == null) result.success(mapOf("ok" to false, "reason" to "encrypt_failed"))
                            else result.success(mapOf("ok" to true, "text" to out))
                        }
                    }.start()
                }
            }

            "vaultImport" -> {
                val blob = call.argument<String>("blob") ?: ""
                val pass = call.argument<String>("passphrase") ?: ""
                Thread {
                    val plain = VaultTransfer.decrypt(blob, pass)
                    main.post {
                        if (plain == null) result.success(mapOf("ok" to false, "reason" to "wrong_passphrase_or_damaged"))
                        else result.success(mapOf("ok" to true, "text" to plain))
                    }
                }.start()
            }

            "vaultConfirmClear" -> VaultBridge.confirmClear(this) { reason ->
                result.success(mapOf("ok" to (reason == "ok"), "reason" to reason))
            }

            "privateUnlock" -> VaultBridge.confirmUnlock(this) { reason ->
                result.success(mapOf("ok" to (reason == "ok"), "reason" to reason))
            }

            // Phase-1 encrypted local store (history/bookmarks/settings):
            // AES-256-GCM under a hardware Keystore key that never leaves
            // native code. Crypto runs off the main thread; replies carry
            // only the opaque envelope / plaintext Dart already held, and
            // failure reasons are stable codes, never payloads.
            "localCryptoStatus" -> Thread {
                val out = runCatching { LocalStoreCrypto.status() }
                    .getOrElse { mapOf("ok" to false, "available" to false, "reason" to "keystore_unavailable") }
                main.post { result.success(out) }
            }.start()
            "localCryptoEncrypt" -> {
                val keyName = call.argument<String>("key")
                val text = call.argument<String>("text")
                if (keyName == null || text == null) {
                    result.success(mapOf("ok" to false, "reason" to "bad_args"))
                } else {
                    Thread {
                        val out = runCatching {
                            mapOf("ok" to true, "text" to LocalStoreCrypto.encrypt(keyName, text))
                        }.getOrElse { mapOf("ok" to false, "reason" to "encrypt_failed") }
                        main.post { result.success(out) }
                    }.start()
                }
            }
            "localCryptoDecrypt" -> {
                val keyName = call.argument<String>("key")
                val text = call.argument<String>("text")
                if (keyName == null || text == null) {
                    result.success(mapOf("ok" to false, "reason" to "bad_args"))
                } else {
                    Thread {
                        val out = runCatching {
                            mapOf("ok" to true, "text" to LocalStoreCrypto.decrypt(keyName, text))
                        }.getOrElse { mapOf("ok" to false, "reason" to "decrypt_failed") }
                        main.post { result.success(out) }
                    }.start()
                }
            }

            // Bitwarden fetch-on-tap crypto: in-memory only, nothing
            // persisted. Failure reasons are stable codes.
            "bitwardenLoginHash", "bitwardenUnlock", "bitwardenDecryptField", "bitwardenEncryptField" -> {
                val method = call.method
                Thread {
                    val out = runCatching {
                        when (method) {
                            "bitwardenLoginHash" -> mapOf(
                                "ok" to true,
                                "loginHash" to BitwardenCrypto.loginHashOnly(
                                    call.argument<String>("email") ?: "",
                                    call.argument<String>("password") ?: "",
                                    call.argument<Int>("iterations") ?: 600000,
                                ),
                            )
                            "bitwardenUnlock" -> {
                                val r = BitwardenCrypto.unlock(
                                    call.argument<String>("email") ?: "",
                                    call.argument<String>("password") ?: "",
                                    call.argument<Int>("iterations") ?: 600000,
                                    call.argument<String>("protectedKey") ?: "",
                                )
                                mapOf("ok" to true) + r
                            }
                            "bitwardenDecryptField" -> mapOf(
                                "ok" to true,
                                "text" to BitwardenCrypto.decryptEncString(
                                    call.argument<String>("encString") ?: "",
                                    android.util.Base64.decode(
                                        call.argument<String>("userKey") ?: "",
                                        android.util.Base64.DEFAULT,
                                    ),
                                ),
                            )
                            else -> mapOf(
                                "ok" to true,
                                "text" to BitwardenCrypto.encryptEncString(
                                    call.argument<String>("plainText") ?: "",
                                    android.util.Base64.decode(
                                        call.argument<String>("userKey") ?: "",
                                        android.util.Base64.DEFAULT,
                                    ),
                                ),
                            )
                        }
                    }.getOrElse { mapOf("ok" to false, "reason" to "crypto_failed") }
                    main.post { result.success(out) }
                }.start()
            }

            "vaultReset" -> {
                val ok = runCatching { VaultBridge.reset(applicationContext) }.getOrDefault(false)
                result.success(mapOf("ok" to ok, "reason" to if (ok) "" else "reset_failed"))
            }

            "downloadEnqueue" -> {
                val url = call.argument<String>("url") ?: ""
                if (!url.startsWith("https://") && !url.startsWith("http://")) {
                    result.success(mapOf("ok" to false, "reason" to "unsupported_scheme"))
                } else {
                    val dest = call.argument<String>("destUri")?.let { Uri.parse(it) }
                    // Tor tabs: the job takes the Tor SOCKS proxy now. No Tor, no download (fail closed).
                    val viaTor = call.argument<Boolean>("viaTor") ?: false
                    val proxy = if (viaTor) torManager.socksProxy() else null
                    if (!viaTor && (OxideNativeFlags.torRunning || torManager.status.running)) {
                        // While Tor is running a direct download would reveal the real
                        // IP. Tor-routed jobs (viaTor) are unaffected; direct starts are refused
                        // here as well as in Dart, so no future Dart path can bypass Tor.
                        result.success(mapOf("ok" to false, "reason" to "tor_active_direct_blocked"))
                    } else if (viaTor && proxy == null) {
                        result.success(mapOf("ok" to false, "reason" to "tor_not_connected"))
                    } else {
                        val id = DownloadEngine.enqueue(
                            applicationContext,
                            url,
                            call.argument<String>("fileName") ?: "download",
                            wifiOnly = call.argument<Boolean>("wifiOnly") ?: false,
                            stripExif = call.argument<Boolean>("stripExif") ?: true,
                            parallel = call.argument<Boolean>("parallel") ?: true,
                            destUri = dest,
                            destIsTree = call.argument<Boolean>("destIsTree") ?: false,
                            proxy = proxy,
                            // VirusTotal quarantine key (opt-in, hash only).
                            // Never for Tor jobs; the engine re-checks too.
                            vtApiKey = if (viaTor) null else call.argument<String>("vtApiKey"),
                            profileId = call.argument<String>("profileId")
                        )
                        result.success(mapOf("ok" to true, "id" to id))
                    }
                }
            }

            "downloadSha256" -> {
                // Hash of a finished download. Dart compares it with the value the user typed.
                // By job id while the app runs; by saved URI for library entries after a restart.
                // Hashing streams the whole file, so it runs on a worker thread; the reply is
                // posted back to the main thread exactly once.
                val uriArg = call.argument<String>("uri")
                val idArg = call.argument<Number>("id")?.toLong() ?: -1L
                Thread {
                    val hash = runCatching {
                        if (uriArg != null) {
                            DownloadEngine.sha256Uri(applicationContext, Uri.parse(uriArg))
                        } else {
                            DownloadEngine.sha256(applicationContext, idArg)
                        }
                    }.getOrNull()
                    main.post {
                        if (hash == null) result.success(mapOf("ok" to false, "reason" to "not_found"))
                        else result.success(mapOf("ok" to true, "sha256" to hash))
                    }
                }.start()
            }

            "downloadDelete" -> {
                val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                result.success(mapOf("ok" to (uri != null && DownloadEngine.delete(applicationContext, uri))))
            }

            "downloadOpen" -> {
                // Open or share a saved file. Dart passes the saved URI and the file name (for the MIME type).
                val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                val name = call.argument<String>("fileName") ?: "download"
                if (uri == null) {
                    result.success(mapOf("ok" to false, "reason" to "not_found"))
                } else {
                    try {
                        val intent = DownloadEngine.openIntent(applicationContext, uri, name, call.argument<Boolean>("share") ?: false, call.argument<Boolean>("play") ?: false)
                        ExternalLaunch.begin() // The open or share screen is outside the app
                        startActivity(intent)
                        result.success(mapOf("ok" to true))
                    } catch (e: android.content.ActivityNotFoundException) {
                        ExternalLaunch.cancelOne()
                        result.success(mapOf("ok" to false, "reason" to "no_app"))
                    } catch (e: Exception) {
                        ExternalLaunch.cancelOne()
                        result.success(mapOf("ok" to false, "reason" to "open_failed"))
                    }
                }
            }

            "downloadRename" -> {
                val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                val newName = call.argument<String>("newName") ?: ""
                if (uri == null || newName.isBlank()) {
                    result.success(mapOf("ok" to false, "reason" to "not_found"))
                } else {
                    Thread {
                        val reply = DownloadEngine.rename(applicationContext, uri, newName)
                        main.post { result.success(reply) }
                    }.start()
                }
            }

            "downloadThumb" -> {
                val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                // Decoding runs off the main thread; the reply is posted back to it.
                Thread {
                    val bytes = if (uri == null) null else DownloadEngine.thumbnail(applicationContext, uri)
                    Handler(Looper.getMainLooper()).post {
                        if (bytes == null) result.success(mapOf("ok" to false, "reason" to "no_thumb"))
                        else result.success(mapOf("ok" to true, "bytes" to bytes))
                    }
                }.start()
            }

            // Inline PDF viewer (PdfViewer.kt): open/render/close one document.
            // Rendering runs off the main thread; replies post back to it.
            "pdfOpen" -> {
                val uri = call.argument<String>("uri")
                val password = call.argument<String>("password")
                Thread {
                    val reply = if (uri.isNullOrEmpty()) {
                        mapOf("ok" to false, "reason" to "not_found")
                    } else {
                        PdfViewerBridge.open(applicationContext, uri, password)
                    }
                    main.post { result.success(reply) }
                }.start()
            }

            // PDF depth (API 35+ in PdfViewer.kt): search, page text,
            // links, annotate-and-save-copy. Same worker-thread pattern.
            "pdfSearch" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                val query = call.argument<String>("query") ?: ""
                Thread {
                    val reply = PdfViewerBridge.search(token, query)
                    main.post { result.success(reply) }
                }.start()
            }

            "pdfPageText" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                val page = call.argument<Number>("page")?.toInt() ?: -1
                Thread {
                    val reply = PdfViewerBridge.pageText(token, page)
                    main.post { result.success(reply) }
                }.start()
            }

            "pdfPageLinks" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                val page = call.argument<Number>("page")?.toInt() ?: -1
                Thread {
                    val reply = PdfViewerBridge.pageLinks(token, page)
                    main.post { result.success(reply) }
                }.start()
            }

            "pdfSaveAnnotated" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                val destUri = call.argument<String>("destUri") ?: ""
                @Suppress("UNCHECKED_CAST")
                val strokes = (call.argument<List<*>>("strokes") ?: emptyList<Any>())
                    .filterIsInstance<Map<String, Any?>>()
                @Suppress("UNCHECKED_CAST")
                val highlights = (call.argument<List<*>>("highlights") ?: emptyList<Any>())
                    .filterIsInstance<Map<String, Any?>>()
                Thread {
                    val reply = PdfViewerBridge.saveAnnotated(
                        applicationContext, token, destUri, strokes, highlights,
                    )
                    main.post { result.success(reply) }
                }.start()
            }

            "pdfRenderPage" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                val page = call.argument<Number>("page")?.toInt() ?: -1
                val width = call.argument<Number>("width")?.toInt() ?: 1080
                Thread {
                    val reply = PdfViewerBridge.renderPage(token, page, width)
                    main.post { result.success(reply) }
                }.start()
            }

            "pdfClose" -> {
                val token = call.argument<Number>("token")?.toLong() ?: 0L
                Thread {
                    val reply = PdfViewerBridge.close(token)
                    main.post { result.success(reply) }
                }.start()
            }

            "downloadStorage" -> result.success(DownloadEngine.storage(applicationContext))

            "downloadStatus" -> result.success(
                mapOf(
                    "ok" to true,
                    "jobs" to DownloadEngine.snapshot(call.argument<String>("profileId")),
                )
            )

            "downloadPause" -> result.success(mapOf("ok" to DownloadEngine.pause(call.argument<Number>("id")?.toLong() ?: -1L)))

            "downloadResume" -> result.success(
                mapOf("ok" to DownloadEngine.resume(applicationContext, call.argument<Number>("id")?.toLong() ?: -1L))
            )

            "downloadCancel" -> result.success(
                mapOf("ok" to DownloadEngine.cancel(call.argument<Number>("id")?.toLong() ?: -1L))
            )

            // Dart acknowledges a finished job it has copied into its library (or a
            // failed job it has dismissed) so native can evict it at once instead of relying on
            // time/cap heuristics. The id is accepted as a string or a number (snapshot ids are
            // numeric) and passed to DownloadEngine.ack as a string.
            // VirusTotal quarantine consent: release exports the held
            // staging file to the save folder; discard deletes it unsaved.
            "downloadQuarantineRelease" -> result.success(
                mapOf(
                    "ok" to DownloadEngine.releaseQuarantine(
                        applicationContext,
                        call.argument<Number>("id")?.toLong() ?: -1L
                    )
                )
            )

            "downloadQuarantineDiscard" -> result.success(
                mapOf(
                    "ok" to DownloadEngine.discardQuarantine(
                        call.argument<Number>("id")?.toLong() ?: -1L
                    )
                )
            )

            "downloadAck" -> {
                val id = call.argument<Any>("id")?.toString()
                if (id.isNullOrEmpty()) {
                    result.success(mapOf("ok" to false, "reason" to "missing_id"))
                } else {
                    DownloadEngine.ack(id)
                    result.success(mapOf("ok" to true))
                }
            }

            "pickDestination" -> {
                // mode "tree" = folder (SAF), "create" = single file with suggested name,
                // "open" = pick one existing file (bookmark import).
                // One picker at a time: a second call is answered busy at once instead of
                // overwriting (and hanging) the first call's result.
                if (pendingPickResult != null) {
                    result.success(mapOf("ok" to false, "reason" to "busy"))
                    return
                }
                pendingPickResult = result
                val mode = call.argument<String>("mode")
                pendingPickModeHolder = mode
                val mime = call.argument<String>("mimeType")
                // Tree/create request persistable read+write grants: without
                // these flags the result grant cannot be persisted in
                // onActivityResult, and a saved download's URI stops working
                // after a restart. "open" (import) requests read only — no
                // write, nothing persistable — because import never writes.
                val persistable = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                val intent = if (mode == "create") {
                    Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        addFlags(persistable)
                        type = mime ?: "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("suggestedName") ?: "download")
                    }
                } else if (mode == "open") {
                    Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        type = mime ?: "*/*"
                        if (mime == null) putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/html", "text/plain"))
                    }
                } else {
                    Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                }
                ExternalLaunch.begin() // The file picker is outside the app
                try {
                    startActivityForResult(intent, REQ_PICK_DESTINATION)
                } catch (_: Exception) {
                    ExternalLaunch.cancelOne()
                    pendingPickResult = null
                    pendingPickModeHolder = null
                    result.success(mapOf("ok" to false, "reason" to "no_picker"))
                }
            }

            "readTextFromUri" -> {
                // Small user files only (bookmark import). Read off the main thread, capped at 5 MB without OOM.
                val uriString = call.argument<String>("uri") ?: ""
                Thread {
                    val res = runCatching {
                        val uri = android.net.Uri.parse(uriString)
                        check(isGrantedTextUri(uri, write = false)) { "not_granted" }
                        contentResolver.openInputStream(uri)?.use { input ->
                            val maxBytes = 5 * 1024 * 1024
                            val out = java.io.ByteArrayOutputStream()
                            val buf = ByteArray(16 * 1024)
                            var total = 0
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                total += n
                                check(total <= maxBytes) { "too_large" }
                                out.write(buf, 0, n)
                            }
                            String(out.toByteArray(), Charsets.UTF_8)
                        } ?: error("no_stream")
                    }
                    main.post {
                        result.success(
                            res.fold(
                                onSuccess = { mapOf("ok" to true, "text" to it) },
                                onFailure = { mapOf("ok" to false, "reason" to (it.message ?: "read_failed")) }
                            )
                        )
                    }
                }.start()
            }

            "setHomeWallpaper" -> {
                // Theme lite: copy the picked image into app-private
                // storage so Home never depends on the SAF grant surviving.
                // Capped at 8 MB and bounds-checked as a real image; the
                // source URI is never logged or stored.
                val uriString = call.argument<String>("uri") ?: ""
                Thread {
                    val res = runCatching {
                        val uri = android.net.Uri.parse(uriString)
                        val type = contentResolver.getType(uri) ?: ""
                        check(type.startsWith("image/")) { "not_image" }
                        val bytes = contentResolver.openInputStream(uri)?.use { input ->
                            val maxBytes = 8 * 1024 * 1024
                            val out = java.io.ByteArrayOutputStream()
                            val buf = ByteArray(16 * 1024)
                            var total = 0
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                total += n
                                check(total <= maxBytes) { "too_large" }
                                out.write(buf, 0, n)
                            }
                            out.toByteArray()
                        } ?: error("no_stream")
                        val opts = android.graphics.BitmapFactory.Options().apply {
                            inJustDecodeBounds = true
                        }
                        android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                        check(opts.outWidth > 0 && opts.outHeight > 0) { "not_image" }
                        val dest = java.io.File(filesDir, "home_wallpaper.img")
                        val tmp = java.io.File(filesDir, "home_wallpaper.tmp")
                        tmp.writeBytes(bytes)
                        check(tmp.renameTo(dest) || run {
                            dest.writeBytes(bytes); tmp.delete(); true
                        }) { "save_failed" }
                        dest.absolutePath
                    }
                    main.post {
                        result.success(
                            res.fold(
                                onSuccess = { mapOf("ok" to true, "path" to it) },
                                onFailure = {
                                    mapOf("ok" to false, "reason" to (it.message ?: "read_failed"))
                                },
                            ),
                        )
                    }
                }.start()
            }

            "clearHomeWallpaper" -> {
                Thread {
                    runCatching {
                        java.io.File(filesDir, "home_wallpaper.img").delete()
                        java.io.File(filesDir, "home_wallpaper.tmp").delete()
                    }
                    main.post { result.success(mapOf("ok" to true)) }
                }.start()
            }

            "writeTextToUri" -> {
                val uriString = call.argument<String>("uri") ?: ""
                val text = call.argument<String>("text") ?: ""
                Thread {
                    val ok = runCatching {
                        val uri = android.net.Uri.parse(uriString)
                        check(isGrantedTextUri(uri, write = true)) { "not_granted" }
                        contentResolver.openOutputStream(uri, "wt")?.use { it.write(text.toByteArray(Charsets.UTF_8)) }
                            ?: error("no_stream")
                    }.isSuccess
                    main.post { result.success(mapOf("ok" to ok, "reason" to if (ok) "" else "write_failed")) }
                }.start()
            }

            "bip39Generate" -> result.success(mapOf("ok" to true, "words" to Bip39.generate(applicationContext)))

            "bip39Validate" -> {
                val words = call.argument<List<String>>("words") ?: emptyList()
                result.success(mapOf("ok" to true, "valid" to Bip39.isValid(applicationContext, words)))
            }

            // Creating/joining must never silently overwrite an existing chain. Dart
            // confirms with the user first and then passes replace=true; without it an existing
            // phrase is refused with reason "chain_exists". A corrupt store is refused too
            // (reason "corrupt_secure_store") rather than overwritten or thrown out of the handler.
            "syncCreateChain" -> {
                val existing = runCatching { SecureStore.get(applicationContext, "sync_mnemonic") }
                when {
                    existing.isFailure ->
                        result.success(mapOf("ok" to false, "reason" to "corrupt_secure_store"))
                    existing.getOrNull() != null && call.argument<Boolean>("replace") != true ->
                        result.success(mapOf("ok" to false, "reason" to "chain_exists"))
                    else -> {
                        val words = Bip39.generate(applicationContext)
                        val stored = runCatching {
                            SecureStore.put(applicationContext, "sync_mnemonic", words.joinToString(" "))
                        }.getOrDefault(false)
                        // On a failed store the words are not returned: the user must not write
                        // down a phrase that was never saved.
                        if (stored) result.success(mapOf("ok" to true, "words" to words))
                        else result.success(mapOf("ok" to false, "reason" to "store_failed"))
                    }
                }
            }

            "syncJoinChain" -> {
                val words = (call.argument<String>("phrase") ?: "").trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
                if (!Bip39.isValid(applicationContext, words)) {
                    result.success(mapOf("ok" to false, "reason" to "invalid_phrase"))
                } else {
                    val existing = runCatching { SecureStore.get(applicationContext, "sync_mnemonic") }
                    when {
                        existing.isFailure ->
                            result.success(mapOf("ok" to false, "reason" to "corrupt_secure_store"))
                        existing.getOrNull() != null && call.argument<Boolean>("replace") != true ->
                            result.success(mapOf("ok" to false, "reason" to "chain_exists"))
                        else -> {
                            val stored = runCatching {
                                SecureStore.put(applicationContext, "sync_mnemonic", words.joinToString(" "))
                            }.getOrDefault(false)
                            if (stored) result.success(mapOf("ok" to true))
                            else result.success(mapOf("ok" to false, "reason" to "store_failed"))
                        }
                    }
                }
            }

            "syncStatus" -> {
                val existing = runCatching { SecureStore.get(applicationContext, "sync_mnemonic") }
                if (existing.isFailure) {
                    result.success(mapOf("ok" to false, "reason" to "corrupt_secure_store"))
                } else {
                    result.success(mapOf("ok" to true, "active" to (existing.getOrNull() != null)))
                }
            }

            "syncNow" -> {
                // Same-Wi-Fi sync is a direct LAN fetcher; while Tor is active it would
                // reveal LAN presence/timing outside Tor. Refuse; Dart surfaces the reason.
                if (TorRouteExtension.isTorActive()) {
                    result.success(mapOf("ok" to false, "reason" to "tor_active"))
                    return
                }
                // One same-Wi-Fi round. Dart passes the payload JSON; the phrase never leaves native code.
                val stored = runCatching { SecureStore.get(applicationContext, "sync_mnemonic") }
                val phrase = stored.getOrNull()
                if (stored.isFailure) {
                    result.success(mapOf("ok" to false, "reason" to "corrupt_secure_store"))
                } else if (phrase == null) {
                    result.success(mapOf("ok" to false, "reason" to "no_chain"))
                } else {
                    val payload = call.argument<String>("payload") ?: ""
                    val seconds = call.argument<Int>("seconds") ?: 12
                    if (payload.isEmpty() || payload.length > 4 * 1024 * 1024) {
                        result.success(mapOf("ok" to false, "reason" to "bad_payload"))
                    } else {
                        SyncTransport(applicationContext, phrase).run(seconds, payload) { r -> result.success(r) }
                    }
                }
            }

            "syncLeave" -> {
                val ok = runCatching {
                    SecureStore.delete(applicationContext, "sync_mnemonic")
                }.getOrDefault(false)
                result.success(mapOf("ok" to ok, "reason" to if (ok) "" else "store_failed"))
            }

            "clearContainer" -> {
                // Deletes one container's cookies, cache and site storage
                // (slot 0 to 4) in the active profile only.
                GeckoEngine.clearContainer(
                    applicationContext,
                    call.argument<Int>("slot") ?: -1,
                    call.argument<String>("profileId"),
                ) { errors ->
                    result.success(mapOf("ok" to errors.isEmpty(), "errors" to errors))
                }
            }

            "clearProfileData" -> {
                // Wipes a deleted profile's website data (its Gecko
                // contexts). Downloaded files are not touched.
                GeckoEngine.clearProfileData(
                    applicationContext,
                    call.argument<String>("profileId") ?: "",
                ) { errors ->
                    result.success(mapOf("ok" to errors.isEmpty(), "errors" to errors))
                }
            }

            "clearBrowsingData" -> {
                BurnManager.clearSelected(
                    applicationContext,
                    cookies = call.argument<Boolean>("cookies") ?: false,
                    cache = call.argument<Boolean>("cache") ?: false,
                    siteData = call.argument<Boolean>("siteData") ?: false
                ) { errors -> result.success(mapOf("ok" to errors.isEmpty(), "errors" to errors)) }
            }

            else -> result.notImplemented()
        }
    }

    /** Last shield level pushed from Dart. A change reloads the lists so Standard takes effect now. */
    private var lastShieldLevel: String? = null

    private fun applyNativeConfig(call: MethodCall) {
        val editor = getSharedPreferences(BurnManager.PREFS, Context.MODE_PRIVATE).edit()
        call.argument<Boolean>("burnOnExit")?.let { editor.putBoolean(BurnManager.KEY_BURN_ON_EXIT, it) }
        // The delay before a background wipe. 0 is Immediately. Only the three offered values are kept.
        call.argument<Number>("burnOnExitDelayMs")?.toLong()?.let { ms ->
            val allowed = listOf(0L, 60_000L, 300_000L)
            editor.putLong(BurnManager.KEY_BURN_DELAY_MS, if (ms in allowed) ms else BurnManager.DEFAULT_BURN_DELAY_MS)
        }
        call.argument<String>("cookieBlocking")?.let { editor.putString("cookie_blocking", it) }
        call.argument<String>("shieldLevel")?.let { editor.putString("shield_level", it) }
        call.argument<String>("httpsMode")?.let {
            editor.putString("https_mode", it)
            OxideNativeFlags.httpsMode = it
        }
        call.argument<Boolean>("stripTrackingParams")?.let { OxideNativeFlags.stripTracking = it }
        // Disk Cache for Standard Tabs: persisted (read back when the Gecko
        // runtime is created) and applied live; turning it off clears the
        // saved disk cache. Private/Tor never use it either way.
        call.argument<Boolean>("standardDiskCache")?.let { on ->
            editor.putBoolean("standard_disk_cache", on)
            GeckoEngine.setStandardDiskCache(on)
        }
        call.argument<Boolean>("cnameCloaking")?.let { OxideNativeFlags.cnameCloaking = it }
        call.argument<Boolean>("encryptedDns")?.let { OxideNativeFlags.encryptedDns = it }
        call.argument<Boolean>("strictDns")?.let { OxideNativeFlags.strictDns = it }
        // Location Permission Mode. blockAll and mock refuse geolocation before any prompt.
        call.argument<String>("locationMode")?.let { OxideNativeFlags.locationMode = it }
        // Container auto-assign rules, host to slot.
        call.argument<String>("containerRules")?.let { ContainerRoutes.load(it) }
        // Desktop Site (Default) for new tabs.
        call.argument<Boolean>("desktopDefault")?.let { OxideNativeFlags.desktopDefault = it }
        // Background Play: apply to live sessions at once; turning it off
        // ends any background-audio service immediately.
        call.argument<Boolean>("backgroundPlay")?.let { on ->
            OxideNativeFlags.backgroundPlay = on
            TabManager.applyBackgroundPlay(on)
            if (!on) {
                PlaybackService.stop(applicationContext)
                MediaPlayback.noteBackgroundPlayTurnedOff()
            }
        }
        call.argument<String>("dnsProviderUri")?.let { uri ->
            // The TRR provider is a native fetcher endpoint; never accept cleartext
            // or credentialed URIs for it (CnameResolver already enforces https on its side).
            val parsed = runCatching { android.net.Uri.parse(uri.trim()) }.getOrNull()
            if (parsed != null && parsed.scheme.equals("https", ignoreCase = true) &&
                !parsed.host.isNullOrEmpty() && parsed.userInfo.isNullOrEmpty()
            ) {
                OxideNativeFlags.dnsProviderUri = uri.trim()
            } else {
                DebugLog.add("dns", "rejected non-https dnsProviderUri", persist = false)
            }
        }
        GeckoEngine.applyDns()
        call.argument<Boolean>("bounceTracking")?.let { OxideNativeFlags.bounceTracking = it }
        // Block Local Network Access, for web pages (Gecko LNA). Native sync is not affected.
        call.argument<Boolean>("blockLocalNetwork")?.let { GeckoEngine.setBlockLocalNetwork(it) }
        // Surface (in the debug log; the status payload already carries
        // configPending/restartRequired for Dart) settings Tor has not taken yet.
        call.argument<Int>("torCircuitDirtiness")?.let { seconds ->
            torManager.setCircuitDirtiness(seconds) { applied ->
                if (!applied) DebugLog.add("tor", "circuit dirtiness not applied yet (configPending)", persist = false)
            }
        }
        call.argument<List<String>>("torBridges")?.let { lines ->
            torManager.setBridges(lines) { restartRequired ->
                if (restartRequired) DebugLog.add("tor", "bridge change needs a Tor restart", persist = false)
            }
        }
        call.argument<String>("sitePolicy")?.let { SitePolicy.save(applicationContext, it) }
        call.argument<List<String>>("filterFiles")?.let { files ->
            // Enabled lists changed: reload so the toggle takes effect now.
            if (FilterDownloader.setEnabled(applicationContext, files)) {
                shieldEngine.reloadAsync(applicationContext) { }
            }
        }
        // Daily auto-update opt-out + the exact download set for the worker.
        call.argument<Boolean>("filterAutoUpdate")?.let { on ->
            FilterDownloader.setAutoUpdate(applicationContext, on)
            FilterUpdateWorker.schedule(applicationContext, on)
        }
        // Play update notifications opt-out + in-app language for the
        // background worker's notification text.
        PlayUpdateManager.configure(
            applicationContext,
            call.argument<Boolean>("updateReminderEnabled"),
            call.argument<String>("appLanguage"),
        )
        call.argument<List<Map<String, Any?>>>("filterDownloadItems")?.let { raw ->
            val items = raw.mapNotNull { m ->
                val url = m["url"] as? String
                val file = m["file"] as? String
                if (url == null || file == null) null else Pair(url, file)
            }
            FilterDownloader.setDownloadItems(applicationContext, items)
        }
        call.argument<Boolean>("shieldStandDownWithUblock")?.let {
            OxideNativeFlags.shieldStandDownWithUblock = it
            // Free/reload the Shield engine to match the new stand-down.
            shieldEngine.onStandDownChanged()
        }
        call.argument<String>("customRules")?.let { rules ->
            // Custom rules changed: save and reload so they take effect now.
            if (FilterDownloader.setCustomRules(applicationContext, rules)) {
                shieldEngine.reloadAsync(applicationContext) { }
            }
        }
        call.argument<String>("webrtcPolicy")?.let { editor.putString("webrtc_policy", it) }
        call.argument<Boolean>("stripTrackingParams")?.let { editor.putBoolean("strip_tracking_params", it) }
        call.argument<Boolean>("blockAppDeepLinks")?.let { OxideNativeFlags.blockDeepLinks = it }
        editor.apply()

        val levelChanged = call.argument<String>("shieldLevel")?.let { lvl ->
            val changed = lvl != lastShieldLevel
            lastShieldLevel = lvl
            changed
        } ?: false
        if (levelChanged) shieldEngine.reloadAsync(applicationContext) { }

        // Cookie policy ("Block All Cookies" and third-party blocking) is sent by Dart to the shield (setCookieMode).
        // Only a call that carries shieldLevel may change it: a partial config (for example the
        // burn-delay update) must not silently re-enable a disabled shield.
        call.argument<String>("shieldLevel")?.let { shieldEngine.enabled = it != "disabled" }
    }

    /**
     * Leaving the app (Home or switching apps) while a standard tab's video
     * plays: no picture-in-picture. Background Play continues it as audio
     * with the media notification / lock-screen controls instead of the
     * video simply pausing.
     */
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (MediaPlayback.canBackgroundPlay()) {
            PlaybackService.start(applicationContext)
        }
    }

    override fun onStop() {
        super.onStop()
        BootLogger.log("main", "onStop changing=$isChangingConfigurations") // BOOT_DEBUG
        // Background Play: screen lock or switching apps while a standard
        // tab's video plays keeps it as audio with notification/lock-screen
        // controls.
        if (!isChangingConfigurations && MediaPlayback.canBackgroundPlay()) {
            PlaybackService.start(applicationContext)
        }
        // No wipe here. The app records when it went to the background and wipes after the
        // chosen delay (Immediately, 1 min or 5 min). Returning to the app cancels the wipe. Rotation never wipes.
        if (!isChangingConfigurations) scheduleBurnOnExit()
        if (!isChangingConfigurations) applyPendingAppIcon()
    }

    /**
     * Finishes an app-icon switch once the app is in the background:
     * disables every alias except the picked one. Running this while
     * foregrounded closed the app (the disabled alias roots the task),
     * so it only ever runs from onStop. A short delay lets the launcher
     * settle after the Home transition before its entry changes.
     */
    private fun applyPendingAppIcon() {
        val variant = pendingAppIcon() ?: return
        main.postDelayed({
            // Only while still backgrounded: if the user came straight
            // back, the next onStop retries instead of closing the task.
            if (isFinishing || isDestroyed) return@postDelayed
            val am = getSystemService(android.app.ActivityManager::class.java)
            val foreground = am?.runningAppProcesses?.any {
                it.pid == android.os.Process.myPid() &&
                    it.importance <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
            } ?: false
            if (foreground) return@postDelayed
            setAliasEnabled(APP_ICON_ALIASES.getValue(variant), true)
            for ((name, alias) in APP_ICON_ALIASES) {
                if (name != variant) setAliasEnabled(alias, false)
            }
            getSharedPreferences("app_icon", MODE_PRIVATE).edit()
                .remove("pending_variant").apply()
            BootLogger.log("main", "app icon applied: $variant")
        }, 600)
    }

    /** Audit fix: how often a deferred burn-on-exit checks whether the external screen has closed. */
    private val BURN_RECHECK_MS = 5_000L

    /**
     * Longest an external screen may defer the burn past its due time. A picker/share/Custom Tab
     * left to the launcher never resumes Oxide, so without a bound the wipe would defer forever;
     * after this grace period the burn runs anyway.
     */
    private val BURN_EXTERNAL_GRACE_MS = 600_000L

    /** A delayed wipe that waits while an external screen is open. */
    private fun scheduleBurnOnExit() {
        if (!BurnManager.burnOnExitEnabled(this)) return
        cancelBurnOnExit()
        backgroundedAtMs = android.os.SystemClock.elapsedRealtime()
        val delay = BurnManager.burnDelayMs(this)
        // Audit fix: while an external screen (picker, share, Custom Tab, print) is open, the wipe is not run
        // but checked again every 5 s. Dropping it here would lose the wipe if the app stays in the background
        // after that screen closes, because onStop would not schedule it again.
        val dueAtMs = backgroundedAtMs + delay
        val task = object : Runnable {
            private var deferralLogged = false
            override fun run() {
                val externalGraceOver = ExternalLaunch.active &&
                    android.os.SystemClock.elapsedRealtime() - dueAtMs > BURN_EXTERNAL_GRACE_MS
                if (externalGraceOver) {
                    BootLogger.log("main", "burn on exit: external screen grace over, burning anyway")
                    ExternalLaunch.endAll()
                }
                if (ExternalLaunch.active) {
                    if (!deferralLogged) {
                        deferralLogged = true
                        BootLogger.log("main", "burn on exit deferred: external screen open")
                    }
                    burnOnExitRunnable = this
                    main.postDelayed(this, BURN_RECHECK_MS)
                    return
                }
                burnOnExitRunnable = null
                BootLogger.log("main", "burn on exit after ${android.os.SystemClock.elapsedRealtime() - backgroundedAtMs} ms")
                // Clears run off the main thread. The legacy part is on a worker; the GeckoView part posts itself.
                BurnManager.wipeWebData(applicationContext)
            }
        }
        burnOnExitRunnable = task
        main.postDelayed(task, delay)
    }

    private fun cancelBurnOnExit() {
        burnOnExitRunnable?.let { main.removeCallbacks(it) }
        burnOnExitRunnable = null
    }

    // Startup watchdog: resumed with no Dart first frame after
    // BOOT_WATCHDOG_MS means a dead Flutter surface (black screen).
    // recovery UI only. The earlier builds watchdog auto-restarted through
    // the trampoline+killProcess path, which is itself suspect on the
    // owner's Vivo/Android 17 and could loop splash -> kill -> splash;
    // the user now always lands on a screen with a working Restart
    // button (user-tapped, foreground) instead.
    private var bootFirstFrameReady: Boolean
        get() = dartFirstFrameInProcess
        set(value) { dartFirstFrameInProcess = value }
    private var bootResumed = false
    private val bootWatchdogRunnable = Runnable { bootWatchdogFired() }

    private fun bootWatchdogStart() {
        if (bootFirstFrameReady) return
        main.removeCallbacks(bootWatchdogRunnable)
        main.postDelayed(bootWatchdogRunnable, BOOT_WATCHDOG_MS)
    }

    private fun bootWatchdogCancel() = main.removeCallbacks(bootWatchdogRunnable)

    private fun bootWatchdogFired() {
        if (!bootResumed || bootFirstFrameReady || isFinishing || isDestroyed) return
        BootLogger.logSync("watchdog", "[WATCHDOG] no first frame after ${BOOT_WATCHDOG_MS}ms; showing recovery screen")
        showStartupRecoveryScreen()
    }

    /** Native last-resort screen: never leave the user on plain black. */
    private fun showStartupRecoveryScreen() {
        try {
            val density = resources.displayMetrics.density
            fun dp(v: Int) = (v * density).toInt()
            val layout = android.widget.LinearLayout(this).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                gravity = android.view.Gravity.CENTER
                setBackgroundResource(R.drawable.launch_background)
                setPadding(dp(32), dp(32), dp(32), dp(32))
            }
            layout.addView(android.widget.TextView(this).apply {
                text = "Oxide Browser"
                textSize = 24f
                setTextColor(0xFFFFFFFF.toInt())
                gravity = android.view.Gravity.CENTER
            })
            layout.addView(android.widget.TextView(this).apply {
                text = "Oxide didn't finish starting. Restarting usually fixes this."
                textSize = 15f
                setTextColor(0xFFCCCCCC.toInt())
                gravity = android.view.Gravity.CENTER
                setPadding(0, dp(16), 0, dp(24))
            })
            layout.addView(android.widget.Button(this).apply {
                text = "Restart Oxide"
                setOnClickListener {
                    // The one remaining cold-process restart: user-tapped
                    // from a resumed foreground activity, so neither
                    // background-activity-launch rules nor a dying-task
                    // race apply the way they did to the automatic
                    // onCreate trampoline removed in v41.
                    BootLogger.logSync("watchdog", "recovery Restart tapped; cold restart via trampoline")
                    val trampoline = Intent(this@MainActivity, RestartActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                    }
                    try { startActivity(trampoline) } catch (_: Throwable) {}
                    finish()
                    android.os.Process.killProcess(android.os.Process.myPid())
                }
            })
            setContentView(layout)
        } catch (_: Throwable) {
            // Window background already shows the splash drawable.
        }
    }

    private fun bootFirstFrame() {
        bootFirstFrameReady = true
        bootWatchdogCancel()
        // v40 startup simplification: nothing heavy on the first-frame
        // path. Shield loads 15 s later (requests before then use the
        // previous snapshot, as before); GeckoRuntime is created on
        // demand by the first navigation instead of pre-warmed, so a
        // cold second launch only has to paint Flutter Home.
        main.postDelayed({ scheduleShieldLoad() }, 15_000)
    }

    private fun setFlagSecure(enable: Boolean) {
        if (enable) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }
}
