package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.lang.ref.WeakReference

/**
 * Background audio state. There is no picture-in-picture:
 * leaving Oxide (Home, app switch, screen lock) while a standard tab's video
 * plays continues it as audio through [PlaybackService] with notification and
 * lock-screen controls. Leaving the video page inside Oxide does the same:
 * switching to any other tab (standard, private, onion, new tab), going to
 * the in-app Home screen, opening the tab grid, or opening a full-screen
 * screen (Settings and friends) over the page all start the service at once,
 * so the notification controls are there as soon as the video page is no
 * longer the foreground visible page — not only once the app is left.
 * Returning to that tab/page as the foreground visible page stops it.
 *
 * The playing tab is a GeckoView page ([GeckoPageView]). Only standard tabs (not private, not onion)
 * ever report playing video: the GeckoView login port (logins.js) runs on standard tabs only.
 * The native side checks again before it acts. The old WebView path was removed.
 *
 * Every playing page is tracked, most recent last: a second tab starting a video does not erase the
 * first, and pausing one falls back to another that still plays. [current] prefers the shown tab, so
 * the notification describes the tab the user is looking at when it is the one playing.
 *
 * Track transitions: when one track ends and the next autoplays, the page
 * reports a burst of "not playing" signals first — pause/ended from the
 * content script, Gecko media-session pause/stop/deactivated, and (YouTube
 * and friends) a same-tab navigation to the next video's URL, which reaches
 * [pageStarted]. Treating any of those as "playback is over" used to drop
 * the controlled tab, so [PlaybackService] stopped itself and removed the
 * notification; when the next track then started, nothing restarted the
 * service and the audio played on with no notification or controls.
 * While a background session is wanted ([backgroundWanted]), those signals
 * instead retain the tab as the controlled page in a bounded transition
 * state ([isTransitioning]): the foreground service and its notification
 * stay up (buffering state, wake lock and audio focus held), metadata for
 * the next track updates them in place, and the next play report flips
 * them back to playing. Only a deliberate end — Stop, task removal,
 * returning to the app/the tab, the setting turning off, the tab closing —
 * or a transition that produces no next track within
 * [TRANSITION_TIMEOUT_MS] ends the session. A deliberate pause retains the
 * tab indefinitely, as before, so Play can resume it.
 */
object MediaPlayback {
    private val main = Handler(Looper.getMainLooper())

    /** Pages whose video is playing now, most recently started last. Main thread only. */
    private val playing = ArrayList<WeakReference<GeckoPageView>>()

    /**
     * Playing-pages history for the Media Queue, most recent first:
     * every standard tab that played this session, so the queue button
     * shows what played, not only what is playing this second. Entries
     * auto-remove when playback is stopped (Stop action), the tab
     * closes, or a track transition ends with no next track. Pausing
     * keeps the entry (Play can resume it). Memory only, never disk,
     * standard tabs only — private/Tor pages never enter it.
     */
    private val history = ArrayList<WeakReference<GeckoPageView>>()

    private fun rememberInHistory(page: GeckoPageView) {
        if (!page.backgroundAudioEligible() || page.tabId().isEmpty()) return
        history.removeAll { it.get() == null || it.get() === page }
        history.add(0, WeakReference(page))
        while (history.size > 20) history.removeAt(history.lastIndex)
    }

    private fun forgetFromHistory(page: GeckoPageView?) {
        if (page == null) return
        history.removeAll { it.get() == null || it.get() === page }
    }

    /** History pages, most recent first, live objects only. */
    fun historyPages(): List<GeckoPageView> {
        history.removeAll { it.get() == null }
        return history.mapNotNull { it.get() }
            .filter { it.backgroundAudioEligible() }
    }

    /** True when [page] is playing right now (history row state). */
    fun isPagePlaying(page: GeckoPageView): Boolean =
        playing.any { it.get() === page }

    @Volatile var playingNow: Boolean = false
        private set

    /** Notified on the main thread after the playing state changes (PlaybackService refreshes its UI). */
    @Volatile var onStateChanged: (() -> Unit)? = null

