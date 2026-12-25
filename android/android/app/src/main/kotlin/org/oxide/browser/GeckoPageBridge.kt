package org.oxide.browser

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.platform.PlatformViewRegistry

/**
 * Connects GeckoView pages to Flutter (phase). The only page bridge since the WebView removal.
 *
 * Add-on rule (decided by the owner): add-ons are off by default in onion (Tor) tabs.
 * Built in phase (AddonManager: add-ons are never allowed in private browsing).
 */
object GeckoPageBridge {
    const val VIEW_TYPE = "org.oxide.browser/gecko_view"
    const val METHOD_CHANNEL = "org.oxide.browser/gecko"
    const val EVENT_CHANNEL = "org.oxide.browser/gecko_events"

    private var sink: EventChannel.EventSink? = null
    /** The primary GeckoView. Flutter creates it once for the page area. */
    private var surface: GeckoSurface? = null
    /** The split-view secondary GeckoView, created only while split view is on screen. */
    private var secondarySurface: GeckoSurface? = null

    /** The shared view, for the diagnostic snapshot only. */
    internal fun surfaceForDiagnostics(): GeckoSurface? = surface
    private var appContext: Context? = null

    /** The MainActivity instance that owns this bridge. Set by install. */
    @Volatile private var currentOwnerId: String? = null

    /** Auto-hide bottom bar heights in device pixels, set by Dart. 0 when auto-hide is off. */
    private var dynamicToolbarMaxPx = 0
    private var dynamicToolbarClipPx = 0

