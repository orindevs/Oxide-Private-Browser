package org.oxide.browser

import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * Installs the built-in "Oxide Shield" extension (gap G2). For every request
 * the extension asks [engine], the app's own filter engine (the same one the old WebView path used),
 * whether to block it. Works on all sites.
 */
object ShieldExtension {
    const val EXTENSION_ID = "oxide-shield@oxide.browser"
    private const val NATIVE_APP = "oxide"
    private const val INSTALL_URI = "resource://android/assets/oxide_shield/"

    /**
     * Set by MainActivity once the filter engine exists. While it is null, subresource requests are
     * blocked rather than allowed: this extension is the shield's enforcement point, and a missing
     * engine must fail closed, not silently turn every protection off. Main-frame loads still pass.
     */
    @Volatile
    var engine: ShieldFilterEngine? = null

    /** True once the built-in extension installed. False (with [installFailed]) means shields are not enforcing. */
    @Volatile
    var installed: Boolean = false
        private set

    /** True when installing the shield extension failed after a retry. Surfaced for the UI/debug log. */
    @Volatile
    var installFailed: Boolean = false
        private set

    private var installAttempts = 0
    private val installHandler = Handler(Looper.getMainLooper())

    private const val CONFIG_APP = "oxide_shield_config"
    @Volatile
    private var configPort: WebExtension.Port? = null
    @Volatile
    private var cookieBehavior: String = "reject_third_party"
    @Volatile
    private var gpcOn: Boolean = true
    private var liteOn: Boolean = false

