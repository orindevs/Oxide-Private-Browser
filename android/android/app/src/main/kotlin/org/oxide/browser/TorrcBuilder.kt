package org.oxide.browser

/**
 * Builds the text of Tor's torrc. Kept free of Android types so it can be tested on the JVM
 * (tools/torrc_check.sh). Tor reads this file at launch, so bridge lines must be in it before start.
 */
object TorrcBuilder {
    /** A plain bridge line: IPv4 or [IPv6], a port, and an optional 40-hex fingerprint. */
    val BRIDGE_LINE = Regex("""(\[[0-9A-Fa-f:.]+\]|\d{1,3}(\.\d{1,3}){3}):\d{1,5}( [0-9A-Fa-f]{40})?""")

    /** Checks syntax plus IPv4 octet range (0.255) and TCP port range (1.65535). */
    fun isValidBridgeLine(line: String): Boolean {
        if (!BRIDGE_LINE.matches(line)) return false
        val endpoint = line.substringBefore(' ')
        val port = endpoint.substringAfterLast(':').toIntOrNull() ?: return false
        if (port !in 1..65535) return false
        val host = endpoint.substringBeforeLast(':')
        if (!host.startsWith("[")) {
            val octets = host.split('.')
            if (octets.size != 4 || octets.any { (it.toIntOrNull() ?: -1) !in 0..255 }) return false
        }
        return true
    }

    /**
     * Returns the torrc text, or null when any bridge line is not a plain address line.
     *
     * [geoipPath] and [geoip6Path] add GeoIPFile and GeoIPv6File. Without them Tor cannot map a relay
     * address to a country, so every relay shows as "??". tor-android does not write these lines itself, and this
     * torrc replaces its default. Each path must be an absolute path with no line break. Otherwise it is left out.
     */
    fun build(bridgeLines: List<String>, geoipPath: String? = null, geoip6Path: String? = null): String? {
        val lines = ArrayList<String>()
        if (bridgeLines.isEmpty()) {
            lines.add("UseBridges 0")
        } else {
            if (bridgeLines.any { !isValidBridgeLine(it) }) return null
            lines.add("UseBridges 1")
            for (line in bridgeLines) lines.add("Bridge $line")
        }
        if (isSafePath(geoipPath)) lines.add("GeoIPFile $geoipPath")
        if (isSafePath(geoip6Path)) lines.add("GeoIPv6File $geoip6Path")
        return lines.joinToString("\n", postfix = "\n")
    }

    /**
     * An absolute path with no whitespace, control characters or quote, so it cannot
     * add or break a torrc line ( a space/tab used to produce a malformed line
     * and Tor failed to start instead of the line being omitted).
     */
    fun isSafePath(path: String?): Boolean =
        path != null && path.startsWith("/") && path.none { it.isWhitespace() || it.isISOControl() || it == '"' }
}
