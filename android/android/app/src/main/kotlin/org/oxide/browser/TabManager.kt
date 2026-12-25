package org.oxide.browser

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import org.mozilla.geckoview.GeckoSession
import java.util.UUID

/**
 * Owns every tab's page. The one place that creates, shows, loads, closes, recovers and wipes a page.
 * GeckoPageBridge forwards the MethodChannel calls here.
 *
 * Kinds:
 * - NORMAL: a standard tab. Its URL and title are kept.
 * - PRIVATE: private mode in its own context. Wiped under critical memory pressure and on close. URL and title
 * stay in memory only.
 * - TOR: private mode in its own context, routed per tab through Tor (TorRouteExtension). Wiped on close.
 * Its first load waits until Tor is at 100% (GeckoPageView.flushPendingLoad).
 *
 * Session retention (replaces the fixed live cap of 3):
 * - Every open tab keeps its entry (URL, title, kind, position in the switcher) for as long as it is open.
 * - A background page keeps its live session while memory permits. No count limit applies.
 * - Trim (onTrimMemory) runs only at RUNNING_CRITICAL and at BACKGROUND or above, never at UI_HIDDEN. A trim
 * releases background sessions and keeps their URLs. It never wipes storage. When measured available memory is
 * low, the same release applies.
 * - A released tab is recreated when it is shown again. Its GeckoView state (history, scroll, form data) is kept
 * in memory and restored with restoreState, for every kind. If GeckoView refuses the state, the tab loads its
 * address. The caller receives a `restored` event. The state is never written to disk and is cleared by Home
 * and by every wipe.
 *
 * Navigation identity: every page event carries `nav`, a counter that starts a new value at each page start.
 * Dart ignores events whose `nav` is older than the newest it has seen for the tab.
 *
 * Slow pages: the watchdog re-arms on every progress event. When a page is silent for WATCHDOG_MS it
 * sends a "slow" notice and nothing else. It does not reload, it does not end the load, and it does not fail the
 * tab. A slow mobile page is not a broken page. Stop and Retry are the user's choice.
 * Crash and kill recovery: RECOVERY_LIMIT per tab in RECOVERY_WINDOW_MS. When the budget is used up, the tab reports
 * an error (category "crash") and only Retry starts again.
 *
 * Logging: nothing logged here carries a URL. Lines for PRIVATE and TOR tabs are memory only (persist = false).
 */
object TabManager {
    enum class Kind { NORMAL, PRIVATE, TOR }

    /** Silence before a page gets the non-destructive "slow" notice. Never reloads or fails the load. */
    const val WATCHDOG_MS = 20_000L
    const val WATCHDOG_TOR_MS = 90_000L
    /** Recovery budget per tab (crash and kill), within the window. */
    const val RECOVERY_LIMIT = 2
    const val RECOVERY_WINDOW_MS = 60_000L
    /** One shared context for every PRIVATE tab. It is wiped when the last PRIVATE tab closes. */
    const val PRIVATE_CONTEXT_ID = "oxide-private-shared"
    /** Available memory below this (bytes) counts as low, together with the system's own low-memory flag. */
    const val LOW_AVAILABLE_BYTES = 256L * 1024 * 1024
    /** Proactive LRU cap: background live GeckoSessions kept; older are discarded (state kept). */
    const val MAX_LIVE_BACKGROUND = 6

    class Tab(
        val id: String,
        val kind: Kind,
        /** Container context id. Replaced when the container is cleared, so a tab that
         * survives the clear is recreated in the new-generation context, never the retired one. */
        var containerId: String?,
        /** Container slot for a standard tab, or null when uncontained. */
        val slot: Int? = null,
        /** Owning profile id for a standard tab (null = default profile). */
        val profileId: String? = null,
        val routable: Boolean,
        /** Stable for the life of the tab, so PRIVATE and TOR storage can be wiped after the page is gone.
         * Tor new identity replaces it with a fresh id, so the wiped context is never reused. */
        var contextId: String?,
        var url: String,
        var title: String,
        var lastUsed: Long,
    ) {
        var page: GeckoPageView? = null
        /**
         * The page's GeckoView state, kept while the page is released (NORMAL tabs only). It is in memory,
         * never on disk, and is cleared by Home and by every wipe.
         */
        var savedState: GeckoSession.SessionState? = null
        var watchdog: Runnable? = null
        /** Counts page starts. Events and watchdog callbacks from an older navigation are ignored. */
        var navSeq: Int = 0
        /** True between a page start and its stop or error. The watchdog runs only then. */
        var loading: Boolean = false
        /** Automatic retries used by the current navigation. A user action (Home, load, Retry) starts over. */
        /** The navigation whose progress was last traced (trace only, see navTrace). */
        var progressTraceSeq: Int = -1
        /** Per-tab JavaScript override, preserved across background session eviction. */
        var jsEnabled: Boolean = true
        /** Per-tab desktop mode override (null = follow default), preserved across eviction. */
        var desktopMode: Boolean? = null
    }

