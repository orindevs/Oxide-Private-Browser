package org.oxide.browser

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import org.mozilla.geckoview.WebNotification
import org.mozilla.geckoview.WebNotificationDelegate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Web Notifications API -> Android notifications.
 * Only shown when SitePolicy allows the origin and it is not private browsing.
 * No push service is involved: GeckoView delivers page/service-worker
 * notifications created while the browser process is alive.
 */
object WebNotifications : WebNotificationDelegate {
    private const val CHANNEL = "oxide_web_notifications"
    private val nextId = AtomicInteger(7000)
    private val live = ConcurrentHashMap<Int, WebNotification>()
    private val liveHost = ConcurrentHashMap<Int, String>()
    private val liveTag = ConcurrentHashMap<String, Int>() // host|tag -> id
    private val recentShows = ConcurrentHashMap<String, ArrayDeque<Long>>()
    private const val MAX_LIVE_TOTAL = 20
    private const val MAX_LIVE_PER_ORIGIN = 5
    private const val MAX_SHOWS_PER_MINUTE = 10

    override fun onShowNotification(notification: WebNotification) {
        val ctx = GeckoEngine.appContext() ?: return
        if (notification.privateBrowsing) return
        val host = Uri.parse(notification.origin ?: "").host?.lowercase()?.trimEnd('.') ?: return
        if (host.isEmpty() || SitePolicy.value(host, "notifications") != "allow") return
        if (Build.VERSION.SDK_INT >= 33 &&
            ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        if (!nm.areNotificationsEnabled()) return
        // Per-origin rate limit: a page cannot spam notifications.
        val now = System.currentTimeMillis()
        val shows = recentShows.getOrPut(host) { ArrayDeque() }
        synchronized(shows) {
            while (shows.isNotEmpty() && now - shows.first() > 60_000L) shows.removeFirst()
            if (shows.size >= MAX_SHOWS_PER_MINUTE) return
            shows.addLast(now)
        }
        // Tag replacement: same host+tag replaces the live notification.
        val tag = notification.tag?.take(128)?.takeIf { it.isNotEmpty() }
        if (tag != null) {
            liveTag.remove("$host|$tag")?.let { oldId ->
                nm.cancel(oldId); live.remove(oldId); liveHost.remove(oldId)
            }
        }
        // Caps: dismiss oldest beyond per-origin / total limits.
        fun evict(idToEvict: Int) {
            nm.cancel(idToEvict)
            live.remove(idToEvict)?.dismiss()
            liveHost.remove(idToEvict)
            liveTag.entries.removeAll { it.value == idToEvict }
        }
        val sameHost = liveHost.entries.filter { it.value == host }.map { it.key }.sorted()
        if (sameHost.size >= MAX_LIVE_PER_ORIGIN) {
            sameHost.take(sameHost.size - MAX_LIVE_PER_ORIGIN + 1).forEach { evict(it) }
        }
        if (live.size >= MAX_LIVE_TOTAL) {
            live.keys.sorted().take(live.size - MAX_LIVE_TOTAL + 1).forEach { evict(it) }
        }
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Website notifications", NotificationManager.IMPORTANCE_DEFAULT)
        )
        val id = nextId.incrementAndGet()
        live[id] = notification
        liveHost[id] = host
        if (tag != null) liveTag["$host|$tag"] = id
        fun pending(action: String, code: Int): PendingIntent {
            val intent = Intent(ctx, WebNotificationReceiver::class.java)
                .setAction(action).putExtra("id", id)
            return PendingIntent.getBroadcast(
                ctx, code, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val built = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(notification.title?.take(120)?.ifBlank { host } ?: host)
            .setContentText(notification.text?.take(240) ?: "")
            .setSubText(host)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setContentIntent(pending(WebNotificationReceiver.ACTION_CLICK, id * 2))
            .setDeleteIntent(pending(WebNotificationReceiver.ACTION_DISMISS, id * 2 + 1))
            .build()
        try { nm.notify(id, built) } catch (_: Throwable) { live.remove(id) }
    }

    override fun onCloseNotification(notification: WebNotification) {
        val ctx = GeckoEngine.appContext() ?: return
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        for ((id, n) in live) if (n === notification) {
            nm.cancel(id); live.remove(id); liveHost.remove(id)
            liveTag.entries.removeAll { it.value == id }
        }
    }

    fun clicked(id: Int) { forget(id)?.click() }
    fun dismissed(id: Int) { forget(id)?.dismiss() }
    private fun forget(id: Int): WebNotification? {
        liveHost.remove(id)
        liveTag.entries.removeAll { it.value == id }
        return live.remove(id)
    }
}

class WebNotificationReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_CLICK = "org.oxide.browser.WEB_NOTIFICATION_CLICK"
        const val ACTION_DISMISS = "org.oxide.browser.WEB_NOTIFICATION_DISMISS"
    }
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra("id", -1)
        if (id < 0) return
        when (intent.action) {
            ACTION_CLICK -> {
                WebNotifications.clicked(id)
                val launch = Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                context.startActivity(launch)
            }
            ACTION_DISMISS -> WebNotifications.dismissed(id)
        }
    }
}
