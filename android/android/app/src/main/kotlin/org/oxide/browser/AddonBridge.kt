package org.oxide.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** Channels for the Extensions screen. Off while the GeckoView engine is off. */
object AddonBridge {
    private const val METHOD_CHANNEL = "org.oxide.browser/addons"
    private const val EVENT_CHANNEL = "org.oxide.browser/addon_events"
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null

    /**
     * Replies on the main thread, crash-guarded. Add-on callbacks arrive from
     * GeckoResult/icon reads whose thread is not guaranteed; a Flutter
     * Result answered off the main thread (or twice) throws and kills the
     * app — first seen right after an install, when the icon cache is cold.
     */
    private fun reply(result: MethodChannel.Result, value: Any?) {
        main.post { runCatching { result.success(value) } }
    }

    private fun replyError(result: MethodChannel.Result, code: String, message: String) {
        main.post { runCatching { result.error(code, message, null) } }
    }

    fun install(messenger: BinaryMessenger, appContext: Context) {
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            // Lazy: a pure state read such as "networkOnline" (the offline
            // check) must not create the Gecko runtime just to answer.
            val runtime by lazy { GeckoEngine.runtime(appContext) }
            when (call.method) {
                // A null list is an engine failure, not "no extensions": report it as an error so Dart
                // keeps the previous list instead of clearing it.
                "list" -> AddonManager.list(runtime) { list ->
                    if (list == null) replyError(result, "list_failed", "The extension list could not be read.")
                    else reply(result, list)
                }
                // "expectedId" (optional) binds an onboarding auto-approval to that exact extension.
                "install" -> AddonManager.install(
                    runtime,
                    call.argument<String>("url") ?: "",
                    call.argument<Boolean>("onboarding") ?: false,
                    call.argument<String>("expectedId"),
                ) { r -> reply(result, r) }
                "installLocal" -> AddonManager.installLocal(appContext, runtime, call.argument<String>("uri") ?: "") { r -> reply(result, r) }
                "installUblock" -> UBlockExtension.installIfMissing(runtime) { r -> reply(result, r) }
                // The retry checks for a connection before it installs. Reads only the network state.
                "networkOnline" -> result.success(Connectivity.online(appContext))
                "setExtPrivate" -> AddonManager.setExtPrivate(
                    appContext,
                    runtime,
                    call.argument<String>("id") ?: "",
                    call.argument<Boolean>("on") ?: true,
                ) { ok -> reply(result, ok) }
                "setEnabled" -> AddonManager.setEnabled(
                    runtime,
                    call.argument<String>("id") ?: "",
                    call.argument<Boolean>("on") ?: false,
                ) { ok -> reply(result, ok) }
                "privateAllowed" -> result.success(AddonManager.privateAllowed)
                "setPrivateAllowed" -> AddonManager.setPrivateAllowed(
                    appContext,
                    runtime,
                    call.argument<Boolean>("on") ?: true,
                ) { ok -> reply(result, ok) }
                "uninstall" -> AddonManager.uninstall(runtime, call.argument<String>("id") ?: "") { ok -> reply(result, ok) }
                "answerPrompt" -> {
                    AddonManager.answerPrompt(
                        call.argument<Int>("promptId") ?: 0,
                        call.argument<Boolean>("allow") ?: false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                AddonManager.onPrompt = { event ->
                    main.post {
                        val s = sink
                        if (s == null) {
                            // The screen is closed: refuse the install.
                            AddonManager.answerPrompt(event["promptId"] as? Int ?: 0, false)
                        } else {
                            try {
                                s.success(event)
                            } catch (_: Throwable) {
                                // A dead sink can never answer: refuse instead of hanging the install.
                                AddonManager.answerPrompt(event["promptId"] as? Int ?: 0, false)
                            }
                        }
                    }
                }
            }

            override fun onCancel(arguments: Any?) {
                sink = null
                AddonManager.onPrompt = null
                // Nobody can answer outstanding prompts now: refuse them all instead of leaking
                // the GeckoResult and hanging the install forever.
                AddonManager.refuseAllPrompts()
            }
        })
    }

}
