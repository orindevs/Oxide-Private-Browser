package org.oxide.browser

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.WebExtension

/**
 * Reader Mode on GeckoView. The built-in "Oxide Reader" content
 * script extracts the article when the app asks, and sends back plain text blocks as JSON.
 * Attach happens as soon as the extension is installed, so a page opened early still gets a channel.
 * If install fails, pending attaches still complete with a channel that simply never answers
 * (request returns null at once) instead of leaking their sessions.
 *
 * Decision: the extension is deliberately NOT restricted from private browsing
 * (no `incognito: "not_allowed"`, no AddonManager.restrictBuiltInFromPrivate), because
 * manual Reader Mode is a user action that must keep working in private/Tor tabs.
 * The automatic article check is the privacy/perf problem, so it is gated instead:
 * [ReaderChannel.probe] (counts only, no article text) refuses outright on a private
 * session — private and Tor tabs are both private-mode sessions — whatever Dart asks.
 * Dart additionally never auto-checks private/onion tabs. Manual [ReaderChannel.request]
 * stays available in private tabs, only ever on the user's tap.
 */
object ReaderExtension {
    private const val SESSION_APP = "oxide_reader"
    private const val INSTALL_URI = "resource://android/assets/oxide_reader/"

    // Guarded by `this`. Pending listeners are drained (copy-and-clear, outside the lock) on both
    // install success and failure, so sessions are never retained for the process lifetime.
    @Volatile var backgroundPort: WebExtension.Port? = null
    private val pendingReplies = mutableMapOf<Long, (JSONObject) -> Unit>()
    private var requestSeq = 0L
    fun nextRequestId(): Long = synchronized(this) { ++requestSeq + 1000000 }
    fun awaitReply(id: Long, cb: (JSONObject) -> Unit) { synchronized(this) { pendingReplies[id] = cb } }
    fun cancelReply(id: Long) { synchronized(this) { pendingReplies.remove(id) } }
    private var installed: WebExtension? = null
    private var failed = false
    private val pendingAttach = mutableListOf<(WebExtension?) -> Unit>()

    fun install(runtime: GeckoRuntime) {
        synchronized(this) { if (installed == null) failed = false }
        try {
            runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                    onInstallFailed("no extension")
                } else {
                    // Reader must run in private/Tor sessions too (manual action).
                    try {
                        runtime.webExtensionController.setAllowedInPrivateBrowsing(extension, true)
                    } catch (_: Throwable) {
                    }
                    extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                        override fun onConnect(connected: WebExtension.Port) {
                            backgroundPort = connected
                            connected.setDelegate(object : WebExtension.PortDelegate {
                                override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                    val json = message as? JSONObject ?: return
                                    if (json.optString("type") == "hello") {
                                        return
                                    }
                                    json.optString("error").takeIf { it.isNotEmpty() }?.let {
                                        DebugLog.add("reader", "background error: $it", persist = false)
                                    }
                                    val cb = synchronized(this@ReaderExtension) { pendingReplies.remove(json.optLong("id", -1)) }
                                    cb?.invoke(json)
                                }
                                override fun onDisconnect(disconnected: WebExtension.Port) {
                                    if (backgroundPort === disconnected) backgroundPort = null
                                }
                            })
                        }
                    }, SESSION_APP)
                    drain(extension)
                }
                },
                { error -> onInstallFailed(error?.javaClass?.simpleName ?: "error") },
            )
        } catch (t: Throwable) {
            onInstallFailed(t.javaClass.simpleName)
        }
    }

    private fun onInstallFailed(reason: String) {
        DebugLog.add("ext", "oxide_reader install failed: $reason")
        synchronized(this) { failed = true }
        drain(null)
    }

    /** Hands [extension] (null on failure) to every pending listener, each isolated from the others. */
    private fun drain(extension: WebExtension?) {
        val listeners = synchronized(this) {
            if (extension != null) installed = extension
            val copy = pendingAttach.toList()
            pendingAttach.clear()
            copy
        }
        for (listener in listeners) runCatching { listener(extension) }
    }

    /** Calls [onReady] with a channel for [session] once the extension is installed (or has failed). */
    fun attach(session: GeckoSession, onReady: (ReaderChannel) -> Unit) {
        // Private-mode is fixed when the session is created. Unknown counts as private,
        // so the probe fails closed; manual extract is unaffected either way.
        val privateMode = try {
            session.settings.usePrivateMode
        } catch (_: Throwable) {
            true
        }
        val listener = { extension: WebExtension? ->
            val channel = ReaderChannel(privateMode, java.lang.ref.WeakReference(session))
            // Background port is shared; no per-session delegate (it would
            // shadow the background delegate for the same app name).
            onReady(channel)
        }
        val ready: WebExtension?
        val giveUp: Boolean
        synchronized(this) {
            ready = installed
            giveUp = failed
            if (ready == null && !giveUp) pendingAttach.add(listener)
        }
        // Invoke outside the lock; one throwing listener must not block the rest.
        if (ready != null) runCatching { listener(ready) }
        else if (giveUp) runCatching { listener(null) }
    }
}

/** Counts-only answer to a reader probe: no article text crosses the bridge. */
data class ReaderProbe(
    val ok: Boolean,
    val blocks: Int,
    val chars: Int,
    /** The page address the probe ran on (echoed by reader.js), for stale-result discard. */
    val url: String,
)

/**
 * One page's reader channel. [request] asks the page for its article (manual Reader Mode,
 * any tab kind); [probe] asks only whether it looks like an article (automatic icon check,
 * standard tabs only). One request is outstanding at a time; a new one supersedes the old.
 */
