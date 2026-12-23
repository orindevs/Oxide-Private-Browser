package org.oxide.browser

import android.content.Context
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/**
 * Reader Mode text-to-speech on Android's own TextToSpeech.
 *
 * Android TTS has no pause, so utterances are queued one chunk at a time:
 * pause stops the engine and remembers the chunk; resume re-speaks that
 * chunk from its start. State is pushed to Dart as `ttsState` on the
 * platform channel: {state: playing|paused|stopped|done|error, index, total}.
 *
 * Privacy: the engine is the phone's chosen speech engine. Some engines
 * synthesise on-device, others in their cloud; Oxide cannot tell or
 * control that, and the Reader UI says so before first use.
 */
object ReaderTts {
    private var tts: TextToSpeech? = null
    private var ready = false
    // Waiters for engine init (speak and/or voices); a list so a voice
    // listing can never overwrite a pending Listen, or vice versa.
    private val pendingWaiters = mutableListOf<() -> Unit>()

    private var chunks: List<String> = emptyList()
    private var index = 0
    private var rate = 1.0f
    private var playing = false
    private var voiceName: String? = null

    /** Set by MainActivity: pushes a state map to Dart. Main thread only. */
    @Volatile var onState: ((Map<String, Any?>) -> Unit)? = null

    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    private fun emit(state: String) {
        val payload = mapOf<String, Any?>(
            "state" to state,
            "index" to index,
            "total" to chunks.size,
        )
        main.post { onState?.invoke(payload) }
    }

    private fun ensureEngine(context: Context, then: () -> Unit) {
        if (ready && tts != null) {
            then()
            return
        }
        pendingWaiters.add(then)
        if (tts != null) return // init already in flight
        tts = TextToSpeech(context.applicationContext) { status ->
            main.post {
                if (status == TextToSpeech.SUCCESS) {
                    val engine = tts
                    // Follow the phone's language; fall back to US English.
                    val locale = Locale.getDefault()
                    val lang = engine?.setLanguage(locale)
                    if (lang == TextToSpeech.LANG_MISSING_DATA ||
                        lang == TextToSpeech.LANG_NOT_SUPPORTED
                    ) {
                        engine?.setLanguage(Locale.US)
                    }
                    engine?.setOnUtteranceProgressListener(listener)
                    ready = true
                    val waiters = pendingWaiters.toList()
                    pendingWaiters.clear()
                    waiters.forEach { it.invoke() }
                } else {
                    ready = false
                    // Run the waiter so a voices() call still answers (empty)
                    // instead of hanging; a speak waiter errors via emit.
                    val waiters = pendingWaiters.toList()
                    pendingWaiters.clear()
                    tts?.shutdown()
                    tts = null
                    playing = false
                    emit("error")
                    waiters.forEach { it.invoke() }
                }
            }
        }
    }

    private val listener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) {}

        override fun onDone(utteranceId: String?) {
            main.post {
                if (!playing) return@post
                index++
                if (index >= chunks.size) {
                    playing = false
                    index = 0
                    emit("done")
                } else {
                    speakCurrent()
                }
            }
        }

        @Deprecated("Deprecated in Java")
        override fun onError(utteranceId: String?) {
            main.post {
                if (!playing) return@post
                playing = false
                emit("error")
            }
        }

        override fun onError(utteranceId: String?, errorCode: Int) {
            onError(utteranceId)
        }
    }

    private fun speakCurrent() {
        val engine = tts ?: run {
            playing = false
            emit("error")
            return
        }
        if (index !in chunks.indices) {
            playing = false
            emit("done")
            return
        }
        engine.setSpeechRate(rate)
        applyVoice(engine)
        val params = Bundle()
        val result = engine.speak(
            chunks[index],
            TextToSpeech.QUEUE_FLUSH,
            params,
            "oxide-reader-$index",
        )
        if (result == TextToSpeech.ERROR) {
            playing = false
            emit("error")
            return
        }
        emit("playing")
    }

    /** Applies the picked voice when it still exists; a missing voice
     * (engine changed/uninstalled) silently keeps the engine default. */
    private fun applyVoice(engine: TextToSpeech) {
        val name = voiceName ?: return
        val voice = runCatching { engine.voices }.getOrNull()
            ?.firstOrNull { it.name == name } ?: return
        runCatching { engine.voice = voice }
    }

    /**
     * Installed voices for the Reader picker, via [onResult] on
     * the main thread: [{name, locale, network, quality}]. `network` marks
     * voices the engine flags as needing a network connection, so the UI
     * can warn before one is picked. Sorted: phone language first, then
     * on-device before network, then name. Capped at 60.
     */
    fun voices(context: Context, onResult: (List<Map<String, Any?>>) -> Unit) {
        ensureEngine(context) {
            val engine = tts
            if (engine == null) {
                onResult(emptyList())
                return@ensureEngine
            }
            val lang = Locale.getDefault().language
            val list = runCatching { engine.voices }.getOrNull().orEmpty()
                .map { v ->
                    mapOf<String, Any?>(
                        "name" to v.name,
                        "locale" to v.locale.toLanguageTag(),
                        "network" to v.isNetworkConnectionRequired,
                        "quality" to v.quality,
                    )
                }
                .sortedWith(
                    compareByDescending<Map<String, Any?>> {
                        (it["locale"] as String).startsWith(lang)
                    }.thenBy { it["network"] as Boolean }
                        .thenBy { it["name"] as String },
                )
                .take(60)
            onResult(list)
        }
    }

    /** Starts reading [newChunks] from the top at [newRate]. */
    fun speak(
        context: Context,
        newChunks: List<String>,
        newRate: Float,
        newVoiceName: String? = null,
    ): Boolean {
        val cleaned = newChunks.map { it.trim() }.filter { it.isNotEmpty() }
        if (cleaned.isEmpty()) return false
        chunks = cleaned
        index = 0
        voiceName = newVoiceName?.takeIf { it.isNotBlank() }
        rate = newRate.coerceIn(0.5f, 2.0f)
        playing = true
        ensureEngine(context) {
            if (playing) speakCurrent()
        }
        return true
    }

    fun pause(): Boolean {
        if (!playing) return false
        playing = false
        tts?.stop()
        emit("paused")
        return true
    }

    fun resume(context: Context): Boolean {
        if (playing || chunks.isEmpty() || index !in chunks.indices) return false
        playing = true
        ensureEngine(context) {
            if (playing) speakCurrent()
        }
        return true
    }

    fun stop() {
        playing = false
        index = 0
        pendingWaiters.clear()
        tts?.stop()
        emit("stopped")
    }

    /** Rate applies from the next chunk; the current one is not restarted. */
    fun setRate(newRate: Float) {
        rate = newRate.coerceIn(0.5f, 2.0f)
        tts?.setSpeechRate(rate)
    }

    fun shutdown() {
        playing = false
        pendingWaiters.clear()
        chunks = emptyList()
        index = 0
        tts?.stop()
        tts?.shutdown()
        tts = null
        ready = false
    }
}
