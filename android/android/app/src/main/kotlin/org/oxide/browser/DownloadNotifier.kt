package org.oxide.browser

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build

/** "Download finished" notice. Skipped when notifications are off or not allowed. */
object DownloadNotifier {
    private const val CHANNEL_ID = "oxide_downloads"

    fun done(ctx: Context, jobId: Long, fileName: String, savedUri: Uri?) {
        // A notification problem must never propagate into the download worker.
        runCatching { show(ctx, jobId, fileName, savedUri) }
    }

    /**
     * VirusTotal quarantine notice: [blocked] a malicious file was deleted
     * unsaved; otherwise a finished download is held in staging until the
     * user saves or deletes it in Downloads. No open action — there is no
     * saved file to open.
     */
    fun attention(ctx: Context, jobId: Long, fileName: String, blocked: Boolean) {
        runCatching {
            if (Build.VERSION.SDK_INT >= 33 &&
                ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) return
            val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
            if (!nm.areNotificationsEnabled()) return
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, ctx.getString(R.string.download_channel_name), NotificationManager.IMPORTANCE_DEFAULT)
            )
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val openApp = PendingIntent.getActivity(
                ctx, 0, Intent(ctx, MainActivity::class.java).setAction(Intent.ACTION_MAIN), flags
            )
            val builder = Notification.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_oxide)
                .setContentTitle(
                    ctx.getString(
                        if (blocked) R.string.download_blocked_title
                        else R.string.download_quarantine_title
                    )
                )
                .setContentText(fileName)
                .setContentIntent(openApp)
                .setAutoCancel(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
            try {
                nm.notify(jobId.hashCode(), builder.build())
            } catch (_: SecurityException) {
                // Permission was revoked between the check and the call.
            }
        }
    }

    private fun show(ctx: Context, jobId: Long, fileName: String, savedUri: Uri?) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        if (!nm.areNotificationsEnabled()) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, ctx.getString(R.string.download_channel_name), NotificationManager.IMPORTANCE_DEFAULT)
        )
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val openApp = PendingIntent.getActivity(
            ctx, 0, Intent(ctx, MainActivity::class.java).setAction(Intent.ACTION_MAIN), flags
        )
        val builder = Notification.Builder(ctx, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_oxide)
            .setContentTitle(ctx.getString(R.string.download_done_title))
            .setContentText(fileName)
            .setContentIntent(openApp)
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
        val openUri = when {
            savedUri == null -> null
            savedUri.scheme == "content" -> savedUri
            savedUri.scheme == "file" -> savedUri.path?.let { path ->
                runCatching {
                    androidx.core.content.FileProvider.getUriForFile(ctx, "${ctx.packageName}.downloads", java.io.File(path))
                }.getOrNull()
            }
            else -> null
        }
        if (openUri != null) {
            // getType can throw SecurityException for a revoked grant; fall back to the
            // extension-based type instead of losing the whole notification.
            val mime = runCatching { ctx.contentResolver.getType(openUri) }.getOrNull()
                ?: DownloadEngine.mimeFor(fileName)
            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(openUri, mime)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val reqCode = (jobId xor (jobId ushr 32)).toInt()
            val viewPi = PendingIntent.getActivity(ctx, reqCode, view, flags)
            builder.addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(ctx, R.drawable.ic_notif_download),
                    ctx.getString(R.string.download_open),
                    viewPi
                ).build()
            )
        }
        try {
            nm.notify(jobId.hashCode(), builder.build())
        } catch (_: SecurityException) {
            // Permission was revoked between the check and the call. Nothing to show.
        }
    }
}