class ReaderChannel(
    private val privateMode: Boolean = true,
    private val sessionRef: java.lang.ref.WeakReference<GeckoSession>? = null,
) {
    private val main = Handler(Looper.getMainLooper())
    private var port: WebExtension.Port? = null
    private var waiting: ((Any?) -> Unit)? = null
    private var waitingForProbe = false
    private var waitingId: Long = -1
    /** The exact port the outstanding request was sent on; only its answer is accepted. */
    private var requestPort: WebExtension.Port? = null
    private var timeout: Runnable? = null
    private var nextId = 0L

    fun setPort(connected: WebExtension.Port) {
        port = connected
        connected.setDelegate(object : WebExtension.PortDelegate {
            override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                // A stale page (previous document, superseded request) can never answer: only the
                // port this request was sent on, while it is still the current port, counts.
                if (sender !== port || sender !== requestPort) return
                val json = message as? JSONObject ?: return
                // reader.js echoes the request id; a reply for another request is stale.
                // (A missing id is accepted only for extract, the pre-probe shape.)
                val replyId = if (json.has("id") && !json.isNull("id")) json.optLong("id", -1) else -1L
                if (waitingForProbe) {
                    if (json.optString("type") != "probe" || replyId != waitingId) return
                    finish(
                        ReaderProbe(
                            ok = json.optBoolean("ok"),
                            blocks = json.optInt("blocks", 0).coerceAtLeast(0),
                            chars = json.optInt("chars", 0).coerceAtLeast(0),
                            url = json.optString("url"),
                        )
                    )
                } else {
                    if (json.optString("type") != "article") return
                    if (replyId != -1L && replyId != waitingId) return
                    finish(json.optString("json"))
                }
            }

            override fun onDisconnect(disconnected: WebExtension.Port) {
                if (port === disconnected) port = null
                if (requestPort === disconnected) finish(null)
            }
        })
    }

    /** Calls [onResult] with the article JSON, or null when the page cannot answer. Manual action: any tab kind. */
    fun request(onResult: (String?) -> Unit) {
        send(probe = false, timeoutMs = EXTRACT_TIMEOUT_MS) { onResult(it as? String) }
    }

    /**
     * Lightweight automatic check — counts/boolean only, no article text.
     * Refused (null at once, nothing sent to the page) on a private session, which covers
     * both private and Tor tabs, so an automatic probe can never extract from them even
     * if the Dart side regresses. [onResult] gets null when the page cannot answer.
     */
    fun probe(onResult: (ReaderProbe?) -> Unit) {
        if (privateMode) {
            onResult(null)
            return
        }
        send(probe = true, timeoutMs = PROBE_TIMEOUT_MS) { onResult(it as? ReaderProbe) }
    }

    private fun send(probe: Boolean, timeoutMs: Long, onResult: (Any?) -> Unit) {
        val current = port ?: ReaderExtension.backgroundPort
        if (current == null) {
            onResult(null)
            return
        }
        // Bind to this session's tab. The shared background extracts the
        // ACTIVE tab, so a request for any other tab (or an unknown one)
        // is refused rather than extracting whatever is active — which
        // could be a private/Tor tab. The expected identity rides in the
        // message for the background script to enforce as well, and the
        // reply URL is verified below before anything is delivered.
        val info = sessionRef?.get()?.let { TabManager.tabInfoForSession(it) }
        if (info == null || !info.isActive) {
            onResult(null)
            return
        }
        if (probe && info.kindLabel != "standard" && info.kindLabel != "container") {
            onResult(null)
            return
        }
        val expectedUrl = info.url.substringBefore('#')
        finish(null) // supersede any outstanding request
        waiting = onResult
        waitingForProbe = probe
        waitingId = ReaderExtension.nextRequestId()
        requestPort = current
        val limit = Runnable { finish(null) }
        timeout = limit
        main.postDelayed(limit, timeoutMs)
        ReaderExtension.awaitReply(waitingId) { json ->
            if (waitingId < 0) return@awaitReply
            if (waitingForProbe) {
                val replyUrl = json.optString("url").substringBefore('#')
                // A probe answer for any other page is discarded, never delivered.
                if (replyUrl.isEmpty() || (expectedUrl.isNotEmpty() && replyUrl != expectedUrl)) {
                    finish(null)
                    return@awaitReply
                }
                finish(ReaderProbe(json.optBoolean("ok"), json.optInt("blocks", 0).coerceAtLeast(0), json.optInt("chars", 0).coerceAtLeast(0), json.optString("url")))
            } else {
                val articleJson = json.optString("json").ifEmpty { null }
                val articleUrl = articleJson?.let {
                    runCatching { JSONObject(it).optString("url") }.getOrDefault("")
                }?.substringBefore('#').orEmpty()
                if (articleJson == null || articleUrl.isEmpty() ||
                    (expectedUrl.isNotEmpty() && articleUrl != expectedUrl)
                ) {
                    finish(null)
                } else {
                    finish(articleJson)
                }
            }
        }
        try {
            current.postMessage(
                JSONObject().put("type", if (probe) "probe" else "extract").put("id", waitingId)
                    .put("expectedUrl", expectedUrl)
                    .put("expectedTabKind", info.kindLabel)
                    .put("privateMode", privateMode)
            )
        } catch (_: Throwable) {
            finish(null)
        }
    }

    private fun finish(result: Any?) {
        if (waitingId >= 0) ReaderExtension.cancelReply(waitingId)
        val callback = waiting ?: return
        waiting = null
        waitingId = -1
        requestPort = null
        timeout?.let { main.removeCallbacks(it) }
        timeout = null
        callback(result)
    }

    private companion object {
        const val EXTRACT_TIMEOUT_MS = 5_000L
        const val PROBE_TIMEOUT_MS = 2_000L
    }
}
