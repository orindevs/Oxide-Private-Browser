// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.Context
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.util.ArrayDeque
import java.util.Collections
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * ShieldFilterEngine — native network filter.
 *
 * Since the adblock-rust integration the primary matcher is
 * Brave's adblock-rust engine behind [AdblockRust]: full ABP/uBO syntax,
 * $redirect/$csp/$removeparam, cosmetic rules. The hand-rolled Kotlin
 * matcher below is the fallback for builds without liboxide_adblock.so (and
 * still owns the Phishing.Database domain set, whose plain-domain lines are
 * never fed to Rust). Per-site shield-off, the uBlock stand-down, counters
 * and Standard/Aggressive list selection stay in this class either way.
 *
 * Supported Adblock-Plus network syntax:
 * ||domain^ blocks the domain and all of its subdomains
 * ||domain/path blocks only matching paths on the domain and its subdomains
 * (`*` is a wildcard, `^` is a separator or the end of the address)
 * @@||domain^ exception for the domain (wins over block rules)
 * @@||domain/path exception for matching paths only; it never excepts the whole domain
 * fragment case-insensitive URL substring (longest literal piece >= 6 chars)
 * @@fragment exception for URLs containing the fragment
 * $third-party the rule applies only to a request from another site than the page
 * $~third-party the rule applies only to a request from the page's own site
 * Cosmetic rules (##, #@#, #?#) and comments (!, [) are ignored.
 *
 * A rule with any other `$` option (type, domain=, redirect, important, and so on) is skipped and
 * counted in [EngineStats.skippedRules]. This engine does not know the request type, so applying such a rule would
 * block the wrong requests. When the page host is unknown, a request counts as third-party.
 *
 * The rules are an immutable [Snapshot]. A load builds a new one on a worker thread and publishes it with one volatile
 * write. A reader sees either the old snapshot or the new one, never a half-built set. A reload never publishes an
 * empty or partial set over a working one: if a list cannot be read, the old rules stay in force and the load
 * reports failure (1) instead of success.
 */
class ShieldFilterEngine {

    /**
     * One request decision. [redirect]/[csp]/[removeParams]/[rewrittenUrl]
     * come from adblock-rust ($redirect/$csp/$removeparam) and are null on the
     * legacy matcher. A redirect decision is also [blocked] for subresources
     * (the counter counts it; shield.js answers with redirectUrl instead of
     * cancel). For a main-frame load [blocked] stays false — navigation is
     * never silently cancelled here — but csp/removeparam/redirect still ride
     * along for shield.js to apply.
     */
    data class BlockDecision(
        val blocked: Boolean,
        val reason: String? = null,
        val matchedRule: String? = null,
        val redirect: String? = null,
        val csp: String? = null,
        val removeParams: List<String> = emptyList(),
        val rewrittenUrl: String? = null,
    )

    data class EngineStats(
        val rulesLoaded: Int,
        val domainRules: Int,
        val tokenRules: Int,
        val requestsEvaluated: Long,
        val requestsBlocked: Long,
        val bytesSavedEstimate: Long,
        val skippedRules: Int = 0,
        /** True when adblock-rust (not the legacy matcher) is answering. */
        val rustActive: Boolean = false,
        val rustVersion: String? = null,
        /** True while Shield network blocking stands down for uBlock Origin. */
        val ublockStandDown: Boolean = false,
    )

    /** Which requests a rule applies to. */
    private enum class Party { ANY, THIRD, FIRST }

    private class Token(val text: String, val party: Party)

    /** A `||host/path` rule. [pattern] is matched against the path and query, never widened to the host. */
    private class PathRule(val host: String, val pattern: String, val party: Party, val exception: Boolean)

    /**
     * Aho-Corasick index over the token rules, so one pass over the URL finds every token it contains
     * instead of scanning every token for every request. Built once per snapshot.
     */
    private class TokenIndex(tokens: List<Token>) {
        private val next = ArrayList<HashMap<Char, Int>>()
        private val fail = ArrayList<Int>()
        private val out = ArrayList<ArrayList<Token>>()

        init {
            next.add(HashMap()); fail.add(0); out.add(ArrayList())
            for (token in tokens) {
                var node = 0
                for (c in token.text) {
                    val child = next[node][c]
                    if (child == null) {
                        next[node][c] = next.size
                        next.add(HashMap()); fail.add(0); out.add(ArrayList())
                        node = next.size - 1
                    } else {
                        node = child
                    }
                }
                out[node].add(token)
            }
            // Breadth-first failure links; each node inherits its failure node's outputs.
            val queue = ArrayDeque<Int>()
            for ((_, child) in next[0]) {
                fail[child] = 0
                queue.add(child)
            }
            while (!queue.isEmpty()) {
                val node = queue.removeFirst()
                for ((c, child) in next[node]) {
                    var f = fail[node]
                    while (f != 0 && !next[f].containsKey(c)) f = fail[f]
                    fail[child] = next[f][c] ?: 0
                    out[child].addAll(out[fail[child]])
                    queue.add(child)
                }
            }
        }

        /** The first token in [text] whose party applies, or null. */
        fun firstMatch(text: String, third: Boolean): Token? {
            var node = 0
            for (c in text) {
                while (node != 0 && !next[node].containsKey(c)) node = fail[node]
                node = next[node][c] ?: 0
                for (token in out[node]) {
                    val applies = when (token.party) {
                        Party.ANY -> true
                        Party.THIRD -> third
                        Party.FIRST -> !third
                    }
                    if (applies) return token
                }
            }
            return null
        }
    }

    /** One immutable rule set. Never changed after it is published. */
    private class Snapshot(
        val blockedAny: Set<String>,
        val blockedThird: Set<String>,
        val blockedFirst: Set<String>,
        val exceptionsAny: Set<String>,
        val exceptionsThird: Set<String>,
        val exceptionsFirst: Set<String>,
        val tokens: List<Token>,
        val exceptionTokens: List<Token>,
        val pathRules: Map<String, List<PathRule>>,
        val rules: Int,
        val skipped: Int,
        val phishing: Set<String> = emptySet(),
    ) {
        val tokenIndex = TokenIndex(tokens)
        val exceptionTokenIndex = TokenIndex(exceptionTokens)

        companion object {
            val EMPTY = Snapshot(
                emptySet(), emptySet(), emptySet(), emptySet(), emptySet(), emptySet(),
                emptyList(), emptyList(), emptyMap(), 0, 0,
            )
        }
    }

    /** Collects rules for one new snapshot. Used on one thread at a time (guarded by [writeLock]). */
    private class Builder(seed: Snapshot?) {
        val blockedAny = HashSet<String>(seed?.blockedAny.orEmpty())
        val blockedThird = HashSet<String>(seed?.blockedThird.orEmpty())
        val blockedFirst = HashSet<String>(seed?.blockedFirst.orEmpty())
        val exceptionsAny = HashSet<String>(seed?.exceptionsAny.orEmpty())
        val exceptionsThird = HashSet<String>(seed?.exceptionsThird.orEmpty())
        val exceptionsFirst = HashSet<String>(seed?.exceptionsFirst.orEmpty())
        val tokens = ArrayList<Token>(seed?.tokens.orEmpty())
        val exceptionTokens = ArrayList<Token>(seed?.exceptionTokens.orEmpty())
        val pathRules = HashMap<String, ArrayList<PathRule>>()
        val phishing = HashSet<String>(seed?.phishing.orEmpty())
        var rules = seed?.rules ?: 0
        var skipped = seed?.skipped ?: 0

        init {
            seed?.pathRules?.forEach { (host, list) -> pathRules[host] = ArrayList(list) }
        }

        /** Adds one line. Returns true when a rule was added. */
        fun add(raw: String, phishingFile: Boolean = false): Boolean {
            val line = raw.trim()
            if (line.isEmpty() || line.startsWith("!") || line.startsWith("[")) return false
            if (line.contains("##") || line.contains("#@#") || line.contains("#?#")) return false

            var rule = line
            val isException = rule.startsWith("@@")
            if (isException) rule = rule.substring(2)

            var party = Party.ANY
            val dollar = rule.indexOf('$')
            if (dollar >= 0) {
                val options = rule.substring(dollar + 1).split(',').map { it.trim() }.filter { it.isNotEmpty() }
                rule = rule.substring(0, dollar)
                var supported = true
                var sawThird = false
                var sawFirst = false
                for (option in options) {
                    when (option) {
                        "third-party" -> sawThird = true
                        "~third-party" -> sawFirst = true
                        else -> supported = false
                    }
                }
                if (sawThird && sawFirst) supported = false
                if (!supported) {
                    skipped++
                    return false
                }
                party = when {
                    sawThird -> Party.THIRD
                    sawFirst -> Party.FIRST
                    else -> Party.ANY
                }
            }
            if (rule.isEmpty()) return false

            if (rule.startsWith("||")) {
                return addDomainRule(rule.substring(2), isException, party)
            }
            // Plain domain lists (Phishing.Database ACTIVE, hosts files):
            // one bare domain per line, or "0.0.0.0 domain". These are domain
            // rules, never substring tokens (a token would match the domain
            // text anywhere in a URL and false-positive on legit pages).
            val plain = plainDomain(rule)
            if (plain != null) {
                if (phishingFile && !isException) phishing.add(plain)
                return addDomainRule(plain, isException, party)
            }
            // A plain fragment, or its @@ exception. The longest literal piece is the token, as before.
            val token = rule.split('*', '^', '|')
                .filter { it.length >= 6 }
                .maxByOrNull { it.length } ?: return false
            val entry = Token(token.lowercase(Locale.US), party)
            if (isException) exceptionTokens.add(entry) else tokens.add(entry)
            rules++
            return true
        }

        /**
         * `||host`, `||host^`, `||host/path...`, and the bracketed IPv6 forms. A rule with a path stays
         * path-scoped; anything this engine cannot match exactly is skipped and counted, never widened
         * to the whole domain.
         */
        private fun plainDomain(rule: String): String? {
            var candidate = rule.trim().lowercase(Locale.US)
            // hosts format: 0.0.0.0 domain / 127.0.0.1 domain
            val parts = candidate.split(Regex("\\s+"))
            if (parts.size == 2 && (parts[0] == "0.0.0.0" || parts[0] == "127.0.0.1")) {
                candidate = parts[1]
            } else if (parts.size != 1) return null
            if (candidate.contains('/') || candidate.contains(':') || candidate.contains('*')) return null
            val host = normalizeHost(candidate) ?: return null
            if (!host.contains('.')) return null
            if (!host.all { it.isLetterOrDigit() || it == '.' || it == '-' }) return null
            // Bare IPv4 in the phishing feed: exact-host rule is fine.
            return host
        }

        private fun addDomainRule(rest: String, isException: Boolean, party: Party): Boolean {
            val host: String
            var tail: String
            if (rest.startsWith("[")) {
                val close = rest.indexOf(']')
                if (close <= 1) return skip()
                host = rest.substring(1, close).lowercase(Locale.US)
                if (!host.all { it.isLetterOrDigit() || it == ':' || it == '.' }) return skip()
                tail = rest.substring(close + 1)
            } else {
                val end = rest.indexOfFirst { it == '^' || it == '/' || it == '|' || it == ':' }
                    .let { if (it < 0) rest.length else it }
                host = normalizeHost(rest.substring(0, end)) ?: return skip()
                if (!host.all { it.isLetterOrDigit() || it == '.' || it == '-' }) return skip()
                tail = rest.substring(end)
            }
            // A port in the rule (`||host:8080^`) is a scope this engine does not model: skip, do not widen.
            if (tail.startsWith(":")) return skip()
            if (tail == "^" || tail == "|" || tail.isEmpty()) tail = ""
            if (tail.isEmpty()) {
                val set = when {
                    isException && party == Party.THIRD -> exceptionsThird
                    isException && party == Party.FIRST -> exceptionsFirst
                    isException -> exceptionsAny
                    party == Party.THIRD -> blockedThird
                    party == Party.FIRST -> blockedFirst
                    else -> blockedAny
                }
                set.add(host)
                rules++
                return true
            }
            if (!tail.startsWith("/") || tail.length > MAX_PATH_PATTERN) return skip()
            // `||host/^` and friends scope to the root only, which is the whole host in practice for
            // subresources; keep them path-scoped anyway so an exception cannot whitelist the domain.
            val pattern = tail.lowercase(Locale.US)
            pathRules.getOrPut(host) { ArrayList() }.add(PathRule(host, pattern, party, isException))
            rules++
            return true
        }

        private fun skip(): Boolean {
            skipped++
            return false
        }

        fun build(): Snapshot = Snapshot(
            blockedAny = blockedAny.toSet(),
            blockedThird = blockedThird.toSet(),
            blockedFirst = blockedFirst.toSet(),
            exceptionsAny = exceptionsAny.toSet(),
            exceptionsThird = exceptionsThird.toSet(),
            exceptionsFirst = exceptionsFirst.toSet(),
            tokens = tokens.toList(),
            exceptionTokens = exceptionTokens.toList(),
            pathRules = pathRules.mapValues { it.value.toList() },
            rules = rules,
            skipped = skipped,
            phishing = phishing.toSet(),
        )
    }

    private val evaluated = AtomicLong(0)
    private val blocked = AtomicLong(0)

    @Volatile
    var enabled: Boolean = true

    /** The published rule set. Readers take one reference and use it for the whole request. */
    @Volatile
    private var snapshot: Snapshot = Snapshot.EMPTY

    /** Rule lines fed to adblock-rust at the last successful load; 0 on the legacy matcher. */
    @Volatile
    private var rustRuleLines: Int = 0

    /** True when adblock-rust has an engine installed and is authoritative. */
    val rustActive: Boolean get() = AdblockRust.hasEngine

    val rulesLoaded: Int
        get() = when {
            rustActive && rustRuleLines > 0 -> rustRuleLines
            // Stood down for uBlock: the engine was freed (see
            // onStandDownChanged) but the count it held is kept for stats.
            stoodDownFreed && rustRuleLines > 0 -> rustRuleLines
            else -> snapshot.rules
        }

    /**
     * True while the Rust engine + legacy snapshot are freed because Shield
     * stands down for uBlock Origin. Stand-down used to be a flag only: the
     * full engine stayed resident while uBlock compiled its own lists on
     * top, and the combined footprint got the app killed (OOM/LMK) seconds
     * after uBlock was switched on (Vivo, Android 17). Now standing
     * down actually frees the memory; ending the stand-down reloads.
     */
    @Volatile
    private var stoodDownFreed: Boolean = false

    /**
     * Last known stand-down, persisted so a relaunch with uBlock already
     * enabled does not rebuild the full Shield engine before the startup
     * add-on list reports uBlock's state (the same double-resident peak).
     * Reconciled by every onStandDownChanged call.
     */
    @Volatile
    private var standDownPersisted: Boolean = false

    /**
     * True when the last load could not read every list (or read none). The previous rules stay in
     * force in that case; the UI should say the update failed instead of reporting success.
     */
    @Volatile
    var lastLoadFailed: Boolean = false
        private set

    /**
     * Blocked-counter event sink, invoked by ShieldExtension only for blocks actually
     * applied before the JS deadline, with tab identity. The engine
     * itself no longer emits from evaluate(): that path knew neither deadline nor tab.
     */
    var onBlocked: ((event: Map<String, Any?>) -> Unit)? = null

    private val writeLock = Any()
    private val siteAllowlist: MutableSet<String> = Collections.newSetFromMap(ConcurrentHashMap())
    /** Shield-off removals made before [attach], so attach does not resurrect them from saved prefs. */
    private val pendingSiteRemovals: MutableSet<String> = Collections.newSetFromMap(ConcurrentHashMap())
    @Volatile private var prefsContext: Context? = null

    /** One background thread builds the lists. Results are posted through [onDone] by the caller. */
    private val loader = Executors.newSingleThreadExecutor { r -> Thread(r, "oxide-shield-load").apply { isDaemon = true } }

    private fun publish(next: Snapshot) {
        snapshot = next
    }

    /** Explicit clear only. Reloads never call this; they keep the old rules until the new set is built. */
    fun clear() {
        synchronized(writeLock) {
            publish(Snapshot.EMPTY)
            rustRuleLines = 0
            stoodDownFreed = false
            AdblockRust.clear()
        }
    }

    /**
     * Reconciles resident memory with the uBlock stand-down. Idempotent and
     * safe to call on every state report (add-on list rows included):
     * standing down frees the Rust engine and drops the legacy snapshot to
     * phishing-only (phishing warnings are not part of the stand-down) on
     * the loader thread, serialized with loads; ending the stand-down
     * reloads the full lists. Neither path blocks the caller.
     */
    fun onStandDownChanged() {
        val active = standDownActive()
        standDownPersisted = active
        prefsContext?.getSharedPreferences(SHIELD_PREFS, Context.MODE_PRIVATE)
            ?.edit()?.putBoolean(KEY_STAND_DOWN, active)?.apply()
        if (active) {
            if (stoodDownFreed && !AdblockRust.hasEngine) return
            loader.execute {
                synchronized(writeLock) {
                    if (!standDownActive() || (stoodDownFreed && !AdblockRust.hasEngine)) {
                        return@synchronized
                    }
                    publish(phishingOnly(snapshot))
                    AdblockRust.clear()
                    stoodDownFreed = true
                    DebugLog.add("shield", "stand-down: shield engine freed for uBlock (phishing kept)")
                }
            }
        } else if (stoodDownFreed) {
            stoodDownFreed = false
            prefsContext?.let { reloadAsync(it) { } }
        }
    }

    /** [s] reduced to its phishing set; rule count kept for stats. */
    private fun phishingOnly(s: Snapshot): Snapshot = Snapshot(
        emptySet(), emptySet(), emptySet(), emptySet(), emptySet(), emptySet(),
        emptyList(), emptyList(), emptyMap(), s.rules, s.skipped,
        phishing = s.phishing,
    )

    /**
     * True while Shield network blocking (and cosmetics/CNAME) stands down
     * because uBlock Origin is installed+enabled and the user has not turned
     * the stand-down off. Phishing warnings are not part of the stand-down.
     */
    fun standDownActive(): Boolean = UBlockExtension.shieldShouldStandDown()

    /**
     * Whether cosmetic filtering may run for [pageUrl]: shields on, no
     * per-site exception, no uBlock stand-down. The selectors themselves come
     * from [AdblockRust.cosmeticJson]; without the Rust engine there are none.
     */
    fun cosmeticAllowed(pageUrl: String?): Boolean {
        if (!enabled || standDownActive()) return false
        return !siteExceptionApplies(pageUrl?.let { extractHost(it) }, pageUrl)
    }

    /** Lists that Standard shield level leaves out. Aggressive loads everything enabled. */
    private val standardSkip = setOf("fanboy_annoyance.txt")

    /**
     * Bundled baseline (assets/filters/oxide_baseline.txt) plus any user lists in filesDir/filters. Builds a new snapshot
     * and publishes it once. Call it off the main thread (see [loadBundledAsync]).
     *
     * Returns the rule count, or -1 when a list could not be read or no rules loaded at all. On -1 with
     * rules already in force, nothing is published: the old snapshot keeps blocking. On a first load
     * (nothing in force yet) a partial set is published, because some blocking beats none, but -1 still
     * reports the failure.
     */
    fun loadBundled(context: Context): Int = synchronized(writeLock) {
        // Stood down for uBlock (now, or persisted from last run before the
        // startup list has reported): never build the full engine. Keep
        // only the phishing set and free any Rust engine still resident.
        if (standDownActive() || standDownPersisted) {
            val enabledNames = FilterDownloader.enabledNames(context)
            val phishingWanted = enabledNames == null || "phishing_domains.txt" in enabledNames
            if (stoodDownFreed && !AdblockRust.hasEngine &&
                (snapshot.phishing.isNotEmpty() == phishingWanted)
            ) {
                return@synchronized rulesLoaded
            }
            val builder = Builder(null)
            if (phishingWanted) {
                val phishingFile = File(context.filesDir, "filters/phishing_domains.txt")
                if (phishingFile.isFile) {
                    try {
                        phishingFile.bufferedReader().use { reader ->
                            reader.lineSequence().forEach { builder.add(it, phishingFile = true) }
                        }
                    } catch (_: Throwable) {
                        // Keep whatever phishing set was already resident.
                        publish(phishingOnly(snapshot))
                        AdblockRust.clear()
                        stoodDownFreed = true
                        return@synchronized rulesLoaded
                    }
                }
            }
            val keptRules = maxOf(snapshot.rules, builder.rules)
            publish(
                Snapshot(
                    emptySet(), emptySet(), emptySet(), emptySet(), emptySet(), emptySet(),
                    emptyList(), emptyList(), emptyMap(), keptRules, builder.skipped,
                    phishing = builder.phishing.toSet(),
                ),
            )
            AdblockRust.clear()
            stoodDownFreed = true
            lastLoadFailed = false
            DebugLog.add("shield", "stand-down: shield lists not built (phishing only)")
            return@synchronized rulesLoaded
        }
        stoodDownFreed = false
        // Rust-first (heap fix): building the legacy snapshot AND
        // the full rustRules text AND the Rust engine at once saturated the
        // 192 MB Java heap ~30 s after cold launch (GC thrash, OOM crash in
        // the logcat reader, splash/black on relaunch). Now: fingerprint
        // from metadata, Rust installs from its serialized cache without
        // reading list text at all (supplier runs only on a cache miss),
        // and the legacy snapshot is built in full only when Rust is
        // unavailable/failed. With Rust authoritative the snapshot carries
        // only the phishing set, which Rust never sees.
        val enabled = FilterDownloader.enabledNames(context)
        if (enabled != null) FilterDownloader.migrateLegacyCustomFiles(context, enabled)
        val standard = context.getSharedPreferences(BurnManager.PREFS, Context.MODE_PRIVATE)
            .getString("shield_level", "aggressive") == "standard"
        val files = File(context.filesDir, "filters").listFiles { file ->
            file.extension == "txt" &&
                (enabled == null || file.name in enabled) &&
                !(standard && file.name in standardSkip)
        }?.sortedBy { it.name }.orEmpty()
        val custom = FilterDownloader.customRules(context)
        val fingerprint = java.security.MessageDigest.getInstance("SHA-256")
        fingerprint.update("baseline;".toByteArray(Charsets.UTF_8))
        fingerprint.update("standard=$standard;".toByteArray(Charsets.UTF_8))
        for (file in files) {
            fingerprint.update(
                "${file.name}:${file.length()}:${file.lastModified()};".toByteArray(Charsets.UTF_8),
            )
        }
        if (custom.isNotBlank()) fingerprint.update(custom.toByteArray(Charsets.UTF_8))
        val fp = fingerprint.digest().joinToString("") { "%02x".format(it) }

        var failures = 0
        var rustLines = 0
        var rustInstalled = false
        if (AdblockRust.isAvailable) {
            rustInstalled = AdblockRust.loadOrBuild(context, fp) {
                // Cache miss only: read the list text now. Any unreadable
                // list throws, so a partial set is never installed over a
                // working engine; the legacy path below then reports it.
                val rustRules = StringBuilder()
                var lines = 0
                fun feed(line: String) {
                    rustRules.append(line).append('\n')
                    val t = line.trim()
                    if (t.isNotEmpty() && !t.startsWith("!") && !t.startsWith("[")) lines++
                }
                context.assets.open("flutter_assets/assets/filters/oxide_baseline.txt").use { input ->
                    BufferedReader(InputStreamReader(input, Charsets.UTF_8)).use { reader ->
                        reader.lineSequence().forEach { feed(it) }
                    }
                }
                for (file in files) {
                    if (file.name == "phishing_domains.txt") continue
                    file.bufferedReader().use { reader ->
                        reader.lineSequence().forEach { feed(it) }
                    }
                }
                if (custom.isNotBlank()) custom.lineSequence().forEach { feed(it) }
                rustLines = lines
                rustRules.toString()
            }
            if (rustInstalled) {
                val prefs = context.getSharedPreferences(SHIELD_PREFS, Context.MODE_PRIVATE)
                if (rustLines > 0) {
                    prefs.edit().putInt("rust_lines_$fp", rustLines).apply()
                } else {
                    // Cache hit: supplier never ran; restore the count.
                    rustLines = prefs.getInt("rust_lines_$fp", 0)
                }
                rustRuleLines = rustLines
                try {
                    val resFile = File(context.filesDir, "filters/${FilterDownloader.RESOURCES_FILE}")
                    val downloaded = if (resFile.isFile && resFile.length() in 1..(16L * 1024 * 1024)) {
                        resFile.readText(Charsets.UTF_8)
                    } else {
                        null
                    }
                    val (merged, count) = ShieldScriptletResources.mergedResourcesJson(downloaded)
                    val applied = AdblockRust.useResources(merged)
                    DebugLog.add(
                        "shield",
                        "adblock resources applied=$applied count=$count " +
                            "downloaded=${downloaded != null}",
                    )
                } catch (_: Throwable) {
                    DebugLog.add("shield", "adblock resources failed to load; scriptlets inert")
                }
            } else {
                rustRuleLines = 0
                AdblockRust.clear()
                DebugLog.add("shield", "adblock-rust engine build failed; legacy matcher in use")
            }
        } else {
            rustRuleLines = 0
        }

        // Legacy snapshot: phishing-only when Rust is authoritative, full
        // otherwise (fallback matcher).
        val builder = Builder(null)
        if (!rustInstalled) {
            try {
                context.assets.open("flutter_assets/assets/filters/oxide_baseline.txt").use { input ->
                    BufferedReader(InputStreamReader(input, Charsets.UTF_8)).use { reader ->
                        reader.lineSequence().forEach { builder.add(it) }
                    }
                }
            } catch (_: Throwable) {
                failures++
            }
        }
        for (file in files) {
            val phishingFile = file.name == "phishing_domains.txt"
            if (rustInstalled && !phishingFile) continue
            try {
                file.bufferedReader().use { reader ->
                    reader.lineSequence().forEach { line ->
                        builder.add(line, phishingFile = phishingFile)
                    }
                }
            } catch (_: Throwable) {
                failures++
            }
        }
        if (!rustInstalled && custom.isNotBlank()) {
            custom.lineSequence().forEach { builder.add(it) }
        }

        if (builder.rules == 0 && !rustInstalled) {
            lastLoadFailed = true
            return@synchronized -1
        }
        if (failures > 0 && snapshot.rules > 0 && !rustInstalled) {
            lastLoadFailed = true
            return@synchronized -1
        }
        publish(builder.build())
        lastLoadFailed = failures > 0
        if (failures > 0) -1 else rulesLoaded
    }

    /** [loadBundled] on the loader thread. [onDone] gets the rule count, or -1 on failure. */
    fun loadBundledAsync(context: Context, onDone: (Int) -> Unit) {
        val app = context.applicationContext
        loader.execute {
            val count = try {
                loadBundled(app)
            } catch (_: Throwable) {
                lastLoadFailed = true
                -1
            }
            onDone(count)
        }
    }

    /**
     * Full reload: builds the new set first and swaps it in once, so requests keep using the old rules
     * during the rebuild. A failed reload keeps the old rules and returns -1.
     */
    fun reload(context: Context): Int = loadBundled(context)

    /** [reload] on the loader thread. [onDone] gets -1 when the reload failed. */
    fun reloadAsync(context: Context, onDone: (Int) -> Unit) {
        val app = context.applicationContext
        loader.execute {
            val count = try {
                reload(app)
            } catch (_: Throwable) {
                lastLoadFailed = true
                -1
            }
            onDone(count)
        }
    }

    /** Adds rules to the current snapshot (copy on write). Returns the number of rules added. */
    fun loadRules(lines: Sequence<String>): Int = synchronized(writeLock) {
        val builder = Builder(snapshot)
        val before = builder.rules
        lines.forEach { builder.add(it) }
        publish(builder.build())
        // Added rules exist only in the legacy snapshot; drop the Rust engine
        // so it cannot answer authoritatively without them. The next
        // loadBundled/reload rebuilds it from the full list set.
        if (AdblockRust.hasEngine) {
            AdblockRust.clear()
            rustRuleLines = 0
        }
        builder.rules - before
    }

    /**
     * [pageHost] is the bare page host; [pageUrl], when given, is the full top-level page
     * address and is what the per-site shield exception is judged against, because Dart's
     * exception key is `host:port` for a non-default port and a bare host otherwise.
     * Without [pageUrl] a bare [pageHost] is treated as a default-port origin (the legacy
     * behaviour), and a `host:port` [pageHost] as that exact origin.
     */
    fun evaluate(
        url: String,
        isMainFrame: Boolean,
        pageHost: String?,
        pageUrl: String? = null,
        requestType: String = if (isMainFrame) "main_frame" else "other",
    ): BlockDecision {
        evaluated.incrementAndGet()
        if (!enabled) return BlockDecision(false)
        if (siteExceptionApplies(pageHost, pageUrl)) return BlockDecision(false)
        // uBlock Origin installed+enabled: Shield network blocking stands
        // down so requests are not double-blocked and the blocked counter
        // does not claim uBlock's work. Phishing warnings (phishingMatch)
        // are unaffected.
        if (standDownActive()) return BlockDecision(false)

        // adblock-rust is authoritative when its engine is installed,
        // including a "not matched" answer: exception rules the legacy
        // matcher cannot model ($domain=, type-scoped..) must win over it.
        // A null verdict (library/engine unavailable, unparsable reply) is
        // the only path that falls through to the legacy matcher below.
        if (AdblockRust.hasEngine) {
            val verdict = AdblockRust.check(url, pageUrl ?: "", rustRequestType(requestType, isMainFrame))
            if (verdict != null) return rustDecision(url, isMainFrame, verdict)
        }
        if (isMainFrame) return BlockDecision(false)
        // Bare page host for party classification; the exception check above uses the origin.
        val page = pageOrigin(pageHost, pageUrl)?.first
            ?: pageUrl?.let { extractHost(it) }
            ?: pageHost?.let { extractHost("https://$it/") }

        val s = snapshot
        val lower = url.lowercase(Locale.US)
        val host = extractHost(lower) ?: return BlockDecision(false)
        // An unknown page counts as third-party, so tracker rules still apply.
        val third = page == null || !NavigationPolicy.sameSite(host, page)

        // Exceptions win, each at its own scope: domain, path, then fragment.
        if (matchedIn(host, s.exceptionsAny) != null) return BlockDecision(false)
        if (matchedIn(host, if (third) s.exceptionsThird else s.exceptionsFirst) != null) return BlockDecision(false)
        val pathAndQuery = pathAndQueryOf(lower)
        if (pathRuleMatches(s, host, pathAndQuery, third, exception = true) != null) return BlockDecision(false)
        if (s.exceptionTokenIndex.firstMatch(lower, third) != null) return BlockDecision(false)

        matchedIn(host, s.blockedAny)?.let { rule ->
            return recordBlock(host, "domain", rule)
        }
        matchedIn(host, if (third) s.blockedThird else s.blockedFirst)?.let { rule ->
            return recordBlock(host, "domain", rule)
        }
        pathRuleMatches(s, host, pathAndQuery, third, exception = false)?.let { rule ->
            return recordBlock(host, "path", rule.pattern)
        }
        s.tokenIndex.firstMatch(lower, third)?.let { token ->
            return recordBlock(host, "url_token", token.text)
        }
        return BlockDecision(false)
    }

    /** webRequest type names mapped to adblock-rust's canonical request types. */
    private fun rustRequestType(requestType: String, isMainFrame: Boolean): String = when (requestType) {
        "main_frame" -> "document"
        "sub_frame" -> "subdocument"
        "" -> if (isMainFrame) "document" else "other"
        else -> requestType
    }

    /** Maps an adblock-rust verdict to a [BlockDecision], counting real blocks. */
    private fun rustDecision(url: String, isMainFrame: Boolean, verdict: AdblockRust.Verdict): BlockDecision {
        if (verdict.exception) return BlockDecision(false)
        val host = extractHost(url.lowercase(Locale.US)).orEmpty()
        if (isMainFrame) {
            // Navigation is never silently cancelled (the phishing
            // interstitial owns that decision), but $csp, $removeparam and a
            // $redirect for the document still apply via shield.js.
            return BlockDecision(
                blocked = false,
                reason = if (verdict.matched) "rust" else null,
                redirect = verdict.redirect,
                csp = verdict.csp,
                removeParams = verdict.removeParams,
                rewrittenUrl = verdict.rewrittenUrl,
            )
        }
        if (!verdict.matched) {
            // $removeparam/$csp directives can apply without a block.
            return BlockDecision(
                blocked = false,
                csp = verdict.csp,
                removeParams = verdict.removeParams,
                rewrittenUrl = verdict.rewrittenUrl,
            )
        }
        return recordBlock(
            host,
            if (verdict.redirect != null) "redirect" else "rust",
            if (verdict.important) "important" else "adblock-rust",
            redirect = verdict.redirect,
            csp = verdict.csp,
            removeParams = verdict.removeParams,
            rewrittenUrl = verdict.rewrittenUrl,
        )
    }

    /**
     * Phishing.Database hit for a top-level navigation, or null. Main-frame
     * loads are not silently blocked by [evaluate]; the caller shows a
     * warning interstitial with a proceed option (false positives exist).
     * Per-site shield exception wins.
     */
    fun phishingMatch(url: String): String? {
        if (!enabled) return null
        val host = extractHost(url.lowercase(Locale.US)) ?: return null
        if (siteExceptionApplies(host, url)) return null
        return matchedIn(host, snapshot.phishing)
    }

    /** The matching path rule for [host] or a parent domain, at the requested exception/block scope. */
    private fun pathRuleMatches(
        s: Snapshot,
        host: String,
        pathAndQuery: String,
        third: Boolean,
        exception: Boolean,
    ): PathRule? {
        if (s.pathRules.isEmpty()) return null
        var cursor: String? = host
        while (cursor != null) {
            for (rule in s.pathRules[cursor].orEmpty()) {
                if (rule.exception != exception) continue
                val applies = when (rule.party) {
                    Party.ANY -> true
                    Party.THIRD -> third
                    Party.FIRST -> !third
                }
                if (applies && pathMatches(rule.pattern, pathAndQuery)) return rule
            }
            if (cursor.contains(':')) break // IPv6 literal: exact host only, no parent walk
            val dot = cursor.indexOf('.')
            if (dot < 0) break
            val parent = cursor.substring(dot + 1)
            if (!parent.contains('.')) break // never widen a rule to a public suffix
            cursor = parent
        }
        return null
    }

    /**
     * Adblock path match: `*` matches any run of characters, `^` matches one separator character
     * (anything but a letter, digit, `_`, `-`, `.`, `%`) or the end of the address. The pattern is
     * anchored at the start of the path; the rest of the address may follow.
     */
    private fun pathMatches(pattern: String, target: String): Boolean {
        // Iterative glob match with backtracking on the last `*`.
        var p = 0
        var t = 0
        var starP = -1
        var starT = -1
        while (t < target.length) {
            if (p < pattern.length && pattern[p] == '*') {
                starP = p++
                starT = t
            } else if (p < pattern.length && singleMatches(pattern[p], target[t])) {
                p++; t++
            } else if (starP >= 0) {
                p = starP + 1
                t = ++starT
            } else {
                return false
            }
        }
        while (p < pattern.length && (pattern[p] == '*' || pattern[p] == '^')) p++
        return p == pattern.length
    }

    private fun singleMatches(patternChar: Char, targetChar: Char): Boolean =
        if (patternChar == '^') !targetChar.isLetterOrDigit() && targetChar !in "_-.%"
        else patternChar == targetChar

    /** The `/path?query` part of a lowercased URL, or "/" when there is none. Fragments never reach the network. */
    private fun pathAndQueryOf(lowerUrl: String): String {
        val authorityStart = lowerUrl.indexOf("://").let { if (it < 0) return "/" else it + 3 }
        val pathStart = lowerUrl.indexOf('/', authorityStart)
        if (pathStart < 0) return "/"
        val fragment = lowerUrl.indexOf('#', pathStart)
        return if (fragment < 0) lowerUrl.substring(pathStart) else lowerUrl.substring(pathStart, fragment)
    }

    /** Loads the saved per-site shield-off hosts. Call once when the engine starts. */
    fun attach(context: Context) {
        val app = context.applicationContext
        prefsContext = app
        standDownPersisted = app.getSharedPreferences(SHIELD_PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_STAND_DOWN, false)
        val saved = app.getSharedPreferences(SHIELD_PREFS, Context.MODE_PRIVATE)
            .getStringSet(KEY_SITE_OFF, emptySet()) ?: emptySet()
        // Merge, never clear: a toggle set before attach (or since the last attach) must survive.
        // Saved entries are normalized the same way as new ones, and pre-attach removals win.
        for (entry in saved) {
            // Canonical key form: bare host, `host:port`, `[ipv6]`, or `[ipv6]:port`.
            // Legacy bare-host and unbracketed-IPv6 entries normalise to the same key space.
            val key = normalizeExceptionKey(entry) ?: continue
            if (key !in pendingSiteRemovals) siteAllowlist.add(key)
        }
        pendingSiteRemovals.clear()
        persistSiteAllowlist()
    }

    /**
     * allowed = true turns shields off for that origin and its subdomains at the same port
     * (per-site shield toggle). [host] is Dart's exception key: a bare host for a
     * default-port origin, `host:port` for a non-default port, `[ipv6]` / `[ipv6]:port` for
     * IPv6. Saved across restarts in canonical form. A toggle set before [attach] is kept
     * and persisted when attach runs.
     *
     * Migration behaviour: a stored bare-host exception (granted before, when the
     * key dropped the port) still matches default-port origins of that host and its
     * subdomains, but no longer matches a non-default-port origin of the same host — the
     * user re-grants it there and Dart stores the `host:port` key. A `host:port` exception
     * matches only that port. Neither form is widened to the other.
     */
    fun setSiteException(host: String, allowed: Boolean) {
        // A single label (`com`) would turn shields off for a whole public suffix;
        // normalizeExceptionKey refuses it (and anything that is not a host[:port] key).
        val key = normalizeExceptionKey(host) ?: return
        if (allowed) {
            siteAllowlist.add(key)
            pendingSiteRemovals.remove(key)
        } else {
            siteAllowlist.remove(key)
            if (prefsContext == null) pendingSiteRemovals.add(key)
        }
        persistSiteAllowlist()
    }

    /**
     * True when a stored shield exception covers the page origin. The page origin's key is
     * built exactly as Dart builds `displayHost`: bare host on the scheme's default port,
     * `host:port` otherwise. The walk covers subdomains (a parent exception at the same
     * port applies), stopping before a single label; IPv6 matches exactly (no parent walk).
     * On a default-port origin a bare-host key matches (legacy and new grants alike); on a
     * non-default port only the `host:port` key matches, never the bare host.
     */
    private fun siteExceptionApplies(pageHost: String?, pageUrl: String?): Boolean {
        if (siteAllowlist.isEmpty()) return false
        val origin = pageOrigin(pageHost, pageUrl) ?: return false
        val (host, portPart) = origin // portPart is "" on a default port, else ":port"
        if (host.contains(':')) {
            // IPv6 literal: exact origin only. portPart "" also accepts the bare `[ipv6]` key.
            return siteAllowlist.contains("[$host]$portPart")
        }
        var cursor: String? = host
        while (cursor != null) {
            if (siteAllowlist.contains(cursor + portPart)) return true
            val dot = cursor.indexOf('.')
            if (dot < 0) return false
            val parent = cursor.substring(dot + 1)
            if (!parent.contains('.')) return false // never widen to a public suffix
            cursor = parent
        }
        return false
    }

    /**
     * The page origin as (normalized host, port part) for exception matching, or null.
     * [pageUrl] wins when present; otherwise [pageHost] is read as an exception key
     * (bare = default-port origin, `host:port` = that origin).
     */
    private fun pageOrigin(pageHost: String?, pageUrl: String?): Pair<String, String>? {
        if (!pageUrl.isNullOrEmpty()) {
            val scheme = pageUrl.substringBefore("://", "").lowercase(Locale.US)
            val host = extractHost(pageUrl) ?: return null
            val explicit = explicitPort(pageUrl)
            val defaultPort = when (scheme) {
                "http", "ws" -> 80
                "https", "wss" -> 443
                "ftp" -> 21
                else -> -1
            }
            val portPart = if (explicit == null || explicit == defaultPort) "" else ":$explicit"
            return host to portPart
        }
        val key = pageHost?.let { normalizeExceptionKey(it) } ?: return null
        return if (key.startsWith("[")) {
            val close = key.indexOf(']')
            key.substring(1, close) to key.substring(close + 1)
        } else {
            val colon = key.lastIndexOf(':')
            if (colon > 0) key.substring(0, colon) to key.substring(colon) else key to ""
        }
    }

    /** The explicit port in [url]'s authority, or null when there is none (or it is malformed). */
    private fun explicitPort(url: String): Int? {
        val authority = url.substringAfter("://", "").substringBefore('/').substringBefore('?').substringBefore('#')
        val hostPort = authority.substringAfterLast('@').trim()
        val portText = if (hostPort.startsWith("[")) {
            val close = hostPort.indexOf(']')
            if (close < 0 || close + 1 >= hostPort.length || hostPort[close + 1] != ':') return null
            hostPort.substring(close + 2)
        } else {
            if (!hostPort.contains(':')) return null
            hostPort.substringAfterLast(':')
        }
        return portText.toIntOrNull()?.takeIf { it in 1..65535 }
    }

    /**
     * Replaces the whole per-site exception set (profile switch): the
     * active profile's exceptions apply, the other profile's do not.
     * Entries are normalised like single toggles; invalid ones drop.
     */
    fun replaceSiteExceptions(hosts: Collection<String>) {
        val next = hosts.mapNotNull { normalizeExceptionKey(it) }.toSet()
        siteAllowlist.clear()
        siteAllowlist.addAll(next)
        pendingSiteRemovals.clear()
        // Before attach, persist is a no-op and attach merges saved
        // entries back in; remember removals so the replaced set wins.
        if (prefsContext == null) {
            // Nothing to remove yet: attach reads the persisted set,
            // which Dart re-pushes after start-up via the shell.
        }
        persistSiteAllowlist()
    }

    private fun persistSiteAllowlist() {
        prefsContext?.getSharedPreferences(SHIELD_PREFS, Context.MODE_PRIVATE)?.edit()
            ?.putStringSet(KEY_SITE_OFF, HashSet(siteAllowlist))?.apply()
    }

    fun stats(): EngineStats {
        val s = snapshot
        val b = blocked.get()
        return EngineStats(
            rulesLoaded = rulesLoaded,
            domainRules = s.blockedAny.size + s.blockedThird.size + s.blockedFirst.size,
            tokenRules = s.tokens.size,
            requestsEvaluated = evaluated.get(),
            requestsBlocked = b,
            bytesSavedEstimate = b * 2048,
            skippedRules = s.skipped,
            rustActive = rustActive,
            rustVersion = AdblockRust.version(),
            ublockStandDown = standDownActive(),
        )
    }

    private fun recordBlock(
        host: String,
        reason: String,
        rule: String,
        redirect: String? = null,
        csp: String? = null,
        removeParams: List<String> = emptyList(),
        rewrittenUrl: String? = null,
    ): BlockDecision {
        // Stats count of block decisions; the user-visible counter event is emitted by
        // ShieldExtension.emitBlocked after the deadline check (see onBlocked).
        blocked.incrementAndGet()
        return BlockDecision(
            blocked = true,
            reason = reason,
            matchedRule = rule,
            redirect = redirect,
            csp = csp,
            removeParams = removeParams,
            rewrittenUrl = rewrittenUrl,
        )
    }

    /**
     * The set entry matching [host] or a parent domain. The walk stops before a single label, so a
     * rule or exception keyed to a public suffix (`com`) can never match. IPv6 literals match exactly.
     */
    private fun matchedIn(host: String, set: Set<String>): String? {
        if (set.isEmpty()) return null
        // Candidate and rule keys meet in normalized form (lower case, no
        // trailing dot). Rule keys are normalized when parsed; normalize the candidate here
        // too so no caller can reintroduce a case/trailing-dot miss.
        val normalized = normalizeHost(host) ?: return null
        if (normalized.contains(':')) return if (set.contains(normalized)) normalized else null
        var cursor: String? = normalized
        while (cursor != null) {
            if (set.contains(cursor)) return cursor
            val dot = cursor.indexOf('.')
            if (dot < 0) return null
            val parent = cursor.substring(dot + 1)
            if (!parent.contains('.')) return null
            cursor = parent
        }
        return null
    }

    /**
     * The host of [url], lowercased, without brackets, port, userinfo, or a trailing dot
     * (` 0  gives `2001:db8:1`; `https://example.com./` gives `example.com`).
     */
    fun extractHost(url: String): String? {
        val afterScheme = url.substringAfter("://", "")
        if (afterScheme.isEmpty()) return null
        val authority = afterScheme.substringBefore('/').substringBefore('?').substringBefore('#')
        val hostPort = authority.substringAfterLast('@').trim()
        if (hostPort.startsWith("[")) {
            val close = hostPort.indexOf(']')
            if (close <= 1) return null
            return normalizeHost(hostPort.substring(1, close))
        }
        return normalizeHost(hostPort.substringBefore(':'))
    }

}

/** Longest `||host/path` pattern kept; longer ones are skipped rather than matched slowly. */
private const val MAX_PATH_PATTERN = 512

/**
 * Canonical per-site shield-exception key, or null when [raw] is not one.
 * Accepted: `host`, `host:port`, `[ipv6]`, `[ipv6]:port`, and the legacy unbracketed
 * IPv6 form Dart stored before brackets were shown. The host part is normalized
 * (lower case, no trailing dot); IPv6 is bracketed; a port is kept verbatim (Dart
 * only ever sends a non-default port, so `host:443` can only mean the http origin
 * on port 443 and must not be folded into the bare host). A single-label host
 * (`com`, `localhost`) is refused: it would except a whole public suffix.
 */
internal fun normalizeExceptionKey(raw: String): String? {
    val key = raw.trim().lowercase(Locale.US)
    if (key.isEmpty() || key.any { it.isWhitespace() || it == '/' || it == '?' || it == '#' || it == '@' }) return null
    if (key.startsWith("[")) {
        val close = key.indexOf(']')
        if (close <= 1) return null
        val host = normalizeHost(key.substring(1, close)) ?: return null
        if (!host.contains(':')) return null // bracketed form is IPv6 only
        val rest = key.substring(close + 1)
        if (rest.isEmpty()) return "[$host]"
        val port = rest.removePrefix(":").toIntOrNull()?.takeIf { rest.startsWith(":") && it in 1..65535 } ?: return null
        return "[$host]:$port"
    }
    val colonCount = key.count { it == ':' }
    if (colonCount >= 2) {
        // Legacy unbracketed IPv6 (no port can be told apart from the address itself).
        val host = normalizeHost(key) ?: return null
        return "[$host]"
    }
    val hostPart = if (colonCount == 1) key.substringBefore(':') else key
    val host = normalizeHost(hostPart) ?: return null
    if (!host.contains('.')) return null
    if (colonCount == 0) return host
    val port = key.substringAfter(':').toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
    return "$host:$port"
}

/** Lowercase, unbracketed, no trailing dot. Null when nothing is left. */
internal fun normalizeHost(raw: String): String? {
    var host = raw.trim().lowercase(Locale.US)
    if (host.startsWith("[") && host.endsWith("]") && host.length > 2) {
        host = host.substring(1, host.length - 1)
    }
    host = host.trimEnd('.')
    return host.ifEmpty { null }
}

private const val SHIELD_PREFS = "oxide_shield"
private const val KEY_SITE_OFF = "site_shield_off"
private const val KEY_STAND_DOWN = "shield_stand_down_active"