    /**
     * A background-audio session is wanted: [PlaybackService] was started for
     * the controlled tab and no deliberate end has happened since. Stays true
     * across a track transition (and even if the service process-side object
     * is destroyed unexpectedly) so the next track's play/metadata report can
     * revive the notification instead of playing on without one. Cleared by
     * [stopPlayback], [endBackgroundSession] and [pageClosed] of the
     * controlled tab; never set by page reports alone, so foreground
     * playback never sprouts a notification and a deliberate Stop is final.
     */
    @Volatile var backgroundWanted: Boolean = false
        private set

    /** A [PlaybackService] instance is alive and attached via [attachService]. */
    @Volatile var serviceAlive: Boolean = false
        private set

    /**
     * Asks [PlaybackService] to (re)start itself. Registered by the service
     * (it owns the application context); invoked only while
     * [shouldRestartService] holds, i.e. a wanted session lost its service
     * and the controlled tab reports activity again.
     */
    @Volatile var onServiceRestartNeeded: (() -> Unit)? = null

    /**
     * Asks [PlaybackService] to start for a page that is playing while it is
     * not the foreground visible page. Registered by MainActivity (it owns
     * the context) before any page can play. This covers the races the
     * synchronous leave paths cannot: the cover/tab switch lands before the
     * page's play report is processed, or playback (re)starts while the tab
     * is already covered/backgrounded. Gated exactly like a leave event —
     * setting on, standard eligible page, no deliberate Stop just before —
     * so foreground playback never sprouts a notification.
     */
    @Volatile var onServiceStartNeeded: (() -> Unit)? = null

    /**
     * True while Dart says a full-screen layer covers the page area: the
     * in-app Home screen (new-tab tab active, web page parked under it),
     * the tab grid, a pushed full-screen route (Settings, History, …), or
     * the private-tab lock overlay. Those paths never swap the Gecko
     * surface — the playing session stays attached and active underneath —
     * so without this flag native code would think the video page is still
     * foreground and no notification would appear until the app is left.
     * Transient partial layers (overflow menu, sheets, dialogs, find bar)
     * do not set it: the page is still the foreground page there.
     */
    @Volatile var pageCovered: Boolean = false
        private set

    /**
     * True only while the Activity is resumed. Burn Now from the private-tab
     * notification runs while the app is backgrounded: Dart then syncs its
     * tab state and the shell rebuilds onto the surviving standard tab.
     * Without this gate that rebuild looked like "back on the playing tab",
     * so the media service stopped, the background video died with it, and
     * with both foreground services gone Android could kill the process —
     * reopening then cold-restored and reloaded the page. A page is only
     * foreground-visible when the app itself is in the foreground.
     */
    @Volatile var appInForeground: Boolean = true
        private set

    /** Activity resumed/paused (MainActivity). Main thread. */
    fun noteAppForeground(foreground: Boolean) {
        appInForeground = foreground
    }

    /** Identity of the attached service instance, so a stale onDestroy cannot detach its replacement. */
    private var serviceToken: Any? = null

    /** The tab whose video is playing: the shown one when it plays, else the most recent. Null when none. */
    val current: GeckoPageView?
        get() {
            val pages = playing.mapNotNull { it.get() }
            return pages.lastOrNull { it.isShownTab() } ?: pages.lastOrNull()
        }

    fun isPlaying(): Boolean = current != null && playingNow

    /**
     * True only when background audio may run: setting on, a video actually
     * playing, on a standard tab's live web page. Private/Tor never qualify,
     * so their titles/hosts never reach a notification or lock screen.
     */
    fun canBackgroundPlay(): Boolean =
        OxideNativeFlags.backgroundPlay && playingNow &&
            current?.backgroundAudioEligible() == true

    /** True for the page whose audio is playing now (memory trim must not release it). */
    fun isBackgroundPlaying(page: GeckoPageView): Boolean =
        playingNow && controlled === page && canBackgroundPlay()

    /**
     * True when [page] is the page the user is actually looking at: shown in
     * a pane and not covered by Home/tab grid/a full-screen route/the lock.
     * This — not merely being the shown tab, and not merely the app being
     * resumed — is what decides whether the notification belongs on screen.
     */
    fun isForegroundVisible(page: GeckoPageView): Boolean =
        page.isShownTab() && !pageCovered && appInForeground

    /** True when the controlled tab is back as the foreground visible page. */
    fun controlledForegroundVisible(): Boolean =
        controlled?.let { isForegroundVisible(it) } == true

