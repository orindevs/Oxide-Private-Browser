package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.util.Log
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * One built-in extension that runs a script text from the app in the page's own JavaScript world
 * (engine). This is the GeckoView version of the WebView per-tab page script.
 *
 * [privateAllowed] is the rule that matters: the page rules run in private and onion tabs (as on
 * the old WebView path), while the tweaks do not (as on the old WebView path).
 *
 * Race: the extension registers its script only after its background page connects. A page
 * that starts before then would miss the rules. [whenReady] holds page loads until the extension
 * reports "registered" (see pagescripts.js), with a timeout so a broken extension cannot block the browser.
 */
class PageScriptExtension(
    private val assetDir: String,
    private val app: String,
    private val privateAllowed: Boolean,
) {
    private var port: WebExtension.Port? = null
    private val handler = Handler(Looper.getMainLooper())
    private val waiting = ArrayList<() -> Unit>()
    private var timerSet = false
    private var gaveUp = false
    /** Script texts sent on this connection whose "registered" ack has not arrived yet. */
    private var awaitingAcks = 0
    private val giveUpTimer = Runnable { giveUp() }

    /** True once the extension has registered the last script it was sent, on the current connection. */
    @Volatile
    var ready = false
        private set

    /** Privacy rules failed to register after retries: pages are loading
     *  without them. Surfaced via DebugLog + a global event for Dart UI. */
    @Volatile
    var degraded = false
        private set
    private var registrationRetries = 0

    /** The last script text from the app. Sent again whenever the extension connects. */
    @Volatile
    var code: String = ""
        private set

    fun install(runtime: GeckoRuntime) {
        val controller = runtime.webExtensionController
        try {
            controller.installBuiltIn("resource://android/assets/$assetDir/").accept(
            { extension ->
                if (extension == null) {
                    DebugLog.add("ext", "Page scripts install failed: no extension returned")
                    giveUp()
                } else {
                    if (privateAllowed) {
                        // Page rules must run in private/Tor tabs. A failure is logged, never
                        // swallowed: without this the rules may silently not apply there.
                        allowInPrivate(controller, extension, attempt = 0)
                    } else {
                        // Tweaks ("oxide_tweaks") stay out of private browsing with the
                        // same retry-then-disable, fail-closed restriction as the other built-ins,
                        // instead of a fire-and-forget call whose failure left the state unknown.
                        // The manifest's incognito:"not_allowed" is the belt to this brace.
                        AddonManager.restrictBuiltInFromPrivate(runtime, extension, app)
                    }
                    extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                        override fun onConnect(connected: WebExtension.Port) {
                            synchronized(this@PageScriptExtension) {
                                port = connected
                                ready = false
                                gaveUp = false
                                awaitingAcks = 0
                            }
                            connected.setDelegate(object : WebExtension.PortDelegate {
                                override fun onPortMessage(message: Any, p: WebExtension.Port) {
                                    if (message is JSONObject && message.optString("type") == "registered") {
                                        // pagescripts.js acks {type:"registered", app, ok}. ok:false
                                        // means registration failed or timed out: log and load
                                        // anyway instead of holding every page for the gate timeout.
                                        // A missing ok (older script) counts as success.
                                        onRegistered(message.optBoolean("ok", true))
                                    }
                                }

                                override fun onDisconnect(p: WebExtension.Port) {
                                    synchronized(this@PageScriptExtension) {
                                        if (port === p) port = null
                                        // The next load must gate again until the extension
                                        // reconnects and re-registers; a past timeout must not
                                        // disable gating for the rest of the process.
                                        ready = false
                                        gaveUp = false
                                        awaitingAcks = 0
                                    }
                                }
                            })
                            send(connected)
                        }
                    }, app)
                }
            },
            { error ->
                DebugLog.add("ext", "Page scripts install failed: ${error?.message}")
                // Release gated loads now instead of making each one wait out the timeout.
                giveUp()
            },
        )
        } catch (t: Throwable) {
            DebugLog.add("ext", "$app install threw: ${t.javaClass.simpleName}")
            giveUp()
        }
    }

    private fun allowInPrivate(
        controller: org.mozilla.geckoview.WebExtensionController,
        extension: WebExtension,
        attempt: Int,
    ) {
        try {
            controller.setAllowedInPrivateBrowsing(extension, true).accept(
                { _ -> },
                { error ->
                    if (attempt < MAX_REGISTRATION_RETRIES) {
                        handler.postDelayed({ allowInPrivate(controller, extension, attempt + 1) }, 1000L)
                    } else {
                        DebugLog.add("ext", "$app private-browsing allow failed: ${error?.javaClass?.simpleName}")
                        markDegraded("private_allow_failed")
                    }
                },
            )
        } catch (t: Throwable) {
            if (attempt < MAX_REGISTRATION_RETRIES) {
                handler.postDelayed({ allowInPrivate(controller, extension, attempt + 1) }, 1000L)
            } else {
                DebugLog.add("ext", "$app private-browsing allow threw: ${t.javaClass.simpleName}")
                markDegraded("private_allow_failed")
            }
        }
    }

    /**
     * Replaces the script text (an empty text turns it off) and sends it to the running extension.
     * Until the extension acks this text, [ready] is false and page loads gate again, so a tightened
     * privacy rule is registered before the next document starts.
     */
    @Synchronized
    fun setCode(next: String) {
        if (next == code && port != null) return
        code = next
        ready = false
        gaveUp = false
        port?.let { send(it) }
    }

    /**
     * Runs [action] once this extension has registered its script. If the extension does not answer
     * within [READY_TIMEOUT_MS], the action runs anyway (logged), and later calls run at once.
     */
    fun whenReady(action: () -> Unit) {
        synchronized(this) {
            if (!ready && !gaveUp) {
                waiting.add(action)
                if (!timerSet) {
                    timerSet = true
                    handler.postDelayed(giveUpTimer, READY_TIMEOUT_MS)
                }
                return
            }
        }
        action()
    }

    /** True when the last ack said registration actually succeeded; false after an ok:false ack. */
    @Volatile
    var lastAckOk = true
        private set

    /**
     * One "registered" ack. Ready only when every script text sent on this connection is acked.
     * An ok:false ack still releases gated loads (log-and-load): the script is not
     * registered, so pages load without it rather than not at all, and [lastAckOk] records
     * that. The next setCode/reconnect gates again.
     */
    private fun onRegistered(ok: Boolean) {
        if (!ok && privateAllowed && registrationRetries < MAX_REGISTRATION_RETRIES) {
            // Privacy rules: retry registration instead of failing open at once.
            registrationRetries++
            DebugLog.add("ext", "$app script registration failed; retry $registrationRetries")
            synchronized(this) { if (awaitingAcks > 0) awaitingAcks-- }
            port?.let { send(it) }
            return
        }
        if (!ok) {
            DebugLog.add("ext", "$app script registration failed; loading pages without it")
            if (privateAllowed) markDegraded("registration_failed")
        } else {
            registrationRetries = 0
            degraded = false
        }
        val toRun: List<() -> Unit>
        synchronized(this) {
            lastAckOk = ok
            if (awaitingAcks > 0) awaitingAcks--
            if (awaitingAcks > 0 || port == null) return
            ready = true
            gaveUp = false
            disarmTimer()
            toRun = waiting.toList()
            waiting.clear()
        }
        toRun.forEach { it() }
    }

    private fun markDegraded(reason: String) {
        degraded = true
        DebugLog.add("ext", "$app privacy rules not active: $reason", persist = false)
        runCatching {
            GeckoPageBridge.emitGlobal(
                mapOf("type" to "privacyRulesDegraded", "app" to app, "reason" to reason)
            )
        }
    }

    private fun giveUp() {
        // Privacy rules get bounded re-sends before loads are released.
        if (privateAllowed && !ready && registrationRetries < MAX_REGISTRATION_RETRIES) {
            val target = synchronized(this) { port }
            if (target != null) {
                registrationRetries++
                DebugLog.add("ext", "$app did not register in time; retry $registrationRetries")
                synchronized(this) { timerSet = false; awaitingAcks = 0 }
                send(target)
                synchronized(this) {
                    if (!timerSet) {
                        timerSet = true
                        handler.postDelayed(giveUpTimer, READY_TIMEOUT_MS)
                    }
                }
                return
            }
        }
        val toRun: List<() -> Unit>
        synchronized(this) {
            if (ready || gaveUp) return
            gaveUp = true
            if (privateAllowed) markDegraded("registration_timeout")
            disarmTimer()
            Log.w(TAG, "$app did not register its script within ${READY_TIMEOUT_MS} ms; loading pages anyway")
            toRun = waiting.toList()
            waiting.clear()
        }
        toRun.forEach { it() }
    }

    /** Caller holds the lock. */
    private fun disarmTimer() {
        timerSet = false
        handler.removeCallbacks(giveUpTimer)
    }

    private fun send(target: WebExtension.Port) {
        synchronized(this) { awaitingAcks++ }
        try {
            target.postMessage(JSONObject().put("type", "script").put("code", code))
        } catch (_: Throwable) {
            // The background page went away. It connects again on its next start, and the stored
            // code is sent again then; until then loads gate (bounded by the timeout).
            synchronized(this) {
                if (port === target) port = null
                ready = false
                awaitingAcks = 0
            }
        }
    }

    companion object {
        private const val TAG = "OxidePageScripts"
        const val READY_TIMEOUT_MS = 2000L
        const val MAX_REGISTRATION_RETRIES = 3
    }
}

