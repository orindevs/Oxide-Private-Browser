// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build

/**
 * Update notice (channel `oxide_updates`), two kinds:
 *
 * - Play update available/downloaded (PlayUpdateManager): posted only
 *   when Google Play itself reports a newer Oxide for this user.
 *   Tapping opens Oxide with an action extra so Dart starts Play's
 *   flexible in-app update flow (or completes a downloaded one).
 * - Monthly calendar reminder (fallback for non-Play installs): Dart
 *   decides when a month has passed and passes translated title/body;
 *   tapping opens Oxide's Play Store listing.
 *
 * Skipped silently when notifications are off or not allowed — the
 * in-app dialog is the fallback.
 */
object UpdateReminderNotifier {
    private const val CHANNEL_ID = "oxide_updates"

    /** Fixed id: one reminder at a time, replaced rather than stacked. */
    private const val NOTIFICATION_ID = 0x4F585550 // "OXUP"

    /**
     * Play reports a newer Oxide (or a downloaded update waiting to
     * install). Text comes from localized resources in the in-app
     * language; tapping opens Oxide to start/complete the update.
     */
    fun showPlayUpdate(ctx: Context, downloaded: Boolean): Boolean {
        val local = PlayUpdateManager.localized(ctx)
        val title = local.getString(
            if (downloaded) R.string.update_downloaded_title
            else R.string.update_available_title
        )
        val body = local.getString(
            if (downloaded) R.string.update_downloaded_body
            else R.string.update_available_body
        )
        val target = Intent(ctx, MainActivity::class.java)
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
            .putExtra(
                MainActivity.EXTRA_PLAY_UPDATE_ACTION,
                if (downloaded) "complete" else "start",
            )
        return showNotice(ctx, title, body, target)
    }

    /** True when the notice was posted. Never throws. */
    fun show(ctx: Context, title: String, body: String): Boolean {
        // A PendingIntent cannot try/catch at tap time, so pick the
        // target that resolves now: Play Store app first, the https
        // listing (browser / Play web) when there is no market app.
        val target = playStoreIntent(ctx)
            .takeIf { it.resolveActivity(ctx.packageManager) != null }
            ?: playStoreWebIntent(ctx)
        return showNotice(ctx, title, body, target)
    }

    private fun showNotice(
        ctx: Context,
        title: String,
        body: String,
        target: Intent,
    ): Boolean =
        runCatching {
            if (Build.VERSION.SDK_INT >= 33 &&
                ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) return false
            val nm = ctx.getSystemService(NotificationManager::class.java)
                ?: return false
            if (!nm.areNotificationsEnabled()) return false
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    ctx.getString(R.string.update_channel_name),
                    NotificationManager.IMPORTANCE_DEFAULT,
                )
            )
            val flags =
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val open = PendingIntent.getActivity(ctx, NOTIFICATION_ID, target, flags)
            val builder = Notification.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_oxide)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setContentIntent(open)
                .setAutoCancel(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
            try {
                nm.notify(NOTIFICATION_ID, builder.build())
                true
            } catch (_: SecurityException) {
                // Permission was revoked between the check and the call.
                false
            }
        }.getOrDefault(false)

    /** Removes the notice (the user already acted on the in-app dialog). */
    fun cancel(ctx: Context) {
        runCatching {
            ctx.getSystemService(NotificationManager::class.java)
                ?.cancel(NOTIFICATION_ID)
        }
    }

    /**
     * Opens Oxide's Play Store listing: `market://` first, https as the
     * fallback when no Play Store app answers. True when either opened.
     */
    fun openPlayStore(ctx: Context): Boolean {
        for (intent in listOf(playStoreIntent(ctx), playStoreWebIntent(ctx))) {
            try {
                ctx.startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
                // Try the next form.
            } catch (_: Exception) {
                // Any other launch failure: still try the fallback.
            }
        }
        return false
    }

    private fun playStoreIntent(ctx: Context): Intent =
        Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=${ctx.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    private fun playStoreWebIntent(ctx: Context): Intent =
        Intent(
            Intent.ACTION_VIEW,
            Uri.parse(
                "https://play.google.com/store/apps/details?id=${ctx.packageName}"
            ),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
}