    /**
     * True while the controlled tab is between tracks (ended/paused/
     * navigated, next track not yet playing) inside a wanted background
     * session. The service shows BUFFERING, keeps the notification ongoing
     * and holds wake lock/audio focus through this window.
     */
    fun isTransitioning(): Boolean =
        backgroundWanted && transitionRef?.get() != null &&
            transitionRef?.get() === controlled &&
            SystemClock.uptimeMillis() < transitionDeadlineMs

    /**
     * True when a wanted background session has no live service but still
     * has an eligible controlled tab: the next play/metadata report should
     * restart the service (best effort — Android may refuse a background
     * foreground-service start, in which case the next report retries).
     */
    fun shouldRestartService(): Boolean =
        backgroundWanted && !serviceAlive && OxideNativeFlags.backgroundPlay &&
            controlled?.backgroundAudioEligible() == true

    /** [PlaybackService] instance created: it is the live UI for the wanted session. */
    fun attachService(token: Any, refresh: () -> Unit) {
        main.post {
            serviceToken = token
            serviceAlive = true
            backgroundWanted = true
            onStateChanged = refresh
        }
    }

    /**
     * [PlaybackService] instance destroyed. Deliberate ends clear
     * [backgroundWanted] before destroying, so a wanted session surviving
     * here means the service died unexpectedly and may be restarted by the
     * next media report; a stale instance must not detach its replacement.
     */
    fun detachService(token: Any) {
        main.post {
            if (serviceToken !== token) return@post
            serviceToken = null
            serviceAlive = false
            onStateChanged = null
        }
    }

    /**
     * Deliberate end of the background session from outside the service:
     * back in the app, back on the playing tab, or the setting turned off.
     * The playing list is untouched (the page keeps playing in the
     * foreground); only the retained/notification state goes away, and no
     * later page report can resurrect the notification.
     */
    fun endBackgroundSession() {
        main.post {
            // Idempotent: the service refresh that ends a session is itself
            // triggered by publish(), so a second end must not publish again.
            if (!backgroundWanted && pausedRef == null && transitionRef == null) return@post
            backgroundWanted = false
            pausedRef = null
            clearTransition()
            publish()
        }
    }

    /**
     * Tab-switch guard: the standard tab that was playing when the user
     * switched to another tab (private included) or Home. Gecko pauses
     * media when its session is deactivated / the document hides, even
     * with suspend-media-when-inactive off, so a pause report landing
     * within a few seconds of the switch is treated as that side effect
     * and playback is resumed (bounded attempts). A deliberate pause —
     * notification, lock screen, audio-focus loss, headphone unplug —
     * goes through [setPlayback]/[stopPlayback], which clear the guard
     * first, so the user's pause always wins. Private/Tor pages are
     * never tracked, so they can never be guarded or resumed.
     */
    private var guardRef: WeakReference<GeckoPageView>? = null
    private var guardUntilMs: Long = 0L
    private var guardResumes: Int = 0

    /**
     * Deliberate Stop suppression: a play report trailing a Stop (the site
     * confirming late, or ignoring the stop) must not immediately resurrect
     * the notification the user just dismissed. Bounded, so a genuine later
     * background resume (headset Play) still gets its controls.
     */
    private var stoppedRef: WeakReference<GeckoPageView>? = null
    private var stoppedUntilMs: Long = 0L

    private fun armGuard(page: GeckoPageView) {
        guardRef = WeakReference(page)
        guardUntilMs = SystemClock.uptimeMillis() + 5_000L
        guardResumes = 0
        page.applyBackgroundPlay(true)
    }

    /**
     * The shown tab is leaving the screen for another tab/Home. True when
     * [page] is a standard tab playing now with Background Play on: the
     * caller must keep its session active (not setActive(false)) and start
     * the media service, exactly as leaving the app does, so browsing a
     * private tab in the foreground does not pause the audio.
     */
    fun noteTabBackgrounded(page: GeckoPageView): Boolean {
        val keep = OxideNativeFlags.backgroundPlay &&
            page.backgroundAudioEligible() &&
            playing.any { it.get() === page }
        if (keep) armGuard(page)
        return keep
    }

    /**
     * The playing tab is shown again: no guard, no media notification
     * needed — unless a full-screen layer still covers it (returning to the
     * Home tab, whose page stays parked under Home), in which case it is
     * still background audio and the guard/service stay.
     */
    fun noteTabForegrounded(page: GeckoPageView) {
        if (!pageCovered && guardRef?.get() === page) guardRef = null
    }

