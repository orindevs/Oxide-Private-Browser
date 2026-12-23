package org.oxide.browser

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.WebExtension
import java.util.UUID

/**
 * Installs the built-in "Oxide Tor Route" extension and manages Tor tabs for it
 *.
 *
 * How a Tor tab is registered:
 * 1. A Tor page session gets a random token and a session message delegate.
 * 2. Its first page (about:blank) runs the extension's content script, which asks this app
 * for its token. Only Tor sessions answer.
 * 3. The content script passes the token to the background page, which stores the tab id
 * of that Tor tab. The background then tells this app "registered".
 * 4. Only then does the page load its real address, so no request leaves the tab
 * before it is routed through Tor.
 * 5. When the session closes, this app tells the background "release", and the tab id is removed.
 *
 * socksPort 0 means Tor is not ready, so Tor tabs fail closed.
 * Built-in means no Mozilla signature is needed, because the extension ships in the APK.
 *
 * Readiness is only asserted once the extension acknowledges the config.
 * The acknowledgement is an explicit {"type":"configAck","socksPort":n} message
 * (route.js, cross-batch) or, until that lands, the existing {"type":"resynced"}
 * reply, which route.js only sends after handling a config message. Until the
 * ack arrives the config is re-sent every [CONFIG_RETRY_MS]; if no ack arrives
 * within [ACK_TIMEOUT_MS] the caller is told it failed and Tor tabs stay
 * fail-closed (they are never released into an unacknowledged route).
 *
 * A failed or null install is retried (bounded per episode, and again
 * when a new Tor tab attaches), every install caller is always called back,
 * and pending attachments are keyed by token so releasing a session removes
 * its pending listener instead of leaking it.
 *
 * The session token is only handed out until the background page's
 * first "registered" acknowledgement for that token reaches this app. Later
 * documents in the same Tor tab get {"tor":false} with no token, so a page
 * loaded after registration cannot harvest a live token. (Documents that ask
 * before the acknowledgement still get it: the content script retries on a
 * timer and the acknowledgement is what proves one of those asks landed.)
 * Non-Tor sessions have no session delegate at all, so they still get no
 * reply and no token.
 *
 * Every live Tor token is remembered here, not only unregistered
 * ones. When the background port (re)connects, registrations are treated as
 * unconfirmed until a "resynced" reply reports at least as many Tor tabs as
 * this app has live tokens, or each token re-registers. While any token is
 * unconfirmed the route is not ready (fail closed: app-initiated Tor loads
 * wait, [onReadyChanged] reports the loss, and the existing ack deadline
 * reports [onAckTimeout]), the config is re-sent (carrying the additive
 * "reregister"/"torTabs" fields), and tokens become issuable again so the
 * next document in each Tor tab re-registers it. Residual: the content
 * script of an already-loaded document has stopped asking, so a tab that
 * never navigates again cannot re-register from Kotlin alone; route.js /
 * tor_session.js must re-ask on background restart for that case, and until
 * then the ack deadline tears Tor down rather than routing unregistered.
 */
object TorRouteExtension {
    const val EXTENSION_ID = "oxide-tor-route@oxide.browser"
    private const val NATIVE_APP = "oxide"
    private const val SESSION_APP = "oxide_tor_session"
    private const val INSTALL_URI = "resource://android/assets/oxide_tor_route/"
    private const val CONFIG_RETRY_MS = 500L
    private const val ACK_TIMEOUT_MS = 30_000L // Fresh-install cold Gecko runtime ack took >10s; Tor connected but route timed out
    private const val MAX_INSTALL_ATTEMPTS = 3
    private const val MAX_PENDING_ATTACH = 64
    private const val MAX_WAITING = 256

    private val main = Handler(Looper.getMainLooper())

