// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
package org.oxide.browser

import android.media.MediaDrm
import java.util.UUID

/**
 * Honest DRM (Widevine) support probe.
 *
 * GeckoView plays EME protected media through Android's own MediaDrm /
 * Widevine CDM — there is no bundled CDM and Oxide never bypasses DRM.
 * This only *reads* what the phone reports (scheme support, security
 * level, version, HDCP) so Settings and the permission prompt can tell
 * the truth. It never reads the device-unique id / system id: those are
 * identifiers and Oxide has no business touching them.
 */
object DrmSupport {
    /** Widevine scheme UUID (public, from Android's MediaDrm docs). */
    private val WIDEVINE_UUID: UUID =
        UUID.fromString("edef8ba9-79d6-4ace-a3c8-27dcd51d21ed")

    @Volatile
    private var cached: Map<String, Any?>? = null

    /** True when Android reports a Widevine CDM on this phone. Cached. */
    fun isAvailable(): Boolean = probe()["available"] == true

    /**
     * Real values from [MediaDrm], or available=false when the scheme is
     * unsupported / the CDM cannot be opened. Strings are trimmed and
     * length-capped; empty means "the phone did not say", never invented.
     */
    fun probe(): Map<String, Any?> {
        cached?.let { return it }
        val result = try {
            if (!MediaDrm.isCryptoSchemeSupported(WIDEVINE_UUID)) {
                mapOf<String, Any?>("ok" to true, "available" to false)
            } else {
                val drm = MediaDrm(WIDEVINE_UUID)
                try {
                    fun prop(name: String): String = try {
                        (drm.getPropertyString(name) ?: "").trim().take(64)
                    } catch (_: Throwable) {
                        ""
                    }
                    mapOf<String, Any?>(
                        "ok" to true,
                        "available" to true,
                        // e.g. "L1" (hardware) or "L3" (software).
                        "securityLevel" to prop("securityLevel"),
                        "version" to prop(MediaDrm.PROPERTY_VERSION),
                        "hdcpLevel" to prop("hdcpLevel"),
                        "maxHdcpLevel" to prop("maxHdcpLevel"),
                    )
                } finally {
                    try {
                        drm.release()
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
            // Unsupported scheme / CDM failure: report unavailable, never guess.
            mapOf<String, Any?>("ok" to true, "available" to false)
        }
        cached = result
        return result
    }
}