    private val tabs = LinkedHashMap<String, Tab>()
    private val recoveryTimes = HashMap<String, ArrayDeque<Long>>()
    private val main = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var emit: (Map<String, Any?>) -> Unit = {}
    /** The tab shown in the primary view (the active tab), or null. */
    private var shownId: String? = null
    /** The tab shown in the split-view secondary view, or null when not split. */
    private var secondaryId: String? = null
    /** Counter for least-recently-used order. Not a clock, so it is stable in tests. */
    private var clock = 0L

    /**
     * Generation of the shared PRIVATE context. clearDataForSessionContext is fire-and-forget, so a
     * wiped context id is retired forever (generation + 1, persisted) instead of being reused by the
     * next private tab while the asynchronous clear may still be running.
     */
    private var privateGeneration = 0

    private fun privateContextId(): String =
        if (privateGeneration == 0) PRIVATE_CONTEXT_ID else "$PRIVATE_CONTEXT_ID-$privateGeneration"

    /** Retires the current private context id and returns it, so the caller can wipe it. */
    private fun rotatePrivateContext(): String {
        val retired = privateContextId()
        privateGeneration++
        appContext?.getSharedPreferences("oxide_tab_contexts", Context.MODE_PRIVATE)
            ?.edit()?.putInt("private_generation", privateGeneration)?.commit()
        return retired
    }

    /** Puts a page on the primary view. Null hides it. Set by GeckoPageBridge. */
    var showOnSurface: (GeckoPageView?) -> Unit = {}

    /** Puts a page on the split-view secondary view. Null hides it. Set by GeckoPageBridge. */
    var showOnSecondarySurface: (GeckoPageView?) -> Unit = {}

    /** Attaches the sink for events and forgets any previous tabs. */
    fun init(context: Context, sink: (Map<String, Any?>) -> Unit) {
        closeAll()
        appContext = context.applicationContext
        privateGeneration = appContext
            ?.getSharedPreferences("oxide_tab_contexts", Context.MODE_PRIVATE)
            ?.getInt("private_generation", 0) ?: 0
        emit = sink
    }

    fun kindOf(isTor: Boolean, isPrivate: Boolean): Kind = when {
        isTor -> Kind.TOR
        isPrivate -> Kind.PRIVATE
        else -> Kind.NORMAL
    }

    fun exists(id: String): Boolean = tabs.containsKey(id)

    /** The live page of a tab, or null when the tab is closed or its page was released to save memory. */
    fun pageFor(id: String): GeckoPageView? = tabs[id]?.page

    /** Background Play setting changed: apply to every live page (standard tabs only take effect). */
    fun applyBackgroundPlay(enabled: Boolean) {
        for (tab in tabs.values) tab.page?.applyBackgroundPlay(enabled)
    }

    fun activeTabId(): String? = shownId

    fun secondaryTabId(): String? = secondaryId

    /** True when the tab is visible in either pane. Prompts and memory trims treat both panes as shown. */
    fun isShown(id: String): Boolean = id == shownId || id == secondaryId

    /**
     * Plumbing for extension senders (shield blocked events): the Dart tab id
     * and kind label for a live page's [session], or null when no open tab owns it. The shield
     * path can pass these as tabId/tabKind to GeckoPageBridge.emitGlobal, which preserves them.
     */
    fun tabIdentityForSession(session: GeckoSession): Pair<String, String>? {
        val tab = tabs.values.firstOrNull { it.page?.session === session } ?: return null
        return tab.id to kindLabel(tab)
    }

    /** Identity of one tab for request binding: id, kind label, current address. */
    data class TabInfo(val id: String, val kindLabel: String, val url: String, val isActive: Boolean)

    fun tabInfo(id: String): TabInfo? = tabs[id]?.let { tab ->
        TabInfo(tab.id, kindLabel(tab), tab.page?.currentAddress()?.ifEmpty { tab.url } ?: tab.url, tab.id == shownId)
    }

    fun tabInfoForSession(session: GeckoSession): TabInfo? =
        tabs.values.firstOrNull { it.page?.session === session }?.let { tabInfo(it.id) }

    /** True while any private/Tor tab exists (Burn late-completion guard). */
    fun hasPrivateOrTorTabs(): Boolean = tabs.values.any { it.kind != Kind.NORMAL }

    /** Number of tabs that currently hold a live session. For tests and the debug log. */
    fun liveCount(): Int = tabs.values.count { it.page != null }