/** The two page-script extensions. Rules run everywhere; tweaks never run in private tabs. */
object PageScripts {
    val rules = PageScriptExtension("oxide_pagerules", "oxide_pagerules", privateAllowed = true)
    val tweaks = PageScriptExtension("oxide_tweaks", "oxide_tweaks", privateAllowed = false)

    /**
     * Page loads run only after both page-script extensions have registered their scripts, so
     * the first document after a cold start cannot load without the privacy page rules. uBlock is not
     * waited for. The two waits run in parallel under one effective timeout, so a
     * broken extension delays a load by at most READY_TIMEOUT_MS, never forever; an ok:false ack
     * releases the load at once (log-and-load). Once both are registered, later loads run at once.
     *
     * Tor readiness is deliberately not part of this gate: TorRouteExtension.whenReady has no
     * timeout and never fires while Tor is off, so waiting for it here would hang every
     * non-Tor load. The Tor wait lives in GeckoEngine (flushPendingLoad/load), which runs
     * before this gate for Tor tabs, so a Tor document still waits for both, in order.
     *
     * Already-open documents cannot be injected into (contentScripts.register only affects
     * new documents): after a script change they keep the old script until reload. Surfacing
     * that ("applies on reload" / reloading open tabs) is Dart/UI work, not done here.
     */
    fun gate(action: () -> Unit) {
        val remaining = java.util.concurrent.atomic.AtomicInteger(2)
        val step = {
            if (remaining.decrementAndGet() == 0) action()
        }
        rules.whenReady(step)
        tweaks.whenReady(step)
    }
}
