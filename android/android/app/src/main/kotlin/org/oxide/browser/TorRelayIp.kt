package org.oxide.browser

/**
 * Relay address parsing for the Oxide Tor Home. Pure Kotlin with no Android types, so it can be
 * compiled and run on its own (see tools/tor_relay_ip_check.sh).
 *
 * A router status entry (Tor dir-spec) has this "r" line:
 * r <nickname> <identity> <digest> <publication date> <publication time> <IPv4> <ORPort> <DirPort>
 * Token 0 is "r", so the IPv4 address is token 6. The old code read token 5, which is the publication time.
 * That produced "00:00:00" as the relay IP (bug).
 */
object TorRelayIp {
    private val ipv4 = Regex("^(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})$")

    /** True for a dotted IPv4 address whose four octets are 0.255 and that is not 0.0.0.0. */
    fun isValidIpv4(ip: String): Boolean {
        val m = ipv4.matchEntire(ip) ?: return false
        val octets = m.groupValues.drop(1).map { it.toInt() }
        return octets.all { it in 0..255 } && octets.any { it != 0 }
    }

    /** The IPv4 address of a router status entry, or "" when it is missing or not a valid address. */
    fun fromRouterStatus(entry: String): String {
        val line = entry.lineSequence().firstOrNull { it.startsWith("r ") } ?: return ""
        val ip = line.split(" ").getOrNull(6) ?: return ""
        return if (isValidIpv4(ip)) ip else ""
    }

    /** The nickname of a router status entry, or "". */
    fun nicknameFromRouterStatus(entry: String): String {
        val line = entry.lineSequence().firstOrNull { it.startsWith("r ") } ?: return ""
        return line.split(" ").getOrNull(1) ?: ""
    }
}