    /**
     * Opens a tab and starts its address. False if the id is already open or the engine is not ready.
     * The page is created now, so the tab can be shown at once.
     */
    fun open(
        id: String,
        kind: Kind,
        url: String?,
        containerId: String?,
        routable: Boolean,
        slot: Int? = null,
        profileId: String? = null,
    ): Boolean {
        if (appContext == null || tabs.containsKey(id)) return false
        // Every PRIVATE tab shares one context; each TOR tab keeps its own.
        val contextId = when (kind) {
            Kind.NORMAL -> null
            Kind.PRIVATE -> privateContextId()
            Kind.TOR -> "oxide-tor-" + UUID.randomUUID()
        }
        val tab = Tab(
            id = id,
            kind = kind,
            containerId = if (kind == Kind.NORMAL) containerId else null,
            slot = if (kind == Kind.NORMAL) slot else null,
            profileId = if (kind == Kind.NORMAL) profileId else null,
            routable = kind == Kind.NORMAL && routable,
            contextId = contextId,
            url = url.orEmpty(),
            title = "",
            lastUsed = ++clock,
        )
        tabs[id] = tab
        DebugLog.add("tab", "open id=$id type=${kind.name}", persist = kind == Kind.NORMAL)
        val page = ensurePage(tab) ?: run {
            // No zombie tab: a failed creation forgets the tab, so openTab can be retried cleanly.
            tabs.remove(id)
            return false
        }
        if (!url.isNullOrEmpty()) page.load(url)
        return true
    }

    /**
     * A popup window the user allowed (window.open): creates a tab with the opener's kind, container
     * and routing, registers it, and tells Dart with a `popupTab` event so it can add and show the
     * tab model (the native tab already exists; Dart must not openTab it again). Gecko loads [uri]
     * in the returned session itself, so nothing is loaded here. Null when the opener is gone or
     * the page cannot be created, which denies the popup.
     */
    fun openPopup(openerId: String, uri: String): GeckoPageView? {
        val opener = tabs[openerId] ?: return null
        val id = "popup-" + UUID.randomUUID()
        val contextId = when (opener.kind) {
            Kind.NORMAL -> null
            // Same shared private context as the opener; it is wiped when the last private tab closes.
            Kind.PRIVATE -> privateContextId()
            Kind.TOR -> "oxide-tor-" + UUID.randomUUID()
        }
        val tab = Tab(
            id = id,
            kind = opener.kind,
            containerId = opener.containerId,
            slot = opener.slot,
            profileId = opener.profileId,
            routable = opener.routable,
            contextId = contextId,
            url = uri,
            title = "",
            lastUsed = ++clock,
        )
        tabs[id] = tab
        // deferSessionOpen: Gecko opens the returned popup session itself
        // and asserts it was unopened; opening it in GeckoPageView init
        // crashed the app on every new-tab/popup link.
        val page = ensurePage(tab, deferSessionOpen = true) ?: run {
            tabs.remove(id)
            return null
        }
        val slot = opener.slot
        // Tell Dart after a short delay, not synchronously: Gecko must
        // open the returned session first. If Dart adopted and activated
        // the tab before that, it would attach an unopened session to the
        // surface. The native tab already exists and loads meanwhile;
        // Dart sets the model loading from the event URL on adoption.
        main.postDelayed({
            if (tabs[id] !== tab) return@postDelayed
            emit(
                mapOf(
                    "type" to "popupTab",
                    "tabId" to id,
                    "openerTabId" to openerId,
                    "kind" to opener.kind.name.lowercase(),
                    "containerSlot" to slot,
                    "url" to uri,
                    "nav" to tab.navSeq,
                )
            )
        }, POPUP_ADOPT_DELAY_MS)
        DebugLog.add("tab", "popup id=$id type=${opener.kind.name}", persist = opener.kind == Kind.NORMAL)
        return page
    }

    /**
     * Makes a tab the shown one. Its page becomes live again if it was released, and reloads its address.
     * Returns the page to show, or null when the tab is not open.
     */
    fun activate(id: String): GeckoPageView? {
        // A tab cannot be in both panes: becoming primary ends its secondary
        // showing. During a pane swap Dart then re-activates the old primary
        // as the new secondary, so the pair survives in swapped order.
        if (id == secondaryId) clearSecondary()
        return activateInternal(id, secondary = false)
    }

    /**
     * Shows a tab in the split-view secondary pane. The primary/active
     * pointer does not move, so the chrome keeps acting on the primary tab.
     * Returns the page to show, or null when the tab is not open.
     */
    fun activateSecondary(id: String): GeckoPageView? =
        activateInternal(id, secondary = true)

    /** Ends split view natively. The secondary tab stays open in the background. */
    fun clearSecondary() {
        if (secondaryId == null) return
        secondaryId = null
        showOnSecondarySurface(null)
    }

