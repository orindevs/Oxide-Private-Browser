package org.oxide.browser

import android.net.Uri
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import java.lang.ref.WeakReference

/**
 * Login capture and fill on GeckoView (login item).
 *
 * Transport (Reader pattern): the built-in extension's background script
 * (oxide_logins/background.js) owns the native port to the app, and the
 * per-tab content script (logins.js) talks to that background over a
 * runtime port. A content script's own connectNative port never connects
 * on GeckoView — that was the Reader failure, and it left login capture,
 * fill, card/address fill, page actions and the video report dead —
 * while a background script's connectNative works (Reader, Icons, Shield).
 * The background routes app messages to the active tab's content port
 * (origin-checked, tabs.query({}) with no currentWindow filter), stamps
 * the browser-supplied sender tab/URL onto page messages, and synthesizes
 * a failure result when no page can take a fill/action.
 *
 * This object is the app end of that one shared background port. Pages
 * (standard and container tabs only; never private or Tor) register
 * themselves, and incoming messages are dispatched to the page they belong
 * to: fill/action results by the unique request id the page sent, submits
 * and video reports by origin (the shown tab wins; an ambiguous
 * same-origin set with no shown tab is dropped, fail closed). Dart saves
 * captures in the Oxide vault and fills the login the user chose.
 * GeckoView's own login manager is switched off (loginAutofillEnabled =
 * false), so logins are never stored outside the vault. The extension is
 * off in private browsing (restriction applied with retries, failing
 * closed), so private and onion tabs never run the content script.
 */
object LoginExtension {
    private const val APP = "oxide_logins"
    private const val INSTALL_URI = "resource://android/assets/oxide_logins/"

    @Volatile
    private var backgroundPort: WebExtension.Port? = null

    // Guarded by `this`. Weak references so a disposed page is never retained.
    private val pages = mutableListOf<WeakReference<GeckoPageView>>()
    private val pendingReplies = LinkedHashMap<Long, WeakReference<GeckoPageView>>()
    private var requestSeq = 0L

    fun isConnected(): Boolean = backgroundPort != null

    /** Unique id for one fill/action request, echoed back in its result. */
    fun nextRequestId(): Long = synchronized(this) { ++requestSeq + 2_000_000 }

    fun register(page: GeckoPageView) {
        synchronized(this) {
            pages.removeAll { it.get() == null || it.get() === page }
            pages.add(WeakReference(page))
        }
    }

    fun unregister(page: GeckoPageView) {
        synchronized(this) {
            pages.removeAll { it.get() == null || it.get() === page }
            pendingReplies.entries.removeAll { it.value.get() == null || it.value.get() === page }
        }
    }

    /** Routes the result carrying [id] back to [page]. Bounded: oldest waits are dropped. */
    fun awaitReply(id: Long, page: GeckoPageView) {
        synchronized(this) {
            pendingReplies[id] = WeakReference(page)
            while (pendingReplies.size > 64) {
                pendingReplies.remove(pendingReplies.keys.first())
            }
        }
    }

    fun cancelReply(id: Long) {
        synchronized(this) { pendingReplies.remove(id) }
    }

    /** Sends one app message to the background script. False when it is not connected. */
    fun send(message: JSONObject): Boolean {
        val port = backgroundPort ?: return false
        return try {
            port.postMessage(message)
            true
        } catch (_: Throwable) {
            if (backgroundPort === port) backgroundPort = null
            false
        }
    }

    fun install(runtime: GeckoRuntime) {
        try {
            runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        DebugLog.add("ext", "oxide_logins install failed: no extension")
                    } else {
                        AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_logins")
                        // Runtime-level delegate: the background script's port.
                        // A per-session delegate would shadow it (Reader lesson).
                        extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                            override fun onConnect(connected: WebExtension.Port) {
                                backgroundPort = connected
                                DebugLog.add("login", "background port connected", persist = false)
                                connected.setDelegate(object : WebExtension.PortDelegate {
                                    override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                        if (backgroundPort !== sender) return
                                        val json = message as? JSONObject ?: return
                                        dispatch(json)
                                    }

                                    override fun onDisconnect(disconnected: WebExtension.Port) {
                                        if (backgroundPort === disconnected) backgroundPort = null
                                    }
                                })
                            }
                        }, APP)
                    }
                },
                { error ->
                    DebugLog.add("ext", "oxide_logins install failed: ${error?.javaClass?.simpleName}")
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_logins install failed: ${t.javaClass.simpleName}")
        }
    }

    /** Hands one background-forwarded page message to the page it belongs to. */
    private fun dispatch(json: JSONObject) {
        when (json.optString("type")) {
            "hello" -> DebugLog.add("login", "background hello", persist = false)
            "fillResult", "actionResult" -> {
                val id = if (json.has("id") && !json.isNull("id")) json.optLong("id", -1) else -1L
                if (id >= 0) {
                    // The exact requesting page, or nobody: a result for a
                    // timed-out/disposed request is never re-attributed by origin.
                    val page = synchronized(this) { pendingReplies.remove(id)?.get() }
                    page?.handleLoginMessage(json)
                } else {
                    // No id (should not happen with the shipped scripts):
                    // fall back to origin dispatch rather than dropping a result.
                    pageForOrigin(originOfMessage(json))?.handleLoginMessage(json)
                }
            }
            "submit", "video" -> {
                val page = pageForOrigin(originOfMessage(json))
                if (page == null) {
                    // No registered page on that origin, or several with none
                    // shown: drop it rather than guess (counts only, no origin).
                    DebugLog.add("login", "${json.optString("type")} dropped: no unambiguous page", persist = false)
                } else {
                    page.handleLoginMessage(json)
                }
            }
            // Anything else from the background is not part of the protocol.
        }
    }

    /** The origin a page message belongs to, from its payload or the stamped sender URL. */
    private fun originOfMessage(json: JSONObject): String? {
        if (json.optString("type") == "submit") {
            val payload = try {
                JSONObject(json.optString("json"))
            } catch (_: Throwable) {
                null
            }
            normalizeOrigin(payload?.optString("origin").orEmpty())?.let { return it }
        }
        normalizeOrigin(json.optString("origin"))?.let { return it }
        return normalizeOrigin(json.optString("senderUrl"))
    }

    /**
     * The registered page now showing [origin]: the shown tab when several
     * match, the only match when one does, null when none or ambiguous.
     */
    private fun pageForOrigin(origin: String?): GeckoPageView? {
        if (origin == null) return null
        val candidates = synchronized(this) {
            pages.removeAll { it.get() == null }
            pages.mapNotNull { it.get() }
        }.filter { it.normalizedCurrentOrigin() == origin }
        return candidates.firstOrNull { it.isShownTab() }
            ?: candidates.singleOrNull()
    }

    /** Canonical origin for comparison only (same rules as GeckoPageView.normalizeOrigin). */
    internal fun normalizeOrigin(raw: String): String? {
        val uri = try {
            Uri.parse(raw.trim())
        } catch (_: Throwable) {
            return null
        }
        val scheme = uri.scheme?.lowercase()
        val host = uri.host?.lowercase()?.trimEnd('.')
        if ((scheme != "http" && scheme != "https") || host.isNullOrEmpty()) return null
        val shownHost = if (':' in host) "[$host]" else host
        val defaultPort = (scheme == "http" && uri.port == 80) || (scheme == "https" && uri.port == 443)
        return if (uri.port == -1 || defaultPort) "$scheme://$shownHost" else "$scheme://$shownHost:${uri.port}"
    }
}
