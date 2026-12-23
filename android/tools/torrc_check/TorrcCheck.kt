package org.oxide.browser

import kotlin.system.exitProcess

// Checks TorrcBuilder on the JVM. Run with tools/torrc_check.sh.
private var failures = 0

private fun check(name: String, ok: Boolean) {
    if (ok) {
        println("ok: $name")
    } else {
        println("FAIL: $name")
        failures++
    }
}

fun main() {
    val fp = "A".repeat(40)

    check("no bridges writes UseBridges 0", TorrcBuilder.build(emptyList()) == "UseBridges 0\n")

    val v4 = TorrcBuilder.build(listOf("192.0.2.10:443"))
    check("one IPv4 bridge writes UseBridges 1 then Bridge", v4 == "UseBridges 1\nBridge 192.0.2.10:443\n")

    val withFp = TorrcBuilder.build(listOf("192.0.2.10:443 $fp"))
    check("IPv4 bridge with fingerprint is kept", withFp == "UseBridges 1\nBridge 192.0.2.10:443 $fp\n")

    val v6 = TorrcBuilder.build(listOf("[2001:db8::1]:443"))
    check("IPv6 bridge is kept", v6 == "UseBridges 1\nBridge [2001:db8::1]:443\n")

    val two = TorrcBuilder.build(listOf("192.0.2.10:443", "192.0.2.11:9001"))
    check("two bridges keep their order", two == "UseBridges 1\nBridge 192.0.2.10:443\nBridge 192.0.2.11:9001\n")

    check("transport name line is rejected",
        TorrcBuilder.build(listOf("obfs4 192.0.2.10:443 $fp cert=abc iat-mode=0")) == null)

    check("extra option after the address is rejected",
        TorrcBuilder.build(listOf("192.0.2.10:443 cert=abc")) == null)

    check("one bad line rejects the whole list",
        TorrcBuilder.build(listOf("192.0.2.10:443", "not a bridge")) == null)

    check("newline injection is rejected",
        TorrcBuilder.build(listOf("192.0.2.10:443\nSocksPort 0.0.0.0:9050")) == null)

    // 21 Dec 2026: GeoIP lines, so relay countries resolve instead of "??".
    check("no GeoIP paths leaves the bridge-only text unchanged",
        TorrcBuilder.build(emptyList(), null, null) == "UseBridges 0\n")

    check("GeoIP paths add GeoIPFile and GeoIPv6File after the bridge lines",
        TorrcBuilder.build(listOf("192.0.2.10:443"), "/data/geoip", "/data/geoip6") ==
            "UseBridges 1\nBridge 192.0.2.10:443\nGeoIPFile /data/geoip\nGeoIPv6File /data/geoip6\n")

    check("GeoIP only with no bridges",
        TorrcBuilder.build(emptyList(), "/data/geoip", "/data/geoip6") ==
            "UseBridges 0\nGeoIPFile /data/geoip\nGeoIPv6File /data/geoip6\n")

    check("relative GeoIP path is refused",
        TorrcBuilder.build(emptyList(), "geoip", "geoip6") == "UseBridges 0\n")

    check("GeoIP path with newline is refused",
        TorrcBuilder.build(emptyList(), "/data/geoip\nSocksPort 0.0.0.0:9050", null) == "UseBridges 0\n")

    if (failures > 0) {
        println("$failures check(s) failed")
        exitProcess(1)
    }
    println("all torrc checks passed")
}