    private fun activateInternal(id: String, secondary: Boolean): GeckoPageView? {
        val tab = tabs[id] ?: return null
        val previousShown = if (secondary) secondaryId else shownId
        tab.lastUsed = ++clock
        val wasLive = tab.page != null
        val page = ensurePage(tab) ?: run {
            // The shown pointer never names a tab whose page could not be created.
            if (secondary) secondaryId = previousShown else shownId = previousShown
            return null
        }
        if (secondary) secondaryId = id else shownId = id
        if (!wasLive) {
            // Never restore raw GeckoSession state on TOR tabs before TorRouteExtension registers the new session.
            val saved = if (tab.kind == Kind.TOR) null else tab.savedState
            tab.savedState = null
            if (saved != null && page.restore(saved)) {
                // If the restored page never starts loading, the slow watchdog reports it, and the tab
                // offers Stop and Retry (Retry reloads the restored entry). Nothing is reloaded on a timer.
                armWatchdog(tab)
                emit(mapOf("type" to "restored", "tabId" to id, "nav" to tab.navSeq))
            } else if (tab.url.isNotEmpty()) {
                page.load(tab.url)
                emit(mapOf("type" to "restored", "tabId" to id, "nav" to tab.navSeq))
            }
        }
        enforceMemory()
        return page
    }

    /**
     * Records the address Dart asked for and loads it. The native copy of the URL is updated here, so a later
     * release, crash recovery or re-activation loads this address and never an older one.
     * A tab with no live page is only given the address; it loads when it is shown.
     */
    fun load(id: String, url: String): Boolean {
        val tab = tabs[id] ?: return false
        // The same address is not sent twice. openTab and showAndLoad both load it on a new tab, so the
        // second call is dropped when this address is already loading or queued.
        val queued = tab.page?.hasQueuedLoad(url) == true
        if ((tab.loading && tab.url == url) || queued) {
            // (black-screen diagnosis): a dropped duplicate leaves a stage line, so it is never silent.
            navTrace(tab, if (queued) "2_kt_loadUri_queued" else "2_kt_loadUri_dup")
            return true
        }
        tab.url = url
        navTrace(tab, "2_kt_loadUri")
        val page = tab.page ?: run {
            if (!isShown(tab.id)) return true
            ensurePage(tab) ?: return false
        }
        // The shown tab's page is attached before it loads (session set on the view, active, focused,
        // high priority). Before, a page created here stayed detached under Home and never appeared.
        // Split view: the secondary pane attaches the same way, on its own surface.
        if (tab.id == shownId) showOnSurface(page)
        else if (tab.id == secondaryId) showOnSecondarySurface(page)
        page.load(url)
        return true
    }

    /** Reloads the tab's page. A released tab is recreated from its address when it is shown. */
    fun reload(id: String): Boolean {
        val tab = tabs[id] ?: return false
        val page = tab.page
        if (page != null) {
            page.reload()
            return true
        }
        if (!isShown(tab.id)) return true
        if (tab.url.isEmpty()) return false
        val created = ensurePage(tab) ?: return false
        created.load(tab.url)
        return true
    }

    /**
     * The shown tab goes to Home. Its page is released, so no old content can show under a new address.
     * The next load starts from a new page. The tab keeps its place and container.
     */
    fun goHome(id: String) {
        val tab = tabs[id] ?: return
        // the session stays attached. Home only stops the load and clears the tab's
        // address and title; the page is not detached or disposed here.
        // Home also drops this tab's session history (resetForHome), so Back cannot return to the page
        // before Home. Only this tab is touched.
        tab.page?.resetForHome()
        cancelWatchdog(tab)
        tab.loading = false
        tab.savedState = null
        tab.url = ""
        tab.title = ""
        DebugLog.add("tab", "home id=$id", persist = tab.kind == Kind.NORMAL)
    }

    /**
     * A page that cannot be created or shown is reported as an error for this tab only. Dart shows the
     * tab's error card with Retry, and Retry rebuilds the page from the tab's address.
     */
    fun reportViewFailure(id: String) {
        val tab = tabs[id] ?: return
        DebugLog.add("tab", "view failed id=$id type=${tab.kind.name}", persist = tab.kind == Kind.NORMAL)
        emit(mapOf("type" to "error", "tabId" to id, "url" to tab.url, "category" to "view", "nav" to tab.navSeq))
    }

    /**
     * Closes a tab. Its page is disposed. PRIVATE and TOR storage is wiped.
     * [done] runs only after the session is disposed and the context wipe has been issued
     * with the wipe error tags (empty on success), so a caller awaiting the
     * close reply knows the session is dead and the retired context will not be reused.
     * Note: clearDataForSessionContext returns void in GeckoView 162, so "wipe issued" is the
     * strongest signal available; the retired id is never reused while Gecko finishes it.
     * A NORMAL/container tab has no per-tab context to wipe: its session disposal is the wait.
     * Closing an unknown tab succeeds at once (idempotent).
     */
    /**
     * Disposes [tab]'s page, guarded: a throwing dispose must
     * never abort the remaining closes or swallow the completion callback,
     * which left Burn waiting out its full timeout with tabs half-closed.
     * Returns an error tag, or null when the page disposed (or none existed).
     * The page reference is cleared either way, so nothing reuses it.
     */
    private fun disposePage(tab: Tab): String? {
        val page = tab.page
        tab.page = null
        if (page == null) return null
        return try {
            page.dispose()
            null
        } catch (t: Throwable) {
            DebugLog.add("tab", "dispose failed id=${tab.id} type=${tab.kind.name} ${t.javaClass.simpleName}", persist = tab.kind == Kind.NORMAL)
            "dispose:${t.javaClass.simpleName}"
        }
    }

