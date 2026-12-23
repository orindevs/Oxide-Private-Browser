package org.oxide.browser

import android.util.Base64
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * Site icons on GeckoView (engine, owner decision: fetch while Tor is off).
 *
 * The built-in "oxide_icons" background script fetches a page's icon and sends it back as a
 * 32 px PNG, and reports OpenSearch description addresses. Dart says whether Tor is off (see [setAllowed]). Until it does, nothing is fetched.
 * The extension is off in private browsing, so private and onion tabs never request icons
 * (restriction applied with retries, failing closed).
 */
object IconsExtension {
    private const val APP = "oxide_icons"
    private const val INSTALL_URI = "resource://android/assets/oxide_icons/"

    @Volatile
    private var port: WebExtension.Port? = null

    /** Fail closed: nothing is fetched until the app says Tor is off. */
    @Volatile
    private var allowed = false

    fun install(runtime: GeckoRuntime) {
        val controller = runtime.webExtensionController
        try {
            controller.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                if (extension == null) {
                    DebugLog.add("ext", "oxide_icons install returned no extension")
                } else {
                    AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_icons")
                    extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                        override fun onConnect(connected: WebExtension.Port) {
                            port = connected
                            connected.setDelegate(object : WebExtension.PortDelegate {
                                override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                    val json = message as? JSONObject ?: return
                                    // Drop anything that arrives while Tor is running,
                                    // even if it was fetched just before Tor turned on.
                                    if (!allowed || TorRouteExtension.isTorActive()) return
                                    when (json.optString("type")) {
                                        "favicon" -> {
                                            val png = runCatching { Base64.decode(json.optString("png"), Base64.DEFAULT) }
                                                .getOrNull() ?: return
                                            GeckoPageBridge.emitGlobal(
                                                mapOf("type" to "favicon", "url" to json.optString("pageUrl"), "png" to png)
                                            )
                                        }
                                        "opensearch" -> {
                                            // OpenSearch: the page address and the https description address only.
                                            val page = json.optString("pageUrl")
                                            val href = json.optString("href")
                                            if (page.isEmpty() || !href.startsWith("https://")) return
                                            GeckoPageBridge.emitGlobal(
                                                mapOf("type" to "opensearch", "url" to page, "href" to href)
                                            )
                                        }
                                    }
                                }

                                override fun onDisconnect(disconnected: WebExtension.Port) {
                                    if (port === disconnected) port = null
                                }
                            })
                            sendAllowed()
                        }
                    }, APP)
                }
                },
                { error -> DebugLog.add("ext", "oxide_icons install failed: ${error?.javaClass?.simpleName}") },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_icons install threw: ${t.javaClass.simpleName}")
        }
    }

    /**
     * True while Tor is off. Set by Dart whenever the Tor state changes. a
     * request to allow fetching while Tor is running is refused here too, so the
     * JS side is never told to fetch clearnet icons during Tor, whatever Dart sends.
     * (Dart re-sends on every Tor phase change, so icons resume when Tor stops.)
     */
    @Synchronized
    fun setAllowed(on: Boolean) {
        allowed = on && !TorRouteExtension.isTorActive()
        sendAllowed()
    }

    private fun sendAllowed() {
        val current = port ?: return
        try {
            current.postMessage(JSONObject().put("type", "allowed").put("on", allowed))
        } catch (_: Throwable) {
            // Only clear our own port: a failure on a stale port must not drop a newer connection.
            if (port === current) port = null
        }
    }
}
