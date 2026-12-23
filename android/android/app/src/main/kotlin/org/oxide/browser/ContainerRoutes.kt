package org.oxide.browser

import org.json.JSONObject

/**
 * Auto-assign domain rules for containers. Host to container slot, pushed from Dart as a JSON object.
 * A rule also covers its subdomains, and the longest matching rule wins. Dart builds the same rules in
 * ContainerRules, and both must match.
 */
object ContainerRoutes {
    @Volatile
    private var routes: Map<String, Int> = emptyMap()

    /** Replaces every rule with the JSON object from Dart. Bad input clears the rules. */
    fun load(json: String) {
        routes = runCatching {
            val obj = JSONObject(json)
            val out = HashMap<String, Int>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val host = keys.next()
                val slot = obj.optInt(host, -1)
                // Mirror of Dart ContainerRules._matchHost: trimmed, lower case, no trailing dot(s).
                val rule = normalize(host)
                if (slot in 0 until GeckoEngine.CONTAINER_SLOTS && rule.isNotEmpty()) out[rule] = slot
            }
            out
        }.getOrDefault(emptyMap())
    }

    /** Host form used only for matching: trimmed, lower case, no trailing dot(s) (Dart `_matchHost`). */
    private fun normalize(host: String): String = host.trim().lowercase().trimEnd('.')

    /** The slot a host belongs to, or null when no rule matches. */
    fun slotFor(host: String): Int? {
        val h = normalize(host)
        if (h.isEmpty()) return null
        var best: String? = null
        var slot: Int? = null
        for ((rule, s) in routes) {
            val matches = h == rule || h.endsWith(".$rule")
            if (matches && (best == null || rule.length > best.length)) {
                best = rule
                slot = s
            }
        }
        return slot
    }
}