    fun close(id: String, done: (List<String>) -> Unit = {}) {
        val tab = tabs.remove(id) ?: run {
            done(emptyList())
            return
        }
        cancelWatchdog(tab)
        recoveryTimes.remove(id)
        val disposeError = disposePage(tab)
        if (shownId == id) { shownId = null; showOnSurface(null) }
        if (secondaryId == id) { secondaryId = null; showOnSecondarySurface(null) }
        DebugLog.add("tab", "close id=$id type=${tab.kind.name}", persist = tab.kind == Kind.NORMAL)
        wipe(tab) { errors -> done(listOfNotNull(disposeError) + errors) }
    }

    /**
     * Closes the live sessions of every tab in container [slot] before the container
     * storage is cleared, so no live page can write cookies/storage back during or after the
     * clear. Tab entries (and addresses) are kept: the Dart flow closes the tabs itself on
     * clear success, and on failure the tabs survive and reload when shown again.
     * Returns error tags for sessions that could not be closed cleanly.
     */
    fun closeContainerSessions(slot: Int, profileId: String? = null): List<String> {
        val errors = mutableListOf<String>()
        for (tab in tabs.values.toList()) {
            if (tab.kind != Kind.NORMAL) continue
            if (tab.slot != slot || tab.profileId != profileId) continue
            remember(tab)
            cancelWatchdog(tab)
            tab.loading = false
            tab.savedState = null
            val page = tab.page
            tab.page = null
            try {
                page?.dispose()
            } catch (t: Throwable) {
                errors.add("container_session:${t.javaClass.simpleName}")
            }
        }
        return errors
    }

    /**
     * Points every surviving tab of container [slot] at [newContextId] (the fresh
     * generation after a clear), so a recreated page never reopens the retired context.
     */
    fun retargetContainerTabs(slot: Int, profileId: String?, newContextId: String?) {
        for (tab in tabs.values) {
            if (tab.kind != Kind.NORMAL) continue
            if (tab.slot == slot && tab.profileId == profileId) {
                tab.containerId = newContextId
            }
        }
    }

    /**
     * Memory pressure (ComponentCallbacks2 levels). a trim happens only at RUNNING_CRITICAL
     * and at BACKGROUND or above. UI_HIDDEN never trims. A trim releases background sessions (least recently used
     * first) and keeps their addresses and state. Storage is never wiped here: PRIVATE and TOR storage is cleared
     * only on close, New identity and Burn. The shown tab is never released.
     */
    fun onMemoryPressure(level: Int) {
        val trims = level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL || level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND
        if (!trims) {
            DebugLog.add("tab", "pressure level=$level no trim live=${liveCount()}")
            return
        }
        val keep = if (level >= ComponentCallbacks2.TRIM_MEMORY_MODERATE) 0 else 1
        releaseBackground(keep)
        DebugLog.add("tab", "pressure level=$level keep=$keep live=${liveCount()}")
    }

    /** Low memory (onLowMemory): the strongest response. */
    fun onLowMemory() = onMemoryPressure(ComponentCallbacks2.TRIM_MEMORY_COMPLETE)

    /**
     * New identity for Tor: wipes every Tor tab's storage and closes its page. The shown Tor tab reloads
     * (its load waits for Tor). The caller rotates Tor's circuits.
     */
    fun clearTorTabs() {
        for (tab in tabs.values.toList()) {
            if (tab.kind != Kind.TOR) continue
            remember(tab)
            cancelWatchdog(tab)
            disposePage(tab)
            tab.savedState = null
            // Retire the old context and give the tab a fresh one before it can load again: the
            // asynchronous wipe of the old context can then neither leak into nor delete the new
            // session's storage.
            val retired = tab.contextId
            tab.contextId = "oxide-tor-" + UUID.randomUUID()
            if (retired != null) {
                wipeContext(retired) { errors ->
                    if (errors.isNotEmpty()) {
                        DebugLog.add("tab", "tor wipe failed ${errors.joinToString()}", persist = false)
                    }
                }
            }
        }
        DebugLog.add("tab", "tor new identity", persist = false)
        val shown = shownId?.let { tabs[it] }
        if (shown != null && shown.kind == Kind.TOR) showOnSurface(activate(shown.id))
        val secondary = secondaryId?.let { tabs[it] }
        if (secondary != null && secondary.kind == Kind.TOR) {
            showOnSecondarySurface(activateSecondary(secondary.id))
        }
    }