    /**
     * Dart reports the page area becoming covered/uncovered by a
     * full-screen in-app layer (Home, tab grid, Settings-style route, lock
     * overlay; see [pageCovered]). Returns true when the caller must start
     * [PlaybackService] now: an eligible standard tab is playing and just
     * stopped being the foreground visible page. When uncovered, the caller
     * stops the service only if [controlledForegroundVisible] — closing the
     * grid onto a different tab, or unlocking onto a private tab, must keep
     * the notification for the still-background playing tab.
     *
     * With Background Play off, covering the page pauses it, exactly as a
     * tab switch deactivating the session does; the session stays attached
     * under the cover, so nothing else would ever pause it.
     */
    fun notePageCovered(covered: Boolean): Boolean {
        pageCovered = covered
        if (!covered) {
            val page = controlled
            if (page != null && page.isShownTab() && guardRef?.get() === page) {
                guardRef = null
            }
            return false
        }
        val page = current ?: return false
        if (!playing.any { it.get() === page } || !page.backgroundAudioEligible()) {
            return false
        }
        if (!OxideNativeFlags.backgroundPlay) {
            // Setting off: leaving the page pauses it (deliberate-pause
            // semantics via setPlayback, so no guard fights it and no
            // notification ever appears).
            setPlayback(false)
            return false
        }
        armGuard(page)
        return true
    }

    /**
     * The shown tab is going to in-app Home (Home button / Back to Home):
     * the tab becomes a new-tab tab and its history is purged, but the
     * document stays alive parked under Home. True when [page] is a
     * standard tab playing now with Background Play on: tracking is kept,
     * the guard is armed, and the caller starts [PlaybackService] so the
     * audio continues with controls, exactly as leaving the tab does.
     * False otherwise: the caller drops tracking and pauses playback, so
     * no audio leaks on under Home with no controls (private/Tor are
     * never tracked and never qualify, so they always pause here).
     */
    fun noteHome(page: GeckoPageView): Boolean {
        val keep = OxideNativeFlags.backgroundPlay &&
            page.backgroundAudioEligible() &&
            playing.any { it.get() === page }
        if (keep) armGuard(page)
        return keep
    }

    /**
     * Background Play was just turned off. The caller stops the service;
     * a page playing while covered/backgrounded must pause too, or its
     * session (kept active for background audio, or attached under the
     * cover) would play on with no controls. The toggle lives in
     * Settings, so the playing page is never foreground visible here.
     */
    fun noteBackgroundPlayTurnedOff() {
        main.post {
            guardRef = null
            val page = current ?: return@post
            if (playing.any { it.get() === page }) setPlayback(false)
        }
    }

    /**
     * Metadata/position changed for [source]; refresh the notification if it
     * is the controlled tab. During a track transition this is the next
     * track announcing itself (new title/artwork/duration): it updates the
     * retained notification in place, extends the transition window, and
     * revives the service if it died mid-transition.
     */
    fun metadataChanged(source: GeckoPageView) {
        main.post {
            if (playing.any { it.get() === source }) rememberInHistory(source)
            if (controlled !== source) return@post
            if (isTransitioning()) extendTransition(source)
            publish()
            maybeRestartService()
        }
    }

    private fun publish() {
        playing.removeAll { it.get() == null }
        playingNow = playing.isNotEmpty()
        onStateChanged?.invoke()
    }

    /** Revive a wanted-but-dead service on fresh media activity. No-op otherwise. */
    private fun maybeRestartService() {
        if (shouldRestartService()) onServiceRestartNeeded?.invoke()
    }

    // ---- Track-transition retention -------------------------------------
    // pausedRef doubles as the retained controlled tab while not playing:
    // set indefinitely by a deliberate pause, or for a bounded window by a
    // transition (ended/pause/navigation between tracks).

    /** Tab in a between-tracks transition, if any. Main thread only. */
    private var transitionRef: WeakReference<GeckoPageView>? = null
    private var transitionStartMs: Long = 0L
    private var transitionDeadlineMs: Long = 0L
    private var transitionGen: Int = 0

