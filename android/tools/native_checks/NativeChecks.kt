package org.oxide.browser

import java.io.File
import java.security.MessageDigest
import kotlin.system.exitProcess

/**
 * Native unit checks (10.10) for pure Kotlin logic: BIP-39 words, shield rules, download segments.
 * Runs on the JVM with no phone. Run with tools/native_checks.sh.
 */
private var passed = 0
private var failed = 0

private fun check(name: String, ok: Boolean) {
    if (ok) passed++ else failed++
    println((if (ok) "PASS  " else "FAIL  ") + name)
}

private fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

fun main() {
    val root = File(System.getProperty("oxide.root") ?: System.getProperty("user.dir"))
    val wordlistFile = File(root, "assets/bip39/english.txt")

    // ---- BIP-39 (3.9 / sync) ----
    val wl = wordlistFile.readLines().map { it.trim() }.filter { it.isNotEmpty() }
    check("BIP-39 list has 2048 words", wl.size == 2048)
    check("BIP-39 list hash matches the official list", sha256Hex(wordlistFile.readBytes()).startsWith("2f5eed53"))

    val zero = Bip39.encodeWith(wl, ByteArray(32))
    val expectedZero = List(23) { "abandon" } + "art"
    check("BIP-39 all-zero 256-bit entropy gives the known 24-word phrase", zero == expectedZero)

    val rnd = java.util.Random(7)
    var roundTrips = 0
    repeat(50) {
        val e = ByteArray(32).also { rnd.nextBytes(it) }
        val words = Bip39.encodeWith(wl, e)
        if (Bip39.isValidWith(wl, words)) roundTrips++
    }
    check("BIP-39 random phrases validate (50 of 50)", roundTrips == 50)

    val good = Bip39.encodeWith(wl, ByteArray(32))
    check("BIP-39 accepts upper case and extra spaces", Bip39.isValidWith(wl, good.map { "  ${it.uppercase()} " }))
    check("BIP-39 rejects a changed word (checksum)", !Bip39.isValidWith(wl, good.toMutableList().also { it[23] = "zoo" }))
    check("BIP-39 rejects 23 words", !Bip39.isValidWith(wl, good.dropLast(1)))
    check("BIP-39 rejects a word not in the list", !Bip39.isValidWith(wl, good.toMutableList().also { it[0] = "oxide" }))

    // ---- Shield rules (3.4) ----
    val engine = ShieldFilterEngine()
    val added = engine.loadRules(
        listOf(
            "! a comment",
            "[Adblock Plus 2.0]",
            "||ads.example.com^",
            "@@||good.ads.example.com^",
            "||tracker.test^\$third-party",
            "example.org##.banner",
            "/banners/ad_*",
        ).asSequence()
    )
    check("shield loads 4 network rules and skips comments and cosmetic rules", added == 4)
    check("shield blocks a listed domain", engine.evaluate("https://ads.example.com/x", false, "news.test").blocked)
    check("shield blocks a subdomain of a listed domain", engine.evaluate("https://a.b.ads.example.com/x", false, "news.test").blocked)
    check("shield exception wins over a block rule", !engine.evaluate("https://good.ads.example.com/x", false, "news.test").blocked)
    check("shield ignores the main frame", !engine.evaluate("https://ads.example.com/", true, "ads.example.com").blocked)
    check("shield blocks a URL token rule", engine.evaluate("https://cdn.test/banners/ad_1.png", false, "news.test").blocked)
    check("shield does not block an unrelated URL", !engine.evaluate("https://news.test/story", false, "news.test").blocked)
    engine.setSiteException("news.test", true)
    check("per-site shield off stops blocking on that page", !engine.evaluate("https://ads.example.com/x", false, "news.test").blocked)
    check("host parsing drops user info, port and path",
        engine.extractHost("https://user@host.example:8080/path?x=1#f") == "host.example")
    check("host parsing returns null without a scheme", engine.extractHost("no-scheme") == null)

    // ---- Download segments (8.1) ----
    val MB = 1024L * 1024
    check("unknown size gives one open-ended range", SegmentPlanner.plan(-1, true, true) == listOf(Pair(0L, -1L)))
    check("no range support gives one range", SegmentPlanner.plan(100 * MB, false, true) == listOf(Pair(0L, 100 * MB - 1)))
    check("parallel turned off gives one range", SegmentPlanner.plan(100 * MB, true, false) == listOf(Pair(0L, 100 * MB - 1)))
    val twenty = SegmentPlanner.plan(20 * MB, true, true)
    check("20 MB splits into 2 segments (8 MB minimum)", twenty.size == 2)
    val hundred = SegmentPlanner.plan(100 * MB, true, true)
    check("100 MB splits into the maximum 4 segments", hundred.size == SegmentPlanner.MAX_SEGMENTS)
    check("segments cover the file with no gaps or overlaps",
        hundred.zipWithNext().all { (a, b) -> b.first == a.second + 1 } &&
            hundred.first().first == 0L && hundred.last().second == 100 * MB - 1)
    check("tiny file is not split", SegmentPlanner.plan(3 * MB, true, true).size == 1)

    // ---- Search suggestions (14.10) ----
    check("suggestion endpoint allows only https duckduckgo.com/ac/",
        SuggestionFetcher.isAllowed("https://duckduckgo.com/ac/?q=a&type=list") &&
            !SuggestionFetcher.isAllowed("http://duckduckgo.com/ac/?q=a") &&
            !SuggestionFetcher.isAllowed("https://example.com/ac/?q=a") &&
            !SuggestionFetcher.isAllowed("https://duckduckgo.com/html/?q=a") &&
            !SuggestionFetcher.isAllowed("https://duckduckgo.com.evil.net/ac/?q=a"))

    // ---- Link taps and the request policy (12.26) ----
    val np = NavigationPolicy
    check("plain http link needs the policy in Balanced", np.needsPolicy("http://example.com/a", false, "balanced", true))
    check("plain http link needs the policy in Strict", np.needsPolicy("http://example.com/a", false, "strict", false))
    check("plain http link needs no policy when HTTPS mode is off and stripping is off",
        !np.needsPolicy("http://example.com/a", false, "off", false))
    check("clean https link passes with no hand-over", !np.needsPolicy("https://example.com/a?q=1", false, "balanced", true))
    check("tracking parameter needs the policy", np.needsPolicy("https://example.com/?utm_source=x&q=1", false, "balanced", true))
    check("tracking parameter passes when stripping is off", !np.needsPolicy("https://example.com/?fbclid=abc", false, "balanced", false))
    check("encoded tracking name is decoded first", np.needsPolicy("https://example.com/?%75tm_source=x", false, "balanced", true))
    check("tracking name after a fragment is not a query parameter", !np.needsPolicy("https://example.com/#utm_x=1", false, "balanced", true))
    check("upper-case scheme and host are handled", np.needsPolicy("HTTP://Example.COM/", false, "balanced", true))
    check("user info and port do not hide the host", np.needsPolicy("http://u:p@host.test:8080/", false, "balanced", true))
    check("onion host over plain http is exempt", !np.needsPolicy("http://abcdef.onion/", false, "balanced", false))
    check("a Tor tab is exempt from the plain http check", !np.needsPolicy("http://example.com/", true, "balanced", false))
    check("non-web schemes never need the policy", !np.needsPolicy("intent://x#Intent;end", false, "strict", true))
    check("about:blank never needs the policy", !np.needsPolicy("about:blank", false, "balanced", true))
    check("tracking list has the Dart names", np.trackingParams.size == 13 && np.isTracking("UTM_medium") && np.isTracking("msclkid"))

    // ---- CNAME check helper (5.14, 12.26) ----
    check("same site: equal hosts", np.sameSite("tracker.example.com", "tracker.example.com"))
    check("same site: subdomain of the page", np.sameSite("cdn.example.com", "example.com") && np.sameSite("example.com", "cdn.example.com"))
    check("different sites are not the same site", !np.sameSite("tracker.test", "example.com"))
    check("a look-alike host is not the same site", !np.sameSite("example.com.evil.net", "example.com"))

    println("---")
    println("${passed}/${passed + failed} checks passed")
    exitProcess(if (failed == 0) 0 else 1)
}