    /**
     * Closes every tab that [take] selects. Each page is disposed and each tab forgotten. Then the
     * storage contexts they used are wiped: the shared PRIVATE context once, and each TOR context. [done] receives
     * the error tags after every wipe has finished (empty means all succeeded). NORMAL tabs have no context to wipe.
     */
    fun closeTabs(take: (Tab) -> Boolean, extraContextIds: Collection<String> = emptyList(), done: (List<String>) -> Unit) {
        val victims = tabs.values.filter(take)
        val contexts = LinkedHashSet<String>()
        val disposeErrors = mutableListOf<String>()
        for (tab in victims) {
            cancelWatchdog(tab)
            disposePage(tab)?.let { disposeErrors += it }
            tab.savedState = null
            tab.contextId?.let { contexts.add(it) }
            tabs.remove(tab.id)
            recoveryTimes.remove(tab.id)
        }
        val shown = shownId
        if (shown != null && !tabs.containsKey(shown)) {
            shownId = null
            // Detach the disposed session from the surface at once. Leaving
            // it bound meant the next show() (e.g. Dart rebuilding onto the
            // surviving standard tab after a notification Burn) swapped
            // away from a dead page while backgrounded.
            showOnSurface(null)
        }
        val secondary = secondaryId
        if (secondary != null && !tabs.containsKey(secondary)) {
            secondaryId = null
            showOnSecondarySurface(null)
        }
        DebugLog.add("tab", "closed ${victims.size} tabs, wiping ${contexts.size} contexts", persist = false)
        contexts.addAll(extraContextIds)
        // The shared private context is retired whenever it is wiped, so no later private tab
        // reuses an id whose asynchronous clear may still be running.
        if (victims.any { it.kind == Kind.PRIVATE } || PRIVATE_CONTEXT_ID in contexts) {
            if (tabs.values.any { it.kind == Kind.PRIVATE }) {
                // Private tabs remain: their shared context stays live and is not wiped under them.
                contexts.removeAll { it == PRIVATE_CONTEXT_ID || it.startsWith("$PRIVATE_CONTEXT_ID-") }
            } else {
                contexts.add(rotatePrivateContext())
            }
        }
        val collector = WipeCollector(done)
        if (disposeErrors.isNotEmpty()) collector.add { report -> report(disposeErrors) }
        for (contextId in contexts) collector.add { report -> wipeContext(contextId, report) }
        collector.start()
    }

    /** Disposes every page, forgets every tab, and wipes their PRIVATE and TOR storage. Used when the bridge is installed again. */
    fun closeAll(done: (List<String>) -> Unit = {}) = closeTabs({ true }, emptyList(), done)

    /**
     * Clears one storage context. [report] receives the error tags (empty on success) and is called exactly once, on
     * the main thread. A missing application context is reported as an error, never as a success.
     */
    private fun wipeContext(contextId: String, report: (List<String>) -> Unit) {
        val ctx = appContext
        if (ctx == null) {
            report(listOf("no_context"))
            return
        }
        val posted = main.post {
            try {
                // GeckoView 162: clearDataForSessionContext(String) returns void, so it gives no result to wait for.
                // The call is made once; a throw is reported as an error. Success here means "the call was made".
                GeckoEngine.runtime(ctx).storageController.clearDataForSessionContext(contextId)
                report(emptyList())
            } catch (t: Throwable) {
                report(listOf("context:${t.javaClass.simpleName}"))
            }
        }
        if (!posted) report(listOf("context:main_unavailable"))
    }

    fun setJavaScript(id: String, on: Boolean) {
        val tab = tabs[id] ?: return
        tab.jsEnabled = on
        tab.page?.setJavaScript(on)
    }

    /**
     * Identity Shield: store the chosen identity and apply it to every
     * live tab. Tor tabs and desktop-mode tabs keep their own identity.
     * Pages pick the new identity up on their next load.
     */
    fun applyIdentity(userAgent: String?, locales: List<String>?, fppOverrides: String? = null) {
        OxideNativeFlags.identityUserAgent = userAgent
        OxideNativeFlags.identityLocales = locales
        OxideNativeFlags.identityFppOverrides = fppOverrides
        GeckoEngine.applyIdentityLocales()
        for (tab in tabs.values) {
            if (tab.kind == Kind.TOR) continue
            tab.page?.applyIdentityUserAgent(
                if (tab.desktopMode == true) null else userAgent,
            )
        }
    }

    fun setDesktop(id: String, on: Boolean, reload: Boolean = true) {
        val tab = tabs[id] ?: return
        tab.desktopMode = on
        tab.page?.setDesktop(on, reload = reload)
    }

    /** Delay before Dart adopts a popup tab, so Gecko opens its session first. */
    const val POPUP_ADOPT_DELAY_MS = 350L

    private fun ensurePage(tab: Tab, deferSessionOpen: Boolean = false): GeckoPageView? {
        tab.page?.let { return it }
        val ctx = appContext ?: return null
        val id = tab.id
        var self: GeckoPageView? = null
        val page = try {
            GeckoPageView(
                ctx,
                isTor = tab.kind == Kind.TOR,
                containerId = tab.containerId,
                slot = tab.slot,
                routable = tab.routable,
                ownContextId = tab.contextId,
                deferSessionOpen = deferSessionOpen,
            ) { event ->
                // Events from a page that was already replaced, released or closed are dropped.
                if (tabs[id]?.page === self) onPageEvent(id, event)
            }
        } catch (t: Throwable) {
            // Creation failed (view/session): the tab keeps no page and can be retried.
            DebugLog.add("tab", "page create failed id=$id ${t.javaClass.simpleName}", persist = tab.kind == Kind.NORMAL)
            return null
        }
        self = page
        page.traceTab = id
        if (!tab.jsEnabled) page.setJavaScript(false)
        tab.desktopMode?.let { page.setDesktop(it, reload = false) }
        tab.page = page
        return page
    }