    /**
     * Retain [page] as the controlled tab through a track transition and
     * (re)arm the expiry. Metadata for the next track extends the window,
     * but never past [TRANSITION_MAX_MS] from the first transition signal,
     * so a page that never plays again cannot pin the notification forever.
     */
    private fun beginTransition(page: GeckoPageView) {
        val now = SystemClock.uptimeMillis()
        if (transitionRef?.get() !== page) transitionStartMs = now
        transitionRef = WeakReference(page)
        if (pausedRef?.get() !== page) pausedRef = WeakReference(page)
        transitionDeadlineMs = minOf(now + TRANSITION_TIMEOUT_MS, transitionStartMs + TRANSITION_MAX_MS)
        scheduleTransitionExpiry()
    }

    private fun extendTransition(page: GeckoPageView) {
        if (transitionRef?.get() !== page) return
        val now = SystemClock.uptimeMillis()
        transitionDeadlineMs = minOf(now + TRANSITION_TIMEOUT_MS, transitionStartMs + TRANSITION_MAX_MS)
        scheduleTransitionExpiry()
    }

    private fun scheduleTransitionExpiry() {
        val gen = ++transitionGen
        val delay = (transitionDeadlineMs - SystemClock.uptimeMillis()).coerceAtLeast(0L)
        main.postDelayed({
            if (gen != transitionGen) return@postDelayed
            val page = transitionRef?.get()
            clearTransition()
            // No next track arrived and nothing is playing: the retained
            // tab is released and the service stops itself on refresh.
            // If the old track is in fact still playing (a Next that the
            // site ignored), only the buffering state ends.
            if (page != null && playing.none { it.get() === page } &&
                pausedRef?.get() === page
            ) {
                pausedRef = null
                // Stopped with no next track: leave the queue history.
                forgetFromHistory(page)
            }
            publish()
        }, delay)
    }

    private fun clearTransition() {
        transitionRef = null
        transitionStartMs = 0L
        transitionDeadlineMs = 0L
        transitionGen++
    }

    /** True when [page] may be retained through a transition right now. */
    private fun canRetainThroughTransition(page: GeckoPageView): Boolean =
        backgroundWanted && OxideNativeFlags.backgroundPlay &&
            page.backgroundAudioEligible() &&
            (controlled === page || playing.any { it.get() === page })

    /** Called on the main thread by the page bridge. [on] is true while the video plays. */
    fun setPlaying(source: GeckoPageView, on: Boolean) {
        source.noteMediaPlaying(on)
        main.post {
            if (!on && guardRef?.get() === source &&
                SystemClock.uptimeMillis() < guardUntilMs &&
                guardResumes < 3 && !source.isShownTab() &&
                OxideNativeFlags.backgroundPlay && source.backgroundAudioEligible()
            ) {
                // Pause caused by the tab switch itself (session
                // deactivation / document hidden), not by the user:
                // keep it tracked as playing and resume it.
                guardResumes++
                if (playing.none { it.get() === source }) {
                    playing.add(WeakReference(source))
                }
                publish()
                main.postDelayed({ source.mediaPlayback(true) }, 350L)
                return@post
            }
            if (on) {
                playing.removeAll { it.get() == null || it.get() === source }
                // Native re-check: only a standard tab's web page is ever tracked,
                // whatever a content script or media session reports.
                if (source.backgroundAudioEligible()) {
                    playing.add(WeakReference(source))
                    rememberInHistory(source)
                    // The next track is playing: transition over, the
                    // retained tab is simply the playing tab again.
                    if (transitionRef?.get() === source) clearTransition()
                    if (pausedRef?.get() === source) pausedRef = null
                }
                publish()
                // If the service died during the transition, this play
                // report is what brings the notification back.
                maybeRestartService()
                // Playing while not the foreground visible page — covered
                // by Home/tab grid/a full-screen route, or another tab in
                // front — gets its notification now, even if the cover/tab
                // switch landed before this play report was processed (the
                // synchronous leave paths saw nothing playing yet) or
                // playback resumed in the background (headset/site). A
                // deliberate Stop just before wins for a bounded window;
                // a deliberate pause never reaches here (it is not playing).
                if (source.backgroundAudioEligible() &&
                    OxideNativeFlags.backgroundPlay && !serviceAlive
                ) {
                    if (isForegroundVisible(source)) {
                        if (stoppedRef?.get() === source) stoppedRef = null
                    } else if (!(stoppedRef?.get() === source &&
                            SystemClock.uptimeMillis() < stoppedUntilMs)
                    ) {
                        // Repeated play reports (Gecko + content script)
                        // must not reset the bounded guard-resume budget.
                        if (guardRef?.get() !== source) armGuard(source)
                        source.activateForBackground()
                        onServiceStartNeeded?.invoke()
                    }
                }
                return@post
            }
            // Not playing any more. Inside a wanted background session this
            // is ambiguous — track ended (autoplay next is loading), site
            // buffering, Gecko deactivating the old media session — so the
            // tab is retained as controlled through a bounded transition
            // instead of dropping the notification. A deliberate pause has
            // already retained it indefinitely via setPlayback and wins:
            // its confirmation report must not shorten that to a timeout.
            val deliberatePause = pausedRef?.get() === source && transitionRef?.get() !== source
            val retain = !deliberatePause && canRetainThroughTransition(source)
            playing.removeAll { it.get() == null || it.get() === source }
            if (retain) beginTransition(source)
            publish()
            maybeRestartService()
        }
    }

