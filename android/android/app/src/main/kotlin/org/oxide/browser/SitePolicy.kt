package org.oxide.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Site permission enforcement (rows).
 *
 * Dart pushes a JSON snapshot of the Site settings and per-site overrides. page callbacks read it
 * here, so no round trip is needed for allow/block. Values are "allow", "block" or "ask".
 * "ask" opens a prompt in Dart through the permission_events channel. A prompt that is not answered
 * within 60 seconds is denied.
 */
object SitePolicy {
    const val PREFS = "oxide_site_policy"
    private const val KEY = "snapshot_v1"
    private const val PROMPT_TIMEOUT_MS = 60_000L

    /** Used before Dart pushes a snapshot. Safe defaults: JavaScript on, everything else closed. */
    private val DEFAULTS = mapOf(
        "location" to "block",
        "camera" to "ask",
        "mic" to "ask",
        "notifications" to "block",
        "drm" to "ask",
        "autoplay" to "block",
        "javascript" to "allow",
        "clipboard" to "block",
        "sensors" to "block",
        "popups" to "block",
    )

    @Volatile
    private var snapshot: JSONObject = JSONObject()
    private class PendingPrompt(val key: String, val callbacks: MutableList<(Boolean) -> Unit>)
    private val pending = ConcurrentHashMap<Long, PendingPrompt>()
    private val pendingByKey = ConcurrentHashMap<String, Long>()
    private val lastDeniedAt = ConcurrentHashMap<String, Long>()
    private const val MAX_PENDING_PROMPTS = 8
    private const val DENIAL_SUPPRESS_MS = 30_000L
    private val nextId = AtomicLong(1)
    private val main = Handler(Looper.getMainLooper())

    @Volatile
    var promptSink: EventChannel.EventSink? = null

    fun load(context: Context) {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null) ?: return
        snapshot = try { JSONObject(raw) } catch (e: Exception) { JSONObject() }
    }

    fun save(context: Context, raw: String) {
        val parsed = try { JSONObject(raw) } catch (e: Exception) { return }
        snapshot = parsed
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, raw).apply()
    }

    /** Effective value for [key] on [host]: the nearest parent-domain override wins, then the global setting. */
    fun value(host: String, key: String): String {
        val snap = snapshot
        val overrides = snap.optJSONObject("overrides")
        if (overrides != null) {
            var cursor: String? = NavigationPolicy.normalizeHost(host)
            // Registrable-domain walk: nearest parent override wins, but the
            // walk stops before a public suffix (co.uk) or bare TLD, so an override keyed on
            // one can never apply to every site under it.
            while (!cursor.isNullOrEmpty() && !NavigationPolicy.isPublicSuffix(cursor)) {
                val entry = overrideEntry(overrides, cursor)
                if (entry != null && entry.has(key)) return entry.getString(key)
                val dot = cursor.indexOf('.')
                cursor = if (dot >= 0) cursor.substring(dot + 1) else null
            }
        }
        return snap.optString(key, DEFAULTS[key] ?: "block")
    }

    /**
     * The override object for [host] (already normalised), or null. Stored keys are matched
     * after the same normalisation (case, trailing dot, IPv6 brackets), so a snapshot key
     * written as `Example.COM.` still applies to `example.com`.
     */
    private fun overrideEntry(overrides: JSONObject, host: String): JSONObject? {
        overrides.optJSONObject(host)?.let { return it }
        val keys = overrides.keys()
        while (keys.hasNext()) {
            val stored = keys.next()
            if (NavigationPolicy.normalizeHost(stored) == host) return overrides.optJSONObject(stored)
        }
        return null
    }

    /**
     * Asks the user through Dart. [onAnswer] runs on the main thread with true (allow) or false (deny).
     * Denies at once when no Dart listener is attached.
     */
    fun prompt(
        host: String,
        kinds: List<String>,
        context: Map<String, Any?> = emptyMap(),
        onAnswer: (Boolean) -> Unit,
    ) {
        // Coalesce identical host+kinds+tab-kind prompts into one dialog,
        // cap distinct pending prompts, and briefly suppress re-prompts
        // after a denial so a page cannot prompt-spam.
        val key = host.lowercase() + "|" + kinds.sorted().joinToString(",") +
            "|" + (context["tabKind"] as? String ?: "")
        val deniedAt = lastDeniedAt[key] ?: 0L
        if (System.currentTimeMillis() - deniedAt < DENIAL_SUPPRESS_MS) {
            main.post { onAnswer(false) }
            return
        }
        pendingByKey[key]?.let { existingId ->
            pending[existingId]?.let { existing ->
                synchronized(existing.callbacks) { existing.callbacks.add(onAnswer) }
                return
            }
        }
        if (pending.size >= MAX_PENDING_PROMPTS) {
            main.post { onAnswer(false) }
            return
        }
        val id = nextId.getAndIncrement()
        pending[id] = PendingPrompt(key, mutableListOf(onAnswer))
        pendingByKey[key] = id
        val sink = promptSink
        if (sink == null) {
            finish(id, false)
            return
        }
        // The event names the requesting tab/kind and when it expires, so Dart can label the prompt
        // (private/Tor/container, background) and drop it from its queue once native has denied it.
        val event = mapOf<String, Any?>(
            "id" to id,
            "host" to host,
            "kinds" to kinds,
            "expiresAtMs" to System.currentTimeMillis() + PROMPT_TIMEOUT_MS,
        ) + context
        main.post { sink.success(event) }
        main.postDelayed({ finish(id, false) }, PROMPT_TIMEOUT_MS)
    }

    /** Called from Dart with the user's answer to a prompt. */
    fun answer(id: Long, allow: Boolean) = finish(id, allow)

    private fun finish(id: Long, allow: Boolean) {
        val prompt = pending.remove(id) ?: return
        pendingByKey.remove(prompt.key, id)
        if (!allow) lastDeniedAt[prompt.key] = System.currentTimeMillis()
        val callbacks = synchronized(prompt.callbacks) { prompt.callbacks.toList() }
        main.post { callbacks.forEach { it(allow) } }
    }
}