    private fun onPageEvent(id: String, event: Map<String, Any?>) {
        val tab = tabs[id] ?: return
        when (event["type"]) {
            "start" -> {
                // A new navigation: the counter moves on, so events of the old one are recognisable in Dart.
                tab.navSeq++
                (event["url"] as? String)?.let { if (it.startsWith("http")) tab.url = it }
                tab.loading = true
                // The retry this tab started keeps its budget. Any other navigation starts a new budget.
                armWatchdog(tab)
                navTrace(tab, "5_onPageStart")
            }
            // Every progress event is evidence the page is moving, so the stall timer starts again.
            "progress" -> {
                val value = (event["value"] as? Int) ?: 0
                if (value == 100 || tab.progressTraceSeq != tab.navSeq) {
                    tab.progressTraceSeq = tab.navSeq
                    navTrace(tab, "6_onProgress value=$value")
                }
                if (tab.loading) armWatchdog(tab)
            }
            "stop", "error" -> {
                tab.loading = false
                cancelWatchdog(tab)
            }
            "title" -> tab.title = event["title"] as? String ?: ""
            "crash", "kill" -> {
                restart(tab, event["type"] as String)
                return
            }
        }
        // Blocked events name their tab and kind, so Dart attributes them
        // exactly instead of matching by host (and never records a private/Tor block as standard).
        val extra = if (event["type"] == "blocked_scheme" || event["type"] == "blocked") {
            mapOf("tabId" to id, "nav" to tab.navSeq, "tabKind" to kindLabel(tab))
        } else {
            mapOf("tabId" to id, "nav" to tab.navSeq)
        }
        emit(event + extra)
    }

    private fun armWatchdog(tab: Tab) {
        cancelWatchdog(tab)
        val isTor = tab.kind == Kind.TOR
        val seq = tab.navSeq
        val timeout = object : Runnable {
            override fun run() {
                // Only the watchdog of the navigation that is still current may report.
                if (tab.watchdog !== this || tab.navSeq != seq || tabs[tab.id] !== tab) return
                tab.watchdog = null
                if (!tab.loading) return
                // A slow page is not a failed page. This is a notice only: no reload, no error, and the
                // load stays in progress. Progress re-arms the watchdog. Stop and Retry are the user's choice.
                logTab(tab, "slow id=${tab.id} type=${tab.kind.name}")
                emit(mapOf("type" to "slow", "tabId" to tab.id, "nav" to seq))
            }
        }
        tab.watchdog = timeout
        main.postDelayed(timeout, if (isTor) WATCHDOG_TOR_MS else WATCHDOG_MS)
    }

    private fun cancelWatchdog(tab: Tab) {
        tab.watchdog?.let { main.removeCallbacks(it) }
        tab.watchdog = null
    }

    /** Keeps the address of a live page (not about:blank) before the page is closed. */
    private fun remember(tab: Tab) {
        val now = tab.page?.currentAddress().orEmpty()
        if (now.startsWith("http")) tab.url = now
    }

    /** Releases a background page to free memory. Its URL and title stay, so it is recreated when shown. */
    private fun evict(tab: Tab) {
        remember(tab)
        cancelWatchdog(tab)
        val page = tab.page ?: return
        // Never retain SessionState for TOR tabs (prevents restore before TorRouteExtension registration).
        tab.savedState = if (tab.kind == Kind.TOR) null else page.savedState
        disposePage(tab)
        logTab(tab, "release id=${tab.id} type=${tab.kind.name}")
    }

    /**
     * Releases background sessions, least recently used first, keeping the [keep] most recently used.
     * The shown tab is never released. Synchronous, so a later call cannot act on a tab shown in between.
     */
    private fun releaseBackground(keep: Int) {
        // The active tab (the one the user sees) is never a candidate, at any trim level.
        // Split view: the secondary pane is on screen too, so it is never released either.
        val candidates = tabs.values
            // The tab whose audio is playing in the background is never
            // released: releasing it would silence playback the foreground
            // service is keeping alive.
            .filter {
                it.page != null && !isShown(it.id) &&
                    !(it.page?.let { p -> MediaPlayback.isBackgroundPlaying(p) } ?: false)
            }
            .sortedByDescending { it.lastUsed }
        for (tab in candidates.drop(keep)) evict(tab)
    }