    /**
     * Called when a new document starts loading in [source]. Inside a
     * wanted background session, the controlled tab navigating is how
     * autoplay-next usually arrives (YouTube pushes the next video's URL
     * in the same tab), so the tab is retained through the transition and
     * the notification survives to describe the next track. Outside a
     * background session — or navigating somewhere ineligible, e.g. off
     * the web — tracking for the old page is dropped as before.
     *
     * Navigating away while the page is the foreground visible page is the
     * user leaving the video themselves: tracking and any wanted session
     * end at once, never retained as a "transition" and never sprouting a
     * notification for the page they just left. (Autoplay-next navigates
     * while covered or on a background tab, so it still retains.)
     */
    fun pageStarted(source: GeckoPageView) {
        main.post {
            if (guardRef?.get() === source) guardRef = null
            if (isForegroundVisible(source)) {
                val wasControlled = controlled === source
                if (pausedRef?.get() === source) pausedRef = null
                if (transitionRef?.get() === source) clearTransition()
                playing.removeAll { it.get() == null || it.get() === source }
                if (wasControlled && controlled == null) backgroundWanted = false
                publish()
                return@post
            }
            if (canRetainThroughTransition(source)) {
                playing.removeAll { it.get() === source }
                beginTransition(source)
                publish()
                maybeRestartService()
                return@post
            }
            if (pausedRef?.get() === source) pausedRef = null
            if (transitionRef?.get() === source) clearTransition()
            if (playing.removeAll { it.get() === source }) publish()
            else onStateChanged?.invoke()
        }
    }

    /**
     * Called when [source] is disposed: a closed tab is a deliberate end,
     * never a transition. It is dropped at once (no retention, no revival),
     * so the service stops unless another tab is still playing.
     */
    fun pageClosed(source: GeckoPageView) {
        main.post {
            // Closing a private/Tor tab (Burn) must not touch the standard
            // tab's background session at all: untracked pages never publish,
            // so the media service is not even refreshed by their close.
            val tracked = controlled === source || guardRef?.get() === source ||
                playing.any { it.get() === source }
            if (!tracked) {
                // A history-only page (played earlier, not controlled
                // now) still leaves the queue when its tab closes.
                // No publish: closing a private/Tor tab must not even
                // refresh the standard tab's media service.
                forgetFromHistory(source)
                return@post
            }
            val wasControlled = controlled === source
            if (pausedRef?.get() === source) pausedRef = null
            if (guardRef?.get() === source) guardRef = null
            if (transitionRef?.get() === source) clearTransition()
            playing.removeAll { it.get() == null || it.get() === source }
            forgetFromHistory(source)
            if (wasControlled && controlled == null) backgroundWanted = false
            publish()
        }
    }