    /**
     * Events that belong to no single tab (site icons). Sent on the same event channel with an
     * empty tabId. A caller that can name the tab (shield blocked events) passes
     * tabId/tabKind in [event] and they are preserved, so Dart can attribute the event exactly
     * instead of matching by host.
     */
    fun emitGlobal(event: Map<String, Any?>) {
        val payload = if ((event["tabId"] as? String).isNullOrEmpty()) {
            event + mapOf("tabId" to "")
        } else {
            event
        }
        // Shield decisions arrive on the extension thread. Flutter needs the event on the main thread.
        main.post { sink?.success(payload) }
    }

    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    fun install(ownerId: String, messenger: BinaryMessenger, registry: PlatformViewRegistry, context: Context) {
        currentOwnerId = ownerId
        BootLogger.log("bridge", "install owner=${ownerId.take(8)}") // BOOT_DEBUG
        // TabManager disposes the old pages and sends events to the sink.
        TabManager.init(context.applicationContext) { payload -> sink?.success(payload) }
        TabManager.showOnSurface = { page -> surface?.show(page, focused = true) }
        TabManager.showOnSecondarySurface = { page -> secondarySurface?.show(page, focused = false) }
        surface?.disposeForActivityDestroy()
        surface = null
        secondarySurface?.disposeForActivityDestroy()
        secondarySurface = null
        appContext = context.applicationContext
        registry.registerViewFactory(VIEW_TYPE, Factory())
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result -> handle(call, result) }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
    }

    /** An activity came back to the front. Only the owner may rebind; anything else is logged and ignored. */
    fun onActivityResume(ownerId: String) {
        BootLogger.log("bridge", "onActivityResume owner=${ownerId == currentOwnerId}") // BOOT_DEBUG
        if (ownerId != currentOwnerId) {
            DebugLog.add("surface", "[surface] resume from a non-owner ignored", persist = false)
            return
        }
        rebindOnResume()
    }

    /** An activity is being destroyed. A stale instance (not the owner) is ignored, so it cannot blank a newer view. */
    fun onActivityDestroy(ownerId: String) {
        // BOOT_DEBUG: a stale instance (not the owner) is ignored, and the log says so.
        BootLogger.log("bridge", "onActivityDestroy owner=${ownerId == currentOwnerId} ignoredStale=${ownerId != currentOwnerId}")
        if (ownerId != currentOwnerId) {
            DebugLog.add("surface", "[surface] ignored stale destroy", persist = true)
            return
        }
        currentOwnerId = null
        DebugLog.add("surface", "[surface] owner destroyed", persist = true)
        surface?.disposeForActivityDestroy()
        surface = null
        secondarySurface?.disposeForActivityDestroy()
        secondarySurface = null
    }

    /**
     * Re-shows the active page after resume. Guarded: with no surface or a
     * disposed surface, nothing is changed (the platform view is created
     * again by Flutter when it lays out). A live surface with no page
     * bound still rebinds the active tab instead of staying black.
     *
     * The same-page case must go through [GeckoSurface.resume], not
     * show()+invalidate(): show() early-returns for the bound page and
     * invalidate() cannot recreate the compositor surface Android
     * destroyed while the app was backgrounded (resume black screen).
     */
    private fun rebindOnResume() {
        val s = surface
        if (s == null || s.isDisposed) {
            DebugLog.add("surface", "[surface] resume: no surface, rebind skipped", persist = false)
            BootLogger.log("bridge", "rebindOnResume skipped surface=${s != null}") // BOOT_DEBUG
            return
        }
        val id = TabManager.activeTabId() ?: return
        val page = TabManager.activate(id) ?: return
        BootLogger.log("bridge", "rebindOnResume page shown") // BOOT_DEBUG
        if (s.current === page) s.resume(focused = true) else s.show(page, focused = true)
        // Split view: the secondary pane rebinds the same way, unfocused.
        val secondary = secondarySurface
        val secondaryId = TabManager.secondaryTabId()
        if (secondary != null && !secondary.isDisposed && secondaryId != null) {
            TabManager.activateSecondary(secondaryId)?.let {
                if (secondary.current === it) secondary.resume(focused = false)
                else secondary.show(it, focused = false)
            }
        }
    }

    /**
     * Auto-hide bottom bar. GeckoView keeps its layout while the bar slides, so the page does not
     * reflow during a scroll. Stored, so a view created later gets the same values.
     */
    fun setDynamicToolbar(maxHeightPx: Int, bottomClipPx: Int) {
        dynamicToolbarMaxPx = maxHeightPx.coerceIn(0, 8192)
        // GeckoView sign convention: clip is 0 with the dock shown and
        // negative by the hidden amount (fully hidden = -maxHeight),
        // which drops fixed bottom elements to the real screen bottom.
        // Clamping to >= 0 here (the old code) pinned YouTube's bottom
        // bar a dock-height above the bottom even with the dock hidden.
        dynamicToolbarClipPx = bottomClipPx.coerceIn(-dynamicToolbarMaxPx, 0)
        applyDynamicToolbar()
    }

    private fun applyDynamicToolbar() {
        // Both panes sit above the same bottom bar, so both get the clipping.
        for (s in listOf(surface, secondarySurface)) {
            val view = s?.takeUnless { it.isDisposed }?.view ?: continue
            // Order matters: setDynamicToolbarMaxHeight resets the
            // vertical clipping to 0 inside GeckoView, so the clip
            // must be (re)applied after it, every time.
            view.setDynamicToolbarMaxHeight(dynamicToolbarMaxPx)
            view.setVerticalClipping(dynamicToolbarClipPx)
        }
    }

    /**
     * Completes [result] exactly once: with the operation's value, or with [timeoutValue] after
     * [timeoutMs] if the Gecko session died mid-operation and never called back.
     */
    private fun onceResult(
        result: MethodChannel.Result,
        timeoutMs: Long,
        timeoutValue: Any?,
    ): (Any?) -> Unit {
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        main.postDelayed({
            if (done.compareAndSet(false, true)) result.success(timeoutValue)
        }, timeoutMs)
        return { value ->
            if (done.compareAndSet(false, true)) {
                main.post { result.success(value) }
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val tabId = call.argument<String>("tabId") ?: ""
        val page = TabManager.pageFor(tabId)
        when (call.method) {
            // A tab's page is created once (idempotent). TabManager owns every page.
            "openTab", "newTab" -> {
                if (tabId.isEmpty()) return result.error("bad_args", "no tabId", null)
                if (TabManager.exists(tabId)) return result.success(false)
                val isTor = call.argument<Boolean>("tor") == true
                val isPrivate = call.argument<Boolean>("private") == true
                val slot = call.argument<Number>("containerSlot")?.toInt() ?: -1
                val profileId = call.argument<String>("profileId")
                    ?.takeIf { it.isNotEmpty() && it != "default" }
                val created = TabManager.open(
                    tabId,
                    TabManager.kindOf(isTor, isPrivate),
                    call.argument<String>("url"),
                    if (isTor || isPrivate) {
                        null
                    } else {
                        GeckoEngine.profileContextId(
                            profileId,
                            slot.takeIf { it >= 0 },
                        )
                    },
                    call.argument<Boolean>("routable") == true,
                    slot = if (isTor || isPrivate) null else slot.takeIf { it >= 0 },
                    profileId = if (isTor || isPrivate) null else profileId,
                )
                if (!created) return result.error("no_context", "engine not ready", null)
                result.success(true)
            }
            // Shows the tab in the one shared view by swapping its session. TabManager recreates the page if it was closed.
            // The reply says what happened. "shown": the page is on the view. "pending": there is no view
            // on screen yet; the shown page attaches when the view is created. Failures are errors: "no_tab" (the tab
            // is not open yet) and "no_page" (the page could not be created). A "no_page" also sends an error event,
            // so the tab shows its card with Retry instead of an old page.
            "activate", "showTab" -> {
                if (!TabManager.exists(tabId)) return result.error("no_tab", "tab is not open", null)
                // Split view: pane=secondary shows the tab on the second surface and
                // leaves the primary/active pointer where it is.
                val secondary = call.argument<String>("pane") == "secondary"
                val target = (if (secondary) TabManager.activateSecondary(tabId)
                              else TabManager.activate(tabId)) ?: run {
                    TabManager.reportViewFailure(tabId)
                    return result.error("no_page", "page could not be created", null)
                }
                val s = if (secondary) secondarySurface else surface
                if (s == null || s.isDisposed) return result.success("pending")
                // Re-activating the bound page (Dart re-shows it on app
                // resume) must repaint it, not early-return in show().
                if (s.current === target) s.resume(focused = !secondary, force = true)
                else s.show(target, focused = !secondary)
                result.success("shown")
            }
            "clearSecondary" -> {
                TabManager.clearSecondary()
                result.success(null)
            }
            "load" -> {
                // TabManager records the address and creates the page if the tab was released.
                val url = call.argument<String>("url")
                if (url.isNullOrEmpty()) return result.error("bad_args", "no url", null)
                if (!TabManager.exists(tabId)) return result.error("no_tab", "tab is not open", null)
                if (!TabManager.load(tabId, url)) {
                    TabManager.reportViewFailure(tabId)
                    return result.error("no_page", "page could not be created", null)
                }
                result.success(null)
            }
            "reload" -> {
                TabManager.reload(tabId)
                result.success(null)
            }
            // Home releases the tab's page, so no old content can show under a new address.
            // One navigation trace line from Dart. The stage is a fixed name; no address is sent.
            "trace" -> {
                val stage = (call.argument<String>("stage") ?: "?").take(40)
                DebugLog.navStage(tabId, stage, persist = call.argument<Boolean>("persist") != false)
                result.success(null)
            }
            "goHome" -> {
                TabManager.goHome(tabId)
                result.success(null)
            }
            // Gesture suite: edge-swipe previews and history neighbours.
            "snapshotFor" -> result.success(page?.snapshotFor(call.argument<String>("url") ?: ""))
            "historyTargets" -> {
                val targets = page?.historyTargets()
                result.success(mapOf("back" to targets?.first, "forward" to targets?.second))
            }
            "stop" -> { page?.stop(); result.success(null) }
            "back" -> { page?.goBack(); result.success(null) }
            "forward" -> { page?.goForward(); result.success(null) }
            "find" -> {
                val query = call.argument<String>("query") ?: ""
                // Honour backwards (previous match). Absent means forward, as before.
                val backwards = call.argument<Boolean>("backwards") == true
                if (page == null) return result.success(null)
                val complete = onceResult(result, 15_000L, mapOf("count" to 0, "index" to 0))
                page.find(query, backwards) { count, index -> complete(mapOf("count" to count, "index" to index)) }
            }
            "setIdentity" -> {
                @Suppress("UNCHECKED_CAST")
                val locales = (call.argument<List<*>>("locales"))
                    ?.mapNotNull { it as? String }
                TabManager.applyIdentity(call.argument<String>("userAgent"), locales, call.argument<String>("fppOverrides"))
                result.success(null)
            }
            "setGpc" -> {
                ShieldExtension.setGpc(call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "setLiteMode" -> {
                ShieldExtension.setLiteMode(call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "clearFind" -> { page?.clearFind(); result.success(null) }
            "print" -> {
                // Honest {ok, reason}; ok only once the print dialog is shown.
                if (page == null) return result.success(mapOf("ok" to false, "reason" to "no_page"))
                val complete = onceResult(result, 60_000L, mapOf("ok" to false, "reason" to "timeout"))
                page.printPage { outcome -> complete(outcome) }
            }
            "extractReader" -> {
                if (page == null) return result.success(null)
                val complete = onceResult(result, 15_000L, null)
                page.extractReader { json -> complete(json?.let { mapOf("json" to it) }) }
            }
            "translatePage" -> {
                // Translation of the active tab. Engine defaults to offline
                // Bergamot (page text stays on the phone; packsRoot is
                // Dart's downloaded-pack directory in app cache). Dart only
                // sends engine="google" when the user opted in, in which
                // case page text is sent to Google by the extension.
                val complete = onceResult(result, 250_000L, mapOf("ok" to false, "error" to "timeout"))
                TranslateExtension.translate(
                    call.argument<String>("from") ?: "auto",
                    call.argument<String>("to") ?: "en",
                    call.argument<String>("packsRoot") ?: "",
                    call.argument<String>("engine") ?: "bergamot",
                    tabId,
                ) { outcome -> complete(outcome) }
            }
            "detectPageLanguage" -> {
                // Local detection only: lang/confidence, never page text.
                val complete = onceResult(result, 15_000L, mapOf("ok" to false, "error" to "timeout"))
                TranslateExtension.detect(tabId) { outcome -> complete(outcome) }
            }
            "restoreOriginal" -> {
                val complete = onceResult(result, 30_000L, mapOf("ok" to false, "error" to "timeout"))
                TranslateExtension.restore(tabId) { outcome -> complete(outcome) }
            }
            "probeReader" -> {
                // Automatic icon check; counts only, never article text, refused in private/Tor.
                if (page == null) return result.success(null)
                val complete = onceResult(result, 5_000L, null)
                page.probeReader { probe ->
                    complete(
                        probe?.let {
                            mapOf("ok" to it.ok, "blocks" to it.blocks, "chars" to it.chars, "url" to it.url)
                        }
                    )
                }
            }
            "snapshot" -> {
                if (page == null) return result.success(mapOf("ok" to false, "reason" to "no_view"))
                // The reply names the tab it was taken for, so Dart can refuse a mismatch.
                val complete = onceResult(
                    result, 15_000L,
                    mapOf("ok" to false, "reason" to "timeout", "tabId" to tabId),
                )
                page.snapshot { bytes ->
                    complete(
                        if (bytes == null) mapOf("ok" to false, "reason" to "not_laid_out", "tabId" to tabId)
                        else mapOf("ok" to true, "bytes" to bytes, "tabId" to tabId)
                    )
                }
            }
            "fillLogin" -> {
                // expectedOrigin is the credential's origin as Dart matched it.
                // Native refuses (sends nothing) when the page is no longer on that origin.
                // Absent (older Dart) keeps the previous page-derived behaviour.
                if (page == null) return result.success(mapOf("ok" to false, "reason" to "no_page"))
                result.success(
                    page.fillLogin(
                        call.argument<String>("user") ?: "",
                        call.argument<String>("pass") ?: "",
                        call.argument<String>("expectedOrigin"),
                    ),
                )
            }
            "fillProfile" -> {
                if (page == null) return result.success(mapOf("ok" to false, "reason" to "no_page"))
                val raw = call.argument<Map<String, Any?>>("fields") ?: emptyMap()
                val fields = raw.mapValues { it.value?.toString() ?: "" }
                result.success(page.fillProfile(fields, call.argument<String>("expectedOrigin") ?: ""))
            }
            "runPageAction" -> {
                val action = call.argument<String>("action") ?: ""
                if (page == null) return result.success(mapOf("ok" to false, "reason" to "no_view"))
                // Only the fixed names run. adds pageMetrics,
                // scrollToY (numeric arg), pageArchive, fingerprintProbe.
                if (action !in setOf(
                        "readText", "scrollTop", "scrollBottom",
                        "pageMetrics", "scrollToY", "pageArchive", "fingerprintProbe",
                        "zapStart", "zapPoll", "zapCancel", "darkenOn", "darkenOff",
                    )
                ) {
                    return result.success(mapOf("ok" to false, "reason" to "unknown_action"))
                }
                val complete = onceResult(result, 15_000L, mapOf("ok" to false, "reason" to "failed"))
                page.runPageAction(action, call.argument<Number>("arg")?.toInt()) { value ->
                    complete(
                        if (value == null) mapOf("ok" to false, "reason" to "failed")
                        else mapOf("ok" to true, "value" to value)
                    )
                }
            }
            "setPullToRefresh" -> {
                page?.setPullToRefresh(call.argument<Boolean>("enabled") != false)
                result.success(mapOf("ok" to (page != null)))
            }
            "setCookieMode" -> {
                ShieldExtension.setCookieMode(call.argument<String>("mode") ?: "third_party")
                result.success(null)
            }
            "setPageRules" -> {
                PageScripts.rules.setCode(call.argument<String>("code") ?: "")
                result.success(null)
            }
            "setPageTweaks" -> {
                PageScripts.tweaks.setCode(call.argument<String>("code") ?: "")
                result.success(null)
            }
            "currentUrl" -> {
                if (page == null) return result.success(null)
                result.success(mapOf("url" to page.currentAddress()))
            }
            "status" -> {
                if (page == null) return result.success(null)
                // lastFill (additive): the page's last fill outcome {ok, origin, reason}.
                result.success(
                    mapOf(
                        "exists" to true,
                        "isolated" to page.isolated(),
                        "lastFill" to page.lastFillResult(),
                    ),
                )
            }
            "setIconsAllowed" -> {
                IconsExtension.setAllowed(call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "certificate" -> result.success(mapOf("ok" to (page != null), "cert" to page?.certificate()))
            "savePdf" -> {
                val uri = call.argument<String>("uri")
                if (page == null || uri.isNullOrEmpty()) return result.error("bad_args", "no page or uri", null)
                val complete = onceResult(
                    result, 60_000L,
                    mapOf("ok" to false, "reason" to "save_failed"),
                )
                page.savePdf(android.net.Uri.parse(uri)) { ok ->
                    complete(mapOf("ok" to ok, "reason" to if (ok) null else "save_failed"))
                }
            }
            "fullPageScreenshot" -> {
                // Scroll-stitched JPEG to the file the user picked.
                val uri = call.argument<String>("uri")
                if (page == null || uri.isNullOrEmpty()) {
                    return result.success(mapOf("ok" to false, "reason" to "no_page"))
                }
                val complete = onceResult(
                    result, 100_000L,
                    mapOf("ok" to false, "reason" to "timeout"),
                )
                page.fullPageScreenshot(android.net.Uri.parse(uri)) { outcome ->
                    complete(outcome)
                }
            }
            "setUserscripts" -> {
                UserscriptExtension.setBundle(call.argument<String>("code") ?: "")
                result.success(null)
            }
            "takeMigrationNotice" -> {
                val ctx = appContext ?: page?.appContext ?: return result.success(false)
                result.success(EngineMigration.takeNotice(ctx))
            }
            "setTextZoom" -> {
                GeckoEngine.setTextZoom((call.argument<Number>("percent"))?.toInt() ?: 100)
                result.success(null)
            }
            "setFontInflation" -> {
                GeckoEngine.setFontInflation(call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "setJavaScript" -> {
                // Per-site JavaScript for the next document loaded in this tab.
                TabManager.setJavaScript(tabId, call.argument<Boolean>("on") ?: true)
                result.success(null)
            }

            // Auto-hide bottom bar heights (device pixels) from Dart. Zero turns the clipping off.
            "setDynamicToolbar" -> {
                setDynamicToolbar(
                    (call.argument<Number>("maxHeightPx"))?.toInt() ?: 0,
                    (call.argument<Number>("bottomClipPx"))?.toInt() ?: 0,
                )
                result.success(null)
            }

            "setDesktop" -> {
                TabManager.setDesktop(tabId, call.argument<Boolean>("on") ?: false, call.argument<Boolean>("reload") ?: true)
                result.success(null)
            }
            "close", "closeTab" -> {
                // The reply completes only after the session is disposed and
                // the private/Tor context wipe has been issued, so awaiting disposeTabNow in
                // Dart means "session dead, context retired", not merely "close accepted".
                // Reply shape is additive ({ok, errors}); older Dart ignoring it still works.
                val complete = onceResult(
                    result, 15_000L,
                    mapOf("ok" to false, "errors" to listOf("wipe_timeout")),
                )
                TabManager.close(tabId) { errors ->
                    complete(mapOf("ok" to errors.isEmpty(), "errors" to errors))
                }
            }
            else -> result.notImplemented()
        }
    }

    private class Factory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            // Creation params name the pane (split view). No pane means primary, as before.
            val params = args as? Map<*, *>
            val secondary = params?.get("pane") == "secondary"
            // The secondary pane falls back to the tab Dart created it for, in case its activate
            // call has not landed yet; TabManager's pointer is the truth once it has.
            val id = if (secondary) {
                TabManager.secondaryTabId() ?: (params?.get("tabId") as? String)
            } else {
                TabManager.activeTabId()
            }
            // One view per pane at a time: the previous one lets go of its page first.
            // Disposal detaches without deactivating (see GeckoSurface.dispose), so a platform
            // view recreated around the same live page transfers it untouched — no unload,
            // no blank cover, no refresh-looking repaint on return.
            val previous = if (secondary) secondarySurface else surface
            val transferred = previous?.current != null && previous.current?.traceTab == id
            previous?.dispose()
            val s = GeckoSurface(context)
            if (secondary) secondarySurface = s else surface = s
            applyDynamicToolbar()
            // The pane's tab appears at once. Its session is attached, and nothing is loaded again.
            // A released page of the shown tab is recreated from its address, not left blank.
            if (id != null && TabManager.exists(id)) {
                val page = if (secondary) TabManager.activateSecondary(id) else TabManager.activate(id)
                if (page != null) s.show(page, focused = !secondary, transferred = transferred)
                else TabManager.reportViewFailure(id)
            }
            return s
        }
    }
}