    /** Port Tor should use; 0 = Tor off. Set by TorProxyManager. */
    @Volatile private var desiredPort = 0
    /** Port the extension has acknowledged; 0 = not acknowledged. Readiness needs acked == desired > 0. */
    @Volatile private var ackedPort = 0
    /**
     * One waiter per key (a page view). A second call from the same key replaces the first, so
     * repeated flushes add no duplicate, and [cancelWhenReady] removes it when the page is disposed.
     * Tor tabs wait here before their first load.
     */
    private val readyWaiters = LinkedHashMap<Any, () -> Unit>()
    @Volatile private var port: WebExtension.Port? = null
    /** Bumped whenever the desired config or the port changes, so stale acks/deadlines are ignored. */
    private var configGeneration = 0
    /** Generation of the last config actually posted to the current port, or -1. */
    private var configSentGeneration = -1
    private var ackCallback: ((Boolean) -> Unit)? = null
    private var retryScheduled = false
    private var ackDeadline: Runnable? = null

    /**
     * Called on the main thread when an acknowledged route is lost (port dropped)
     * or regained. Not called for an intentional [setSocksPort] of 0.
     * TorProxyManager uses it to keep its status/proxy state consistent.
     */
    @Volatile var onReadyChanged: ((Boolean) -> Unit)? = null
    /** Called on the main thread when a lost route is not re-acknowledged in time. */
    @Volatile var onAckTimeout: (() -> Unit)? = null

    private var runtimeRef: GeckoRuntime? = null
    private var installInFlight = false
    private var installAttempts = 0
    private val installCallbacks = mutableListOf<(Boolean) -> Unit>()
    /** The installed extension; session-level messaging is attached to it. */
    private var installed: WebExtension? = null
    /** Session attachments waiting for the install, keyed by token so release can remove them. */
    private val pendingAttach = LinkedHashMap<String, (WebExtension) -> Unit>()
    /** Token -> callback that opens the page once the background has registered the tab. */
    private val waiting = LinkedHashMap<String, () -> Unit>()
    /** Every live Tor session token (attached, not yet released). Guarded by `this`. */
    private val activeTokens = LinkedHashSet<String>()
    /** Tokens whose registration the current background page has acknowledged. Guarded by `this`. */
    private val registeredTokens = LinkedHashSet<String>()
    /**
     * Live tokens whose registration is unconfirmed after a background (re)connect.
     * Non-empty means not ready, however the config acknowledgement stands. Guarded by `this`.
     */
    private val awaitingReregistration = LinkedHashSet<String>()
    /** The current desired port was acknowledged by the current port, registrations aside. Guarded by `this`. */
    private var configAcked = false

    /**
     * True while Tor is starting, connected, or recovering its route. The shared native
     * "Tor is on" test for fetchers that must not go direct: the Dart-pushed
     * flag covers startTor.stopTor, and the route/proxy state covers any path that starts
     * Tor without going through that flag.
     */
    fun isTorActive(): Boolean =
        OxideNativeFlags.torRunning || desiredPort > 0 || TorProxyManager.proxyActive ||
            TorProxyManager.live?.status?.running == true

    /**
     * Installs the extension once per runtime. Safe to call again: if it is already
     * installed [onResult] runs at once with true; if an install is in flight the
     * callback is queued; a failed episode is retried by the next call (or Tor tab).
     * [onResult] always runs exactly once, on the main thread.
     */
    fun install(runtime: GeckoRuntime, onResult: (Boolean) -> Unit = {}) {
        var start = false
        synchronized(this) {
            runtimeRef = runtime
            if (installed != null) {
                main.post { onResult(true) }
                return
            }
            installCallbacks.add(onResult)
            if (!installInFlight) {
                installInFlight = true
                installAttempts = 0
                start = true
            }
        }
        if (start) attemptInstall(runtime)
    }