    /**
     * Play or pause the current page's video from the notification or the media session. The tracked
     * state moves to the intended value at once, so the notification built right after a toggle shows
     * the new state; the page's own report then confirms it through [setPlaying].
     */
    fun setPlayback(play: Boolean) {
        main.post {
            // Deliberate transport action: the tab-switch guard must not
            // fight a user/audio-focus pause.
            if (!play) guardRef = null
            val page = controlled
            if (page != null && page.backgroundAudioEligible()) {
                if (play) {
                    playing.removeAll { it.get() == null || it.get() === page }
                    playing.add(WeakReference(page))
                    rememberInHistory(page)
                    if (transitionRef?.get() === page) clearTransition()
                    if (pausedRef?.get() === page) pausedRef = null
                } else {
                    // Deliberate pause: kept as current indefinitely (no
                    // transition timeout) so Play can resume the same tab.
                    clearTransition()
                    pausedRef = WeakReference(page)
                    playing.removeAll { it.get() === page }
                }
                publish()
                maybeRestartService()
                if (play) page.activateForBackground()
                page.mediaPlayback(play)
                if (!play) page.deactivateIfBackground()
            }
        }
    }

    /** The tab paused/retained from the notification, kept so Play resumes it and the title stays. */
    private var pausedRef: WeakReference<GeckoPageView>? = null

    /** The page the notification controls: the playing tab, or the one paused/retained from the notification. */
    val controlled: GeckoPageView?
        get() = current ?: pausedRef?.get()

    fun title(): String = (controlled?.notificationTitle())?.takeIf { it.isNotBlank() } ?: "Oxide Browser"

    fun host(): String = controlled?.notificationHost() ?: ""

    /** Artist line for the notification: site artist, else host. */
    fun artist(): String = controlled?.mediaArtist()?.takeIf { it.isNotBlank() } ?: host()

    fun album(): String = controlled?.mediaAlbum() ?: ""
    fun artwork(): android.graphics.Bitmap? = controlled?.mediaArtwork()
    /** Tab id of the controlled (playing/paused) tab, for tap-to-open. */
    fun controlledTabId(): String = controlled?.tabId() ?: ""
    /** Live page address of the controlled tab (parked-under-Home restore). */
    fun controlledUrl(): String {
        val page = controlled ?: return ""
        val url = page.mediaPageUrl().ifBlank { page.currentAddress() }
        // Never hand an onion address to Home/Now Playing.
        return if (page.isOnionAddress(url)) "" else url
    }
    fun durationMs(): Long = controlled?.mediaDurationMs() ?: -1L
    fun positionMs(): Long = controlled?.mediaPositionMs() ?: -1L
    fun rate(): Float = controlled?.mediaRate() ?: 1f
    fun features(): Long = controlled?.mediaFeatures() ?: 0L

    fun seekTo(positionMs: Long) { main.post { controlled?.mediaSeekTo(positionMs) } }

    /**
     * Next/previous from the notification/lock screen: a track transition
     * is expected, so arm the transition window up front. The notification
     * shows buffering and stays foreground even if the site's pause/
     * navigation reports arrive before the next track's play report.
     */
    fun nextTrack() {
        main.post {
            val page = controlled ?: return@post
            if (backgroundWanted && page.backgroundAudioEligible()) {
                beginTransition(page)
                publish()
            }
            page.mediaNext()
        }
    }

    fun previousTrack() {
        main.post {
            val page = controlled ?: return@post
            if (backgroundWanted && page.backgroundAudioEligible()) {
                beginTransition(page)
                publish()
            }
            page.mediaPrevious()
        }
    }

    /**
     * Stop from the notification: pause, forget the resume target, publish.
     * Deliberate and final — [backgroundWanted] is cleared first, so the
     * pause/stop/navigation/metadata reports that trail a stop can neither
     * retain the tab nor restart the service. Only leaving the app again
     * with a video playing starts a new background session.
     */
    fun stopPlayback() {
        main.post {
            val page = controlled
            // A play report trailing this Stop must not resurrect the
            // notification via the background-play path in setPlaying.
            if (page != null) {
                stoppedRef = WeakReference(page)
                stoppedUntilMs = SystemClock.uptimeMillis() + 10_000L
            }
            backgroundWanted = false
            pausedRef = null
            guardRef = null
            clearTransition()
            playing.clear()
            // Stop auto-removes the page from the queue history.
            forgetFromHistory(page)
            publish()
            page?.mediaStop()
            page?.mediaPlayback(false)
        }
    }

    /** How long a between-tracks gap may last before the notification is released. */
    const val TRANSITION_TIMEOUT_MS = 90_000L

    /** Hard cap on one transition, however often metadata extends it. */
    const val TRANSITION_MAX_MS = 300_000L
}