    /** Releases more background sessions when measured memory is low. Keeps one recent background session. */
    private fun enforceMemory() {
        // Proactive cap first (each live session is tens of MB), tighter under pressure.
        releaseBackground(if (memoryLow()) 1 else MAX_LIVE_BACKGROUND)
    }

    private fun memoryLow(): Boolean {
        val ctx = appContext ?: return false
        val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
        val info = ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        return info.lowMemory || info.availMem < LOW_AVAILABLE_BYTES
    }

    /** Recovery budget (crash, kill and automatic retry): true when the tab may recover now. */
    private fun allowRecovery(tab: Tab): Boolean {
        val now = SystemClock.elapsedRealtime()
        val times = recoveryTimes.getOrPut(tab.id) { ArrayDeque() }
        while (times.isNotEmpty() && now - times.first() > RECOVERY_WINDOW_MS) times.removeFirst()
        if (times.size >= RECOVERY_LIMIT) return false
        times.addLast(now)
        return true
    }

    /**
     * Replaces a crashed or killed page. Only this tab is touched. The page's last GeckoView state is restored
     * into the new page; if GeckoView refuses it, the address loads instead. If the tab is shown, the new page goes
     * on the shared view. A tab that keeps failing stops being recreated and reports an error (category "crash"),
     * so the user decides with Retry.
     */
    private fun restart(tab: Tab, reason: String) {
        remember(tab)
        cancelWatchdog(tab)
        val wasShown = isShown(tab.id)
        val wasSecondary = tab.id == secondaryId && tab.id != shownId
        val old = tab.page
        // Never retain SessionState for TOR tabs (prevents restore before TorRouteExtension registration).
        tab.savedState = if (tab.kind == Kind.TOR) null else old?.savedState
        disposePage(tab)
        logTab(tab, "restart id=${tab.id} type=${tab.kind.name} reason=$reason")
        if (!allowRecovery(tab)) {
            tab.loading = false
            tab.savedState = null
            logTab(tab, "gave up id=${tab.id} type=${tab.kind.name}")
            emit(mapOf("type" to "error", "tabId" to tab.id, "url" to tab.url, "category" to "crash", "nav" to tab.navSeq))
            return
        }
        if (!wasShown) return
        val page = ensurePage(tab) ?: run {
            tab.loading = false
            emit(mapOf("type" to "error", "tabId" to tab.id, "url" to tab.url, "category" to "view", "nav" to tab.navSeq))
            return
        }
        val saved = tab.savedState
        tab.savedState = null
        if (saved != null && page.restore(saved)) {
            armWatchdog(tab)
        } else if (tab.url.isNotEmpty()) {
            page.load(tab.url)
        }
        if (wasSecondary) showOnSecondarySurface(page) else showOnSurface(page)
        emit(mapOf("type" to "restored", "tabId" to tab.id, "nav" to tab.navSeq))
    }

    /**
     * Clears the storage of a PRIVATE or TOR tab's context. A normal tab has no context to
     * clear. [done] is called exactly once with the error tags (empty on success), including
     * when there is nothing to wipe. When other PRIVATE tabs remain, the shared context is
     * deliberately not wiped under them and [done] reports success for this tab's close.
     */
    private fun wipe(tab: Tab, done: (List<String>) -> Unit = {}) {
        tab.savedState = null
        val contextId = tab.contextId
        if (contextId == null) {
            done(emptyList())
            return
        }
        if (appContext == null) {
            done(listOf("no_context"))
            return
        }
        // PRIVATE tabs share one context. It is cleared only when no PRIVATE tab is left.
        if (tab.kind == Kind.PRIVATE && tabs.values.any { it.kind == Kind.PRIVATE }) {
            done(emptyList())
            return
        }
        // Retire the shared private id before wiping it, so the next private tab gets a fresh context.
        val target = if (tab.kind == Kind.PRIVATE) rotatePrivateContext() else contextId
        wipeContext(target) { errors ->
            val outcome = if (errors.isEmpty()) "wiped" else "wipe failed ${errors.joinToString()}"
            DebugLog.add("tab", "$outcome id=${tab.id} type=${tab.kind.name}", persist = false)
            done(errors)
        }
    }

    /** The kind label events carry: standard, private, tor or container (same values as permission prompts). */
    private fun kindLabel(tab: Tab): String = when {
        tab.kind == Kind.TOR -> "tor"
        tab.kind == Kind.PRIVATE -> "private"
        tab.slot != null -> "container"
        else -> "standard"
    }

    /**
     * Navigation trace. One line per boundary: tab id and stage only, never an address. PRIVATE and TOR
     * lines stay in memory.
     */
    private fun navTrace(tab: Tab, stage: String) {
        DebugLog.navStage(tab.id, stage, persist = tab.kind == Kind.NORMAL, detail = "seq=${tab.navSeq}")
    }

    /** One log line about a tab. PRIVATE and TOR tabs are memory only; NORMAL tabs also go to the file. */
    private fun logTab(tab: Tab, message: String) {
        DebugLog.add("tab", message, persist = tab.kind == Kind.NORMAL)
    }
}
