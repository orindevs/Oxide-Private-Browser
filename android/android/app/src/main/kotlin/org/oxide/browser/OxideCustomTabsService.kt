package org.oxide.browser

import android.net.Uri
import android.os.Bundle
import androidx.browser.customtabs.CustomTabsService
import androidx.browser.customtabs.CustomTabsSessionToken

/**
 * Custom Tabs provider service: lets other apps discover Oxide as a Custom
 * Tabs provider (manifest intent-filter
 * `android.support.customtabs.action.CustomTabsService`) and open their
 * links in Oxide. The launch itself is the usual ACTION_VIEW intent to
 * [MainActivity], so the page opens through the external-link handling and
 * Settings decides the tab kind (private by default); Custom Tabs toolbar
 * extras from the calling app are not applied.
 *
 * Privacy: this service is deliberately inert. Warmup starts nothing,
 * mayLaunchUrl never prefetches, prerenders or stores the address, and no
 * session state is kept. Post-message channels, relationship validation
 * (Trusted Web Activity / origin claims) and file receiving are refused.
 */
class OxideCustomTabsService : CustomTabsService() {

    /** No prewarming: Oxide starts its engine on its own schedule. */
    override fun warmup(flags: Long): Boolean = true

    /** Sessions are accepted but not tracked; nothing is stored per caller. */
    override fun newSession(sessionToken: CustomTabsSessionToken): Boolean = true

    /**
     * The likely address is acknowledged and immediately forgotten: no
     * prefetch, no prerender, no DNS lookup, no record of what another app
     * is about to open.
     */
    override fun mayLaunchUrl(
        sessionToken: CustomTabsSessionToken,
        url: Uri?,
        extras: Bundle?,
        otherLikelyBundles: MutableList<Bundle>?,
    ): Boolean = true

    /** No provider commands are supported. */
    override fun extraCommand(commandName: String, args: Bundle?): Bundle? = null

    /** Toolbar visuals from the calling app are not applied. */
    override fun updateVisuals(sessionToken: CustomTabsSessionToken, bundle: Bundle?): Boolean =
        false

    /** No post-message channel between calling apps and pages. */
    override fun requestPostMessageChannel(
        sessionToken: CustomTabsSessionToken,
        postMessageOrigin: Uri,
    ): Boolean = false

    override fun postMessage(
        sessionToken: CustomTabsSessionToken,
        message: String,
        extras: Bundle?,
    ): Int = RESULT_FAILURE_DISALLOWED

    /** No origin/TWA relationship claims are validated or granted. */
    override fun validateRelationship(
        sessionToken: CustomTabsSessionToken,
        relation: Int,
        origin: Uri,
        extras: Bundle?,
    ): Boolean = false

    /** Files from calling apps (e.g. TWA splash images) are not received. */
    override fun receiveFile(
        sessionToken: CustomTabsSessionToken,
        uri: Uri,
        purpose: Int,
        extras: Bundle?,
    ): Boolean = false
}
