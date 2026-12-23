// Runs against the real TorRelayIp.kt (compiled together by tools/tor_relay_ip_check.sh). Exits 1 on any failure.
package org.oxide.browser

fun check(name: String, ok: Boolean, failures: MutableList<String>) {
    if (!ok) failures.add(name)
    println((if (ok) "PASS " else "FAIL ") + name)
}

fun main() {
    val failures = mutableListOf<String>()

    // Real dir-spec router status shape: publication date and time come before the IPv4 address.
    val exitEntry = """
        r ExitRelay1 AbCdEfGhIjKlMnOpQrStUvWxYz0123456789ab+/ abcdefghijklmnopqrstuvwxyz0123456789ABCD 2026-12-20 00:00:00 185.220.101.4 9001 0
        s Exit Fast Running Stable Valid
    """.trimIndent()
    check("token 6 is the IP, not the publication time", TorRelayIp.fromRouterStatus(exitEntry) == "185.220.101.4", failures)
    check("nickname is token 1", TorRelayIp.nicknameFromRouterStatus(exitEntry) == "ExitRelay1", failures)

    // A time-only entry must never become the IP, even though it matches a hex-and-colon pattern.
    val timeOnly = "r Guard2 AAAA BBBB 2026-12-20 00:00:00 ::1 9001 0"
    check("00:00:00 is never returned as an IP", TorRelayIp.fromRouterStatus(timeOnly) == "", failures)

    val cases = listOf(
        "00:00:00" to false,
        "0.0.0.0" to false,
        "" to false,
        "::" to false,
        "999.1.1.1" to false,
        "1.2.3" to false,
        "185.220.101.4" to true,
        "51.15.20.9" to true,
        "1.0.0.0" to true,
    )
    for ((ip, expected) in cases) {
        check("isValidIpv4('$ip') == $expected", TorRelayIp.isValidIpv4(ip) == expected, failures)
    }

    check("missing r line gives empty IP", TorRelayIp.fromRouterStatus("s Fast Stable\n") == "", failures)
    check("empty entry gives empty nickname", TorRelayIp.nicknameFromRouterStatus("") == "", failures)
    check("short r line gives empty IP", TorRelayIp.fromRouterStatus("r OnlyNick") == "", failures)

    if (failures.isNotEmpty()) {
        println("FAILED ${failures.size}: $failures")
        kotlin.system.exitProcess(1)
    }
    println("ALL PASSED")
}
