package org.oxide.browser

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri

/** What happened to an app link (intent, market, custom app schemes) that the page asked for. */
sealed class AppLinkResult {
    /** An app that can open the link was started. */
    object Opened : AppLinkResult()

    /** No app could open it, but an intent: link named an http(s) fallback page to load in the tab. */
    data class Fallback(val url: String) : AppLinkResult()

    /** Nothing could open it. The tab does not load it. */
    object Refused : AppLinkResult()
}

/**
 * Hands an app link to Android when a handler exists (OFF). Used only when deep-link blocking is
 * off; with blocking on (the default), the caller refuses the link before it gets here.
 */
fun openAppLink(context: Context, raw: String, scheme: String): AppLinkResult {
    return try {
        // Parse only to read the data URI and the fallback. The parsed intent itself is never started:
        // it can carry attacker-chosen flags, categories, extras, MIME type, clip data and target package.
        val parsed = if (scheme == "intent") {
            Intent.parseUri(raw, Intent.URI_INTENT_SCHEME)
        } else {
            Intent(Intent.ACTION_VIEW, Uri.parse(raw))
        }
        val fallback = if (scheme == "intent") parsed.getStringExtra("browser_fallback_url") else null
        val data = parsed.data
        val targetScheme = data?.scheme?.lowercase() ?: ""
        val unsafeScheme = data == null || targetScheme.isEmpty() || targetScheme == "file" ||
            targetScheme == "content" || targetScheme == "oxide" || targetScheme == "android-app" ||
            targetScheme == "intent"
        if (!unsafeScheme && data != null) {
            // A fresh VIEW intent with only the validated data URI. No package targeting, no extras.
            val intent = Intent(Intent.ACTION_VIEW, data).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            // No resolveActivity pre-check. Package visibility (<queries>) only covers
            // the schemes the manifest enumerates, so a handler for a custom app scheme is
            // invisible to resolveActivity and was wrongly refused. Starting the intent is not
            // subject to that visibility filter; a genuinely missing handler throws
            // ActivityNotFoundException, which falls through to the fallback/refusal below.
            try {
                context.startActivity(intent)
                return AppLinkResult.Opened
            } catch (e: ActivityNotFoundException) {
                // No handler installed: use the http(s) fallback when the link named one.
            }
        }
        val fallbackUri = fallback?.let { Uri.parse(it) }
        val fallbackScheme = fallbackUri?.scheme?.lowercase()
        if (fallback != null && (fallbackScheme == "https" || fallbackScheme == "http") &&
            !fallbackUri?.host.isNullOrEmpty()
        ) {
            AppLinkResult.Fallback(fallback)
        } else {
            AppLinkResult.Refused
        }
    } catch (e: Exception) {
        AppLinkResult.Refused
    }
}