    private fun attemptInstall(runtime: GeckoRuntime) {
        synchronized(this) { installAttempts++ }
        try {
            runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        // A null extension used to wedge every Tor tab forever.
                        handleInstallFailure(runtime, "null extension")
                    } else {
                        val callbacks: List<(Boolean) -> Unit>
                        val pending: List<(WebExtension) -> Unit>
                        synchronized(this) {
                            installed = extension
                            installInFlight = false
                            installAttempts = 0
                            callbacks = installCallbacks.toList()
                            installCallbacks.clear()
                            pending = pendingAttach.values.toList()
                            pendingAttach.clear()
                        }
                        // Delegate first, so a port connecting during the drain is not missed.
                        try {
                            extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                                override fun onConnect(connected: WebExtension.Port) {
                                    attach(connected)
                                }
                            }, NATIVE_APP)
                        } catch (t: Throwable) {
                            DebugLog.add("ext", "Tor route delegate failed: ${t.message}")
                        }
                        // One bad listener must not block the rest.
                        pending.forEach { listener ->
                            try { listener(extension) } catch (_: Throwable) { }
                        }
                        callbacks.forEach { cb -> main.post { cb(true) } }
                    }
                },
                { error -> handleInstallFailure(runtime, error?.message) },
            )
        } catch (t: Throwable) {
            handleInstallFailure(runtime, t.message)
        }
    }

    /** Bounded retry with backoff; after the last attempt every queued caller gets false. Pending tabs are kept (capped, release-removable) for the next episode. */
    private fun handleInstallFailure(runtime: GeckoRuntime, message: String?) {
        DebugLog.add("ext", "Tor route install failed: $message")
        var callbacks: List<(Boolean) -> Unit>? = null
        var retryDelayMs = 0L
        var alreadyInstalled = false
        synchronized(this) {
            if (installed != null) {
                alreadyInstalled = true
            } else if (installAttempts < MAX_INSTALL_ATTEMPTS) {
                retryDelayMs = 1_000L * installAttempts
            } else {
                installInFlight = false
                callbacks = installCallbacks.toList()
                installCallbacks.clear()
            }
        }
        if (alreadyInstalled) return
        if (callbacks == null) {
            main.postDelayed({
                val again = synchronized(this) { installInFlight && installed == null }
                if (again) attemptInstall(runtime)
            }, retryDelayMs)
        } else {
            callbacks.forEach { cb -> main.post { cb(false) } }
        }
    }

    /** Retries a failed install episode when a Tor tab needs the extension. Caller holds the lock. */
    private fun maybeRetryInstallLocked() {
        val runtime = runtimeRef ?: return
        if (installed != null || installInFlight) return
        installInFlight = true
        installAttempts = 0
        main.post { attemptInstall(runtime) }
    }

    /**
     * Called when the Tor SOCKS port is ready (> 0) or Tor is off (0).
     * For a positive port, [onAck] runs on the main thread with true only once the
     * extension acknowledges that exact port, or false if no ack arrives within
     * [ACK_TIMEOUT_MS]. Setting 0 (or a newer port) supersedes a pending [onAck]
     * without calling it. Tor tabs are released only on acknowledgement.
     */
    @Synchronized
    fun setSocksPort(value: Int, onAck: (Boolean) -> Unit = {}) {
        val normalized = if (value in 1..65535) value else 0
        if (normalized > 0 && normalized == desiredPort && ackedPort == normalized && port != null &&
            awaitingReregistration.isEmpty()
        ) {
            main.post { onAck(true) }
            return
        }
        desiredPort = normalized
        configGeneration++
        ackedPort = 0
        configAcked = false
        ackCallback = if (normalized > 0) onAck else null
        if (normalized == 0) {
            cancelAckDeadlineLocked()
            sendConfigLocked()
        } else {
            sendConfigLocked()
            scheduleConfigRetryLocked()
            scheduleAckDeadlineLocked()
        }
    }

    /**
     * True only while the extension has acknowledged the current SOCKS port and every live
     * Tor tab's registration is confirmed, so Tor tabs may load.
     */
    fun isReady(): Boolean =
        desiredPort > 0 && ackedPort == desiredPort && port != null &&
            synchronized(this) { awaitingReregistration.isEmpty() }

    /** Runs [action] on the main thread once the route is acknowledged, at once if it already is. */
    @Synchronized
    fun whenReady(key: Any, action: () -> Unit) {
        if (isReady()) {
            main.post(action)
        } else {
            readyWaiters[key] = action
            maybeRetryInstallLocked()
        }
    }

    /** How many extension waits are pending (readiness waiters, tab attaches, token waits). Count only. */
    @Synchronized
    fun pendingCount(): Int =
        readyWaiters.size + waiting.size + pendingAttach.size + awaitingReregistration.size

    /** Removes the waiter for [key], if any. Called when its page view is disposed. */
    @Synchronized
    fun cancelWhenReady(key: Any) {
        readyWaiters.remove(key)
    }

    /**
     * Makes [session] a Tor tab. [onRegistered] runs once the extension has registered
     * the tab, which is when the real address may load. Returns the token.
     */
    fun attachTorSession(session: GeckoSession, onRegistered: () -> Unit): String {
        val token = UUID.randomUUID().toString()
        val listener = { extension: WebExtension ->
            session.webExtensionController.setMessageDelegate(extension, object : WebExtension.MessageDelegate {
                override fun onConnect(connected: WebExtension.Port) {
                    // Hand the token out only until its first acknowledged
                    // registration. After that (and once the session is released) the
                    // answer is tor:false with no token, which tor_session.js ignores.
                    // A token awaiting re-registration is issuable again, so the
                    // next document in the tab can re-register it after a background restart.
                    val issuable = synchronized(TorRouteExtension) {
                        token in activeTokens && token !in registeredTokens
                    }
                    try {
                        connected.postMessage(
                            if (issuable) JSONObject().put("tor", true).put("token", token)
                            else JSONObject().put("tor", false),
                        )
                    } catch (_: Throwable) {
                        // The page went away before the reply. The next attempt gets a new port.
                    }
                }
            }, SESSION_APP)
        }
        val ext: WebExtension?
        synchronized(this) {
            activeTokens.add(token)
            // A tab opened while earlier registrations are unconfirmed joins the wait:
            // readiness must not return before this tab is registered either.
            if (awaitingReregistration.isNotEmpty()) awaitingReregistration.add(token)
            waiting[token] = onRegistered
            while (waiting.size > MAX_WAITING) waiting.remove(waiting.keys.first())
            ext = installed
            if (ext == null) {
                pendingAttach[token] = listener
                // Cap: evict the oldest pending tab (it stays fail-closed and times out)
                // rather than growing without bound while install keeps failing.
                while (pendingAttach.size > MAX_PENDING_ATTACH) {
                    val eldest = pendingAttach.keys.first()
                    pendingAttach.remove(eldest)
                    waiting.remove(eldest)
                }
                maybeRetryInstallLocked()
            }
        }
        if (ext != null) {
            try { listener(ext) } catch (_: Throwable) { }
        }
        return token
    }

    /** Called when a Tor session closes. The extension removes its tab id. */
    @Synchronized
    fun releaseTorSession(token: String) {
        waiting.remove(token)
        pendingAttach.remove(token)
        activeTokens.remove(token)
        registeredTokens.remove(token)
        awaitingReregistration.remove(token)
        sendLocked(JSONObject().put("type", "release").put("token", token))
        // Closing the last unconfirmed tab can complete a held acknowledgement.
        maybeAckLocked()
    }

    private fun attach(connected: WebExtension.Port) {
        synchronized(this) {
            val wasAcked = ackedPort > 0
            port = connected
            // A fresh background page starts with socksPort 0 until it handles our config.
            ackedPort = 0
            configAcked = false
            configGeneration++
            configSentGeneration = -1
            // A reconnect may be a restarted background page that lost every
            // Tor tab registration. Treat them all as unconfirmed (tokens issuable
            // again, route not ready) until "resynced" reports them all present or
            // each tab re-registers. A mere port flap reconciles on that resync.
            registeredTokens.clear()
            awaitingReregistration.clear()
            awaitingReregistration.addAll(activeTokens)
            if (wasAcked && desiredPort > 0) {
                val notify = onReadyChanged
                if (notify != null) main.post { notify(false) }
            }
        }
        connected.setDelegate(object : WebExtension.PortDelegate {
            override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                val json = message as? JSONObject ?: return
                // Temporary debug log (DebugLog.kt): proxy errors reported by route.js.
                if (json.optString("type") == "proxyError") {
                    DebugLog.add("proxy", json.optString("message", "unknown error"))
                    return
                }
                // Counts of tabless requests, no addresses. Memory only: they may describe
                // private contexts, so they never reach the file.
                if (json.optString("type") == "tabless") {
                    val counts = json.optJSONObject("counts")
                    if (counts != null) {
                        val keys = counts.keys()
                        while (keys.hasNext()) {
                            val key = keys.next()
                            DebugLog.add("route", "tabless ${key} count=${counts.optInt(key)}", persist = false)
                        }
                    }
                    return
                }
                // Explicit config acknowledgement (route.js cross-batch change).
                // It only completes readiness once registrations are confirmed too.
                if (json.optString("type") == "configAck") {
                    synchronized(TorRouteExtension) {
                        if (sender === port && desiredPort > 0 && json.optInt("socksPort", -1) == desiredPort) {
                            configAcked = true
                            maybeAckLocked()
                        }
                    }
                    return
                }
                // The extension pruned its Tor tab ids after a reconnect.
                // route.js sends this only after handling a config message, so until the
                // explicit configAck lands it doubles as the config acknowledgement.
                // Its Tor-tab count also reconciles registrations. Fewer Tor tabs
                // than this app has live tokens means a restarted background page lost
                // registrations: stay not-ready, keep tokens issuable, re-send the config,
                // and let the ack deadline fail closed if they never re-register.
                if (json.optString("type") == "resynced") {
                    DebugLog.add("route", "resynced tor tabs=${json.optInt("tor")}", persist = false)
                    synchronized(TorRouteExtension) {
                        if (sender !== port) return@synchronized
                        val reported = json.optInt("tor", -1)
                        if (reported >= activeTokens.size) {
                            // Every live tab is registered in this background page.
                            registeredTokens.clear()
                            registeredTokens.addAll(activeTokens)
                            awaitingReregistration.clear()
                        } else {
                            // Only tokens re-registered since the reconnect are confirmed;
                            // the rest stay unconfirmed and issuable.
                            awaitingReregistration.clear()
                            awaitingReregistration.addAll(activeTokens - registeredTokens)
                            if (ackedPort > 0 && desiredPort > 0) {
                                // Registrations were lost after readiness was asserted.
                                ackedPort = 0
                                val notify = onReadyChanged
                                if (notify != null) main.post { notify(false) }
                                scheduleConfigRetryLocked()
                                scheduleAckDeadlineLocked()
                            }
                        }
                        if (desiredPort > 0 && configSentGeneration == configGeneration) {
                            configAcked = true
                            maybeAckLocked()
                        }
                    }
                    return
                }
                if (json.optString("type") != "registered") return
                val token = json.optString("token")
                val callback = synchronized(TorRouteExtension) {
                    if (token in activeTokens) {
                        registeredTokens.add(token)
                        awaitingReregistration.remove(token)
                    }
                    val cb = waiting.remove(token)
                    // The last re-registration can complete a held acknowledgement.
                    maybeAckLocked()
                    cb
                }
                if (callback != null) main.post { callback() }
            }

            override fun onDisconnect(disconnected: WebExtension.Port) {
                synchronized(TorRouteExtension) {
                    if (port === disconnected) {
                        port = null
                        onPortLostLocked()
                    }
                }
            }
        })
        synchronized(this) {
            if (port === connected) {
                sendConfigLocked()
                if (desiredPort > 0) {
                    scheduleConfigRetryLocked()
                    scheduleAckDeadlineLocked()
                }
            }
        }
    }

    /**
     * Completes readiness when the config is acknowledged and no registration is
     * unconfirmed. Caller holds the lock.
     */
    private fun maybeAckLocked() {
        if (desiredPort > 0 && configAcked && awaitingReregistration.isEmpty()) {
            onConfigAckedLocked()
        }
    }

    /** The extension acknowledged the desired port: release waiters. Caller holds the lock. */
    private fun onConfigAckedLocked() {
        if (ackedPort == desiredPort) return
        if (awaitingReregistration.isNotEmpty()) return
        ackedPort = desiredPort
        cancelAckDeadlineLocked()
        val cb = ackCallback
        ackCallback = null
        val waiters = readyWaiters.values.toList()
        readyWaiters.clear()
        val notify = onReadyChanged
        main.post {
            cb?.invoke(true)
            notify?.invoke(true)
            waiters.forEach { it() }
        }
    }

    /** The native port dropped or a send failed. Fail closed and keep re-sending on reconnect. Caller holds the lock. */
    private fun onPortLostLocked() {
        val wasAcked = ackedPort > 0
        ackedPort = 0
        configAcked = false
        configSentGeneration = -1
        // Registrations are unconfirmed until the next port's resync;
        // tokens are issuable again meanwhile so a navigating tab re-registers.
        registeredTokens.clear()
        awaitingReregistration.clear()
        awaitingReregistration.addAll(activeTokens)
        if (desiredPort <= 0) return
        configGeneration++
        scheduleConfigRetryLocked()
        scheduleAckDeadlineLocked()
        if (wasAcked) {
            val notify = onReadyChanged
            if (notify != null) main.post { notify(false) }
        }
    }

    /** Posts the current config to the current port. Returns false if there is no usable port. Caller holds the lock. */
    private fun sendConfigLocked(): Boolean =
        sendLocked(
            JSONObject().put("type", "config").put("socksPort", desiredPort)
                // Additive: how many Tor tabs this app believes are live, and
                // whether registrations are unconfirmed. Current route.js ignores both;
                // a future route.js can re-ask its sessions when "reregister" is true.
                .put("torTabs", activeTokens.size)
                .put("reregister", awaitingReregistration.isNotEmpty()),
        ).also { sent ->
            if (sent) configSentGeneration = configGeneration
        }

    /** Caller holds the lock. */
    private fun sendLocked(message: JSONObject): Boolean {
        val current = port ?: return false
        return try {
            current.postMessage(message)
            true
        } catch (_: Throwable) {
            // The extension went away. It treats a dropped port as Tor off (fail closed).
            if (port === current) {
                port = null
                onPortLostLocked()
            }
            false
        }
    }

    /** Re-sends the config until it is acknowledged. Caller holds the lock. */
    private fun scheduleConfigRetryLocked() {
        if (retryScheduled || desiredPort <= 0 || ackedPort == desiredPort) return
        retryScheduled = true
        main.postDelayed({
            synchronized(this) {
                retryScheduled = false
                if (desiredPort > 0 && ackedPort != desiredPort) {
                    sendConfigLocked()
                    scheduleConfigRetryLocked()
                }
            }
        }, CONFIG_RETRY_MS)
    }

    /** Fails the pending ack (or reports a lost route) if no ack arrives in time. Caller holds the lock. */
    private fun scheduleAckDeadlineLocked() {
        cancelAckDeadlineLocked()
        val generation = configGeneration
        val runnable = Runnable {
            synchronized(this) {
                if (generation != configGeneration) return@synchronized
                ackDeadline = null
                if (desiredPort <= 0 || ackedPort == desiredPort) return@synchronized
                val cb = ackCallback
                ackCallback = null
                if (cb != null) {
                    main.post { cb(false) }
                } else {
                    val notify = onAckTimeout
                    if (notify != null) main.post { notify() }
                }
            }
        }
        ackDeadline = runnable
        main.postDelayed(runnable, ACK_TIMEOUT_MS)
    }

    private fun cancelAckDeadlineLocked() {
        ackDeadline?.let { main.removeCallbacks(it) }
        ackDeadline = null
    }
}
