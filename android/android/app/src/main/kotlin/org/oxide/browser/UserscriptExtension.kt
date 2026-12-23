package org.oxide.browser

import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * Userscripts on GeckoView (owner decision: run in a sandbox).
 *
 * The app builds one bundle of enabled userscripts (the same bundle the old WebView path used, so the
 * matching rules are identical) and sends it here. The built-in "oxide_userscripts" background
 * script registers it as a content script. Off in private browsing, so private and onion tabs
 * never get userscripts (restriction applied with retries, failing closed).
 */
object UserscriptExtension {
    private const val APP = "oxide_userscripts"
    private const val INSTALL_URI = "resource://android/assets/oxide_userscripts/"

    @Volatile
    private var port: WebExtension.Port? = null

    /** The last bundle from the app. Sent again whenever the background script connects. */
    @Volatile
    var bundle: String = ""
        private set

    fun install(runtime: GeckoRuntime) {
        val controller = runtime.webExtensionController
        try {
            controller.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        DebugLog.add("ext", "oxide_userscripts install returned no extension")
                    } else {
                        AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_userscripts")
                        extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                            override fun onConnect(connected: WebExtension.Port) {
                                port = connected
                                connected.setDelegate(object : WebExtension.PortDelegate {
                                    override fun onDisconnect(disconnected: WebExtension.Port) {
                                        if (port === disconnected) port = null
                                    }
                                })
                                send(connected)
                            }
                        }, APP)
                    }
                },
                { error -> DebugLog.add("ext", "oxide_userscripts install failed: ${error?.javaClass?.simpleName}") },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_userscripts install threw: ${t.javaClass.simpleName}")
        }
    }

    /** Replaces the bundle ("" turns userscripts off) and sends it to the running extension. */
    @Synchronized
    fun setBundle(code: String) {
        bundle = code
        port?.let { send(it) }
    }

    private fun send(target: WebExtension.Port) {
        try {
            target.postMessage(JSONObject().put("type", "bundle").put("code", bundle))
        } catch (_: Throwable) {
            // The background page went away. It sends a fresh connect on its next start.
            // Only clear our own port: a failure on a stale port must not drop a newer connection.
            if (port === target) port = null
        }
    }
}