    fun install(runtime: GeckoRuntime) {
        if (installed) return
        installAttempts++
        runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
            { extension ->
                if (extension == null) {
                    onInstallFailure(runtime, "no extension returned")
                } else {
                    installed = true
                    installFailed = false
                    extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                        override fun onMessage(
                            nativeApp: String,
                            message: Any,
                            sender: WebExtension.MessageSender,
                        ): GeckoResult<Any>? {
                            val started = android.os.SystemClock.elapsedRealtime()
                            val reply = decide(message)
                            // Blocked counter (on GeckoView): the page address goes to the app, which
                            // matches it to open tabs. Only a block is reported, never an allowed request.
                            // A decision that settles after the JS deadline (deadlineMs in the
                            // payload) was not applied — the request went through — so it must not be
                            // counted. The reply is still returned; JS has already moved on.
                            val msgType = (message as? JSONObject)?.optString("type").orEmpty()
                            val isNetwork = msgType.isEmpty() || msgType == "request"
                            val page = (message as? JSONObject)?.optString("pageUrl").orEmpty()
                            if (isNetwork && reply is JSONObject && reply.optBoolean("blocked") && page.isNotEmpty() &&
                                !pastDeadline(message, started)
                            ) {
                                val blockedHost = engine?.extractHost((message as? JSONObject)?.optString("url").orEmpty()).orEmpty()
                                emitBlocked(page, blockedHost, sender, reply.optString("reason"))
                            }
                            if (isNetwork && reply is JSONObject && !reply.optBoolean("blocked")) {
                                val cname = cnameCheck(message, started, sender)
                                if (cname != null) return cname
                            }
                            logIfSlow(started)
                            return GeckoResult.fromValue(reply)
                        }
                    }, NATIVE_APP)
                    // Config port: the extension asks for settings it applies (cookie mode).
                    extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                        override fun onConnect(port: WebExtension.Port) {
                            synchronized(this@ShieldExtension) { configPort = port }
                            // The shield reports whether it turned WebRTC off. Only the outcome is logged.
                            port.setDelegate(object : WebExtension.PortDelegate {
                                override fun onPortMessage(message: Any, p: WebExtension.Port) {
                                    val json = message as? org.json.JSONObject ?: return
                                    if (json.optString("type") == "shieldTimeout") {
                                        // Shield.js reports deadline expiries throttled as
                                        // {type:"shieldTimeout", count, deadlineMs} (first, then every
                                        // 100th). Log counts only, throttled again here so a misbehaving
                                        // sender cannot flood the log. No address is in the message.
                                        logShieldTimeout(json.optLong("count", -1), json.optLong("deadlineMs", -1))
                                    }
                                    if (json.optString("type") == "webrtc") {
                                        val applied = json.optBoolean("applied")
                                        val reason = json.optString("reason").ifEmpty { "ok" }
                                        DebugLog.add("shield", "WebRTC off applied=$applied ($reason)")
                                    }
                                }

                                override fun onDisconnect(p: WebExtension.Port) {
                                    // Clear only if this is still the current port, so a stale
                                    // disconnect cannot drop a newer connection. The stored cookie
                                    // mode/GPC values are re-sent on the next connect, so no update
                                    // made while disconnected is lost.
                                    synchronized(this@ShieldExtension) {
                                        if (configPort === p) configPort = null
                                    }
                                }
                            })
                            sendCookieBehavior()
                            sendGpc(); sendLite()
                        }
                    }, CONFIG_APP)
                }
            },
            { error -> onInstallFailure(runtime, error?.message ?: "install error") },
        )
    }

    /**
     * A failed shield install is never silent: it is logged, exposed in [installFailed], and retried
     * once. Until it succeeds, cookie mode, GPC, WebRTC-off, and request blocking are not enforcing,
     * so the failure must be visible instead of presenting shields as on.
     */
    private fun onInstallFailure(runtime: GeckoRuntime, reason: String) {
        installed = false
        DebugLog.add("shield", "Shield extension install failed (attempt $installAttempts): $reason")
        if (installAttempts < MAX_INSTALL_ATTEMPTS) {
            installHandler.postDelayed({ install(runtime) }, INSTALL_RETRY_MS)
        } else {
            installFailed = true
        }
    }

    private const val MAX_INSTALL_ATTEMPTS = 2
    private const val INSTALL_RETRY_MS = 2000L

    /** Cookie mode from Settings. "all" rejects every cookie, "trackers" rejects tracker cookies, otherwise third-party cookies are rejected. */
    @Synchronized
    fun setCookieMode(mode: String) {
        cookieBehavior = when (mode) {
            "all" -> "reject_all"
            "trackers" -> "reject_trackers"
            else -> "reject_third_party"
        }
        sendCookieBehavior()
    }

    /** Global Privacy Control from Settings. Sent as a header on page loads, as the old WebView path does. */
    @Synchronized
    fun setGpc(on: Boolean) {
        gpcOn = on
        sendGpc()
    }

    @Synchronized
    fun setLiteMode(on: Boolean) { liteOn = on; sendLite() }
    @Synchronized
    private fun sendLite() {
        val port = configPort ?: return
        try { port.postMessage(JSONObject().put("type", "lite").put("on", liteOn)) }
        catch (_: Throwable) { if (configPort === port) configPort = null }
    }
    @Synchronized
    private fun sendGpc() {
        val port = configPort ?: return
        try {
            port.postMessage(JSONObject().put("type", "gpc").put("on", gpcOn))
        } catch (_: Throwable) {
            if (configPort === port) configPort = null
        }
    }

    @Synchronized
    private fun sendCookieBehavior() {
        val port = configPort ?: return
        try {
            port.postMessage(JSONObject().put("type", "cookies").put("behavior", cookieBehavior))
        } catch (_: Throwable) {
            if (configPort === port) configPort = null
        }
    }

    private val main = Handler(Looper.getMainLooper())
    /**
     * A fixed pool with a bounded queue. Lookups past the queue are dropped (the request is
     * allowed), so a slow resolver cannot grow the thread count without limit.
     */
    private val cnameWorkers = java.util.concurrent.ThreadPoolExecutor(
        4, 4, 30L, java.util.concurrent.TimeUnit.SECONDS,
        java.util.concurrent.LinkedBlockingQueue<Runnable>(32),
        java.util.concurrent.ThreadPoolExecutor.AbortPolicy(), // Abort, not Discard: a silently dropped lookup would leave the host in cnameInFlight forever
    )

    /** The longest a request waits for its CNAME answer. Past it the request is allowed (fail open). */
    private const val CNAME_WAIT_MS = 300L

    /** Hosts with a DNS lookup already running. A second request for the same host starts no second lookup. */
    private val cnameInFlight = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    /** Logs a shield request (filter or CNAME check) that took more than 150 ms: the time only, never an address. Memory only. */
    private fun logIfSlow(started: Long) {
        val ms = android.os.SystemClock.elapsedRealtime() - started
        if (ms > 150) DebugLog.add("shield", "[shield] slow_req ms=$ms", persist = false)
    }

    /**
     * CNAME-cloaked trackers. A third-party subresource whose DNS alias chain reaches a blocked
     * domain is blocked, as the old WebView path did. the answer is never waited for longer than
     * [CNAME_WAIT_MS]. A known answer is used at once. Otherwise the reply is allowed at the cap, and the lookup
     * keeps running on a worker so the next request to this host is checked. Returns null when the check does not
     * apply (the normal reply is used).
     */
    private fun cnameCheck(message: Any, started: Long, sender: WebExtension.MessageSender): GeckoResult<Any>? {
        val json = message as? JSONObject ?: return null
        val filter = engine ?: return null
        if (!OxideNativeFlags.cnameCloaking || !filter.enabled) return null
        // uBlock stand-down: uBlock does its own CNAME uncloaking; no DNS
        // lookup leaves the device for a check whose answer would be ignored.
        if (filter.standDownActive()) return null
        // No lookup while Tor runs, while encrypted DNS is OFF (the only lookup path is DoH to the
        // user's chosen provider; there is no cleartext-DNS fallback), or for a PRIVATE session.
        // Those cases are allowed without a lookup, and no hostname leaves the device.
        if (TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns) return null
        if (privateSession(sender)) return null
        if (json.optString("requestType") == "main_frame") return null
        val pageHost = filter.extractHost(json.optString("pageUrl")) ?: return null
        val host = filter.extractHost(json.optString("url")) ?: return null
        if (host.isEmpty() || NavigationPolicy.sameSite(host, pageHost)) return null
        val page = json.optString("pageUrl")
        fun isBlocked(chain: List<String>): Boolean =
            chain.any { filter.evaluate("https://$it/", false, pageHost, page).blocked }

        CnameResolver.cachedChain(host)?.let { chain ->
            val blocked = isBlocked(chain)
            if (blocked && !pastDeadline(message, started)) emitBlocked(page, host, sender, "cname")
            logIfSlow(started)
            return GeckoResult.fromValue<Any>(JSONObject().put("blocked", blocked))
        }

        val out = GeckoResult<Any>()
        val settled = java.util.concurrent.atomic.AtomicBoolean(false)
        val settle = { blocked: Boolean ->
            if (settled.compareAndSet(false, true)) {
                // A CNAME block that lands after the JS deadline was not applied; do not count it.
                if (blocked && !pastDeadline(message, started)) emitBlocked(page, host, sender, "cname")
                logIfSlow(started)
                out.complete(JSONObject().put("blocked", blocked))
            }
        }
        // Fail open at the cap: the request is allowed when the answer is not ready in time.
        main.postDelayed({ settle(false) }, CNAME_WAIT_MS)
        if (cnameInFlight.add(host)) {
            try {
                cnameWorkers.execute {
                    val blocked = try {
                        isBlocked(CnameResolver.chainFor(host))
                    } catch (e: Exception) {
                        false
                    } finally {
                        cnameInFlight.remove(host)
                    }
                    main.post { settle(blocked) }
                }
            } catch (e: java.util.concurrent.RejectedExecutionException) {
                cnameInFlight.remove(host)
            }
        }
        return out
    }

    /**
     * True when the request came from a PRIVATE GeckoView session. If the session is unknown, the
     * request is treated as private (no lookup). Only the flag is read, never the URL.
     */
    private fun privateSession(sender: WebExtension.MessageSender): Boolean {
        return try {
            sender.session?.settings?.usePrivateMode ?: true
        } catch (e: Exception) {
            true
        }
    }

    /**
     * True when this decision settled after the deadline shield.js gave up at
     * (`deadlineMs` in the payload, 500 ms). Such a block was never applied, so the
     * blocked counter must not claim it. No deadline in the payload (older shield.js)
     * means no suppression. The clock starts when the message reaches Kotlin, a little
     * after the JS timer starts, so this is conservative: it never suppresses a block
     * that was applied, and the JS `shieldTimeout` report covers the residual gap.
     */
    private fun pastDeadline(message: Any, started: Long): Boolean {
        val deadlineMs = (message as? JSONObject)?.optLong("deadlineMs", -1) ?: -1
        if (deadlineMs <= 0) return false
        return android.os.SystemClock.elapsedRealtime() - started > deadlineMs
    }

    /** Last shieldTimeout count logged, for throttling. */
    @Volatile
    private var lastTimeoutLogged: Long = 0

    /** Logs a shield deadline expiry: counts only, at most the first and every 100th (mirrors shield.js). */
    private fun logShieldTimeout(count: Long, deadlineMs: Long) {
        val safeCount = count.coerceIn(0, 1_000_000_000)
        val safeDeadline = deadlineMs.coerceIn(0, 60_000)
        synchronized(this) {
            if (safeCount > 1 && safeCount % 100 != 0L) return
            if (safeCount == lastTimeoutLogged) return
            lastTimeoutLogged = safeCount
        }
        DebugLog.add("shield", "shield decision deadline expired count=$safeCount deadlineMs=$safeDeadline", persist = false)
    }

    /**
     * One blocked-counter event. Carries the top-level page address (`url`, also as
     * `pageUrl`), the blocked host, and `privateMode` when the sender session is known
     * ( Dart can at least refuse to attribute a private-mode block to a standard
     * tab). It cannot carry the Dart tab id: shield.js has no Dart tab identity (the
     * webRequest `tabId` is Gecko's internal id, not Dart's); the Dart tab id/kind are
     * resolved from `sender.session` via TabManager.tabIdentityForSession (
     * integration) and preserved by GeckoPageBridge.emitGlobal. Null when no open tab
     * owns the session; Dart then falls back to single-match attribution.
     */
    private fun emitBlocked(page: String, blockedHost: String, sender: WebExtension.MessageSender, reason: String = "") {
        val privateMode: Boolean? = try {
            sender.session?.settings?.usePrivateMode
        } catch (_: Exception) {
            null
        }
        val identity = try {
            sender.session?.let { TabManager.tabIdentityForSession(it) }
        } catch (_: Exception) {
            null
        }
        val event = mapOf<String, Any?>(
            "type" to "blocked",
            "url" to page,
            "pageUrl" to page,
            "host" to blockedHost,
            "blockedHost" to blockedHost,
            "reason" to reason,
            "privateMode" to privateMode,
            "tabId" to (identity?.first ?: ""),
            "tabKind" to identity?.second,
        )
        GeckoPageBridge.emitGlobal(event)
        // Same deadline-checked, tab-identified event on the shield_events channel Dart
        // uses for recent-blocked/stats (previously a separate engine callback with
        // neither deadline suppression nor tab identity).
        engine?.onBlocked?.invoke(event)
    }

    /**
     * Decision for one native message from the extension. Three message
     * shapes share the "oxide" channel (protocol with shield.js):
     * - network (no type, or type="request"):
     * in {url, pageUrl, requestType, deadlineMs}
     * out {blocked, reason, redirect?, csp?, removeparam?}
     * removeparam is a param-name array, or a rewritten-URL string.
     * redirect present means shield.js answers redirectUrl instead of
     * cancel; blocked still reports the block for the counter.
     * - cosmetic: in {type:"cosmetic", url, pageUrl, topUrl}
     * out {hide:[selector..], style, injectedScript, generichide, exceptions:[..]}
     * - generic selectors: in {type:"hiddenSelectors", url, classes, ids, exceptions:}
     * out {selectors:[..]}
     * The type branch comes first: a cosmetic message also carries a url and
     * must never be treated as a shield request. Every path fails open.
     * URLs/classes/ids from these messages are never logged.
     *
     * With no engine set yet, subresources fail closed (blocked) and
     * main-frame loads pass, so a missing engine can never silently mean
     * "allow everything" while the UI presents shields as on. Cosmetics fail
     * open (no hiding) in that state: hiding is not the enforcement point.
     */
    fun decide(message: Any): Any {
        val json = message as? JSONObject ?: return JSONObject().put("blocked", false)
        return when (json.optString("type")) {
            "cosmetic" -> cosmeticReply(json)
            "hiddenSelectors" -> hiddenSelectorsReply(json)
            else -> networkReply(json)
        }
    }

    private fun networkReply(json: JSONObject): Any {
        val reply = JSONObject().put("blocked", false)
        val url = json.optString("url")
        if (url.isEmpty()) return reply
        val requestType = json.optString("requestType")
        val isMainFrame = requestType == "main_frame"
        val filter = engine ?: return reply.put("blocked", !isMainFrame)
        val pageHost = filter.extractHost(json.optString("pageUrl"))
        // Pass the full page address so the shield exception can match host:port keys.
        val decision = filter.evaluate(url, isMainFrame, pageHost, json.optString("pageUrl"), requestType)
        reply.put("blocked", decision.blocked).put("reason", decision.reason ?: "")
        decision.redirect?.let { reply.put("redirect", it) }
        decision.csp?.let { reply.put("csp", it) }
        when {
            decision.rewrittenUrl != null -> reply.put("removeparam", decision.rewrittenUrl)
            decision.removeParams.isNotEmpty() ->
                reply.put("removeparam", JSONArray(decision.removeParams))
        }
        return reply
    }

    private fun emptyCosmetic(): JSONObject = JSONObject()
        .put("hide", JSONArray())
        .put("style", "")
        .put("injectedScript", "")
        .put("generichide", true)
        .put("exceptions", JSONArray())
        .put("procedural", JSONArray())

    private fun cosmeticReply(json: JSONObject): Any {
        val filter = engine ?: return emptyCosmetic()
        val url = json.optString("url").ifEmpty { json.optString("pageUrl") }
        if (url.isEmpty()) return emptyCosmetic()
        // Shields off for this site / uBlock stand-down / shields disabled:
        // no hiding, no scriptlets. generichide=true also stops the generic
        // class/id reporting round-trip for this page.
        if (!filter.cosmeticAllowed(json.optString("topUrl").ifEmpty { url })) return emptyCosmetic()
        val raw = AdblockRust.cosmeticJson(url) ?: return emptyCosmetic()
        val parsed = try {
            JSONObject(raw)
        } catch (_: Throwable) {
            return emptyCosmetic()
        }
        // Normalise to the protocol shape whatever the bridge emitted.
        return JSONObject()
            .put("hide", parsed.optJSONArray("hide") ?: JSONArray())
            .put("style", parsed.optString("style"))
            .put("injectedScript", parsed.optString("injectedScript"))
            .put("generichide", parsed.optBoolean("generichide"))
            .put("exceptions", parsed.optJSONArray("exceptions") ?: JSONArray())
            // Procedural/action filters (has-text():style():remove(),
            // ..) were dropped here, so those rules never reached the
            // page even though the engine parsed and returned them.
            .put("procedural", parsed.optJSONArray("procedural") ?: JSONArray())
    }

    private fun hiddenSelectorsReply(json: JSONObject): Any {
        val empty = JSONObject().put("selectors", JSONArray())
        val filter = engine ?: return empty
        val url = json.optString("url")
        if (!filter.cosmeticAllowed(url)) return empty
        val classes = json.optJSONArray("classes") ?: JSONArray()
        val ids = json.optJSONArray("ids") ?: JSONArray()
        val exceptions = json.optJSONArray("exceptions") ?: JSONArray()
        if (classes.length() == 0 && ids.length() == 0) return empty
        val raw = AdblockRust.hiddenSelectorsJson(
            classes.toString(), ids.toString(), exceptions.toString(),
        ) ?: return empty
        val selectors = try {
            // Contract: a JSON array. Tolerate an object wrapper too.
            if (raw.trimStart().startsWith("[")) JSONArray(raw)
            else JSONObject(raw).optJSONArray("selectors") ?: JSONArray()
        } catch (_: Throwable) {
            JSONArray()
        }
        return JSONObject().put("selectors", selectors)
    }
}
