package org.oxide.browser

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.IBinder
import android.os.PowerManager
import android.view.KeyEvent
import android.widget.RemoteViews
import org.mozilla.geckoview.MediaSession as GeckoMediaSession

/**
 * Background audio (Brave-style Background Play). Started as soon as a
 * standard tab's playing video stops being the foreground visible page —
 * leaving the app (Home, app switch, screen lock), switching to any other
 * tab, going to in-app Home, or opening the tab grid / a full-screen
 * screen over the page — while the setting is on. Stopped when that
 * tab/page is the foreground visible page again. A mediaPlayback foreground service +
 * Android MediaSession give the notification and lock-screen controls
 * (play/pause, stop, next/previous and seek when the site supports them).
 * Private/Tor tabs never qualify (MediaPlayback re-checks). Stops on task
 * removal, on Stop, and when the controlled tab goes away. Pausing from the
 * notification keeps the service so Play can resume the same tab.
 *
 * Track transitions (one track ends, the next autoplays) must not drop the
 * notification: MediaPlayback retains the controlled tab through the
 * ended/pause/navigation gap, and every refresh here re-asserts the
 * foreground notification (ongoing, buffering state) instead of merely
 * notifying, so a dismissed or stale notification is re-posted as the
 * foreground-service notification and updated in place when the next
 * track's metadata/play report lands. If this service is destroyed
 * unexpectedly mid-session, MediaPlayback keeps the session wanted and
 * the next media report restarts it; a deliberate Stop clears that first.
 */
class PlaybackService : Service() {
    private var session: MediaSession? = null
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private var wakeLock: PowerManager.WakeLock? = null
    /** Paused by a transient audio-focus loss (call/navigation): resume on regain. */
    private var resumeOnFocusGain = false
    /** Deliberate teardown in progress: refresh must not re-post the notification. */
    private var stopping = false
    /** Signature of the notification last posted via startForeground (see showForeground). */
    private var lastShownSignature: String? = null
    /** Last time showForeground verified the notification is still posted (dismissal check). */
    private var lastPostedCheckMs: Long = 0L
    /** vivo SuperX island extras were shown and not yet gracefully unmounted. */
    private var islandShown: Boolean = false
    /** vivo scene registration attempted (once per service instance is enough). */
    private var islandSceneRegistered: Boolean = false
    /**
     * One-second progress ticker while playing: the notification's
     * progress bar/times (and the media session position) advance with
     * playback instead of freezing at the last position the site
     * reported — YouTube reports position once at 0:00 and then rarely.
     */
    private val progressHandler = Handler(Looper.getMainLooper())
    private var progressTickScheduled: Boolean = false
    private val progressTicker = Runnable {
        progressTickScheduled = false
        if (!stopping && MediaPlayback.controlled != null) refresh()
    }

    private fun scheduleProgressTicker() {
        if (progressTickScheduled || stopping) return
        if (!MediaPlayback.playingNow || MediaPlayback.durationMs() <= 0) return
        progressTickScheduled = true
        progressHandler.postDelayed(progressTicker, 1_000L)
    }

    private fun cancelProgressTicker() {
        progressHandler.removeCallbacks(progressTicker)
        progressTickScheduled = false
    }

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            // Headphones unplugged / Bluetooth dropped: pause instead of
            // blasting from the speaker, like every media app.
            if (MediaPlayback.playingNow) MediaPlayback.setPlayback(false)
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                resumeOnFocusGain = false
                if (MediaPlayback.playingNow) MediaPlayback.setPlayback(false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                resumeOnFocusGain = MediaPlayback.playingNow
                if (MediaPlayback.playingNow) MediaPlayback.setPlayback(false)
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                if (resumeOnFocusGain) {
                    resumeOnFocusGain = false
                    MediaPlayback.setPlayback(true)
                }
            }
            // LOSS_TRANSIENT_CAN_DUCK: system ducks our audio; keep playing.
        }
    }

    override fun onCreate() {
        super.onCreate()
        createChannel()
        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        // The page reports play/pause/metadata through MediaPlayback; rebuild the
        // notification and media-session state each time so they never show
        // the opposite of what is playing. Attach with this instance as the
        // token so a stale onDestroy cannot detach a restarted service.
        MediaPlayback.onServiceRestartNeeded = { restart(applicationContext) }
        MediaPlayback.attachService(this) { refresh() }
        session = MediaSession(this, "OxidePlayback").apply {
            // Island / Now Bar / lock-screen surfaces (Origin Island,
            // HyperIsland, Samsung Now Bar, OnePlus Live Alerts, Pixel
            // media controls) all read this session: declare that it
            // handles media buttons + transport, and where a tap lands.
            @Suppress("DEPRECATION")
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            setSessionActivity(openAppPendingIntent())
            // Headset/Bluetooth media buttons must have a manifest receiver
            // to land on (Chrome and Media3 apps declare one; without it
            // some OEM surfaces never route buttons to a browser session).
            setMediaButtonReceiver(
                PendingIntent.getBroadcast(
                    this@PlaybackService, 5,
                    Intent(this@PlaybackService, MediaButtonReceiver::class.java)
                        .setAction(Intent.ACTION_MEDIA_BUTTON)
                        .putExtra(MediaButtonReceiver.EXTRA_TOKEN, mintMediaButtonToken()),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
            )
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() { MediaPlayback.setPlayback(true) }
                override fun onPause() { MediaPlayback.setPlayback(false) }
                override fun onStop() { stopPlaybackAndSelf() }
                override fun onSeekTo(pos: Long) { MediaPlayback.seekTo(pos) }
                override fun onSkipToNext() { MediaPlayback.nextTrack() }
                override fun onSkipToPrevious() { MediaPlayback.previousTrack() }
                override fun onRewind() {
                    MediaPlayback.seekTo((MediaPlayback.positionMs() - 10_000L).coerceAtLeast(0L))
                }
                override fun onFastForward() {
                    val duration = MediaPlayback.durationMs()
                    val target = MediaPlayback.positionMs() + 10_000L
                    MediaPlayback.seekTo(if (duration > 0) target.coerceAtMost(duration) else target)
                }
            })
        }
        try {
            registerReceiver(noisyReceiver, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        } catch (_: Throwable) { }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopPlaybackAndSelf()
                return START_NOT_STICKY
            }
            ACTION_NEXT -> MediaPlayback.nextTrack()
            ACTION_PREV -> MediaPlayback.previousTrack()
        }
        // A toggle builds its UI from the intended state, not the still-old
        // flag: the page confirms a moment later and refresh runs again.
        val playing = if (intent?.action == ACTION_TOGGLE) {
            val intended = !MediaPlayback.playingNow
            MediaPlayback.setPlayback(intended)
            intended
        } else {
            MediaPlayback.playingNow
        }
        if (MediaPlayback.controlled == null || !OxideNativeFlags.backgroundPlay) {
            // Started (or restarted) after the session already ended, e.g. a
            // stale notification action: satisfy the foreground-service
            // contract, then go away without leaving a notification behind.
            showForeground(false)
            stopSessionAndSelf()
            return START_NOT_STICKY
        }
        publishSession(playing)
        showForeground(playing, force = true)
        applyPowerState(playing)
        scheduleProgressTicker()
        return START_NOT_STICKY
    }

    /** Swiping the app from recents ends background audio. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopping = true
        MediaPlayback.stopPlayback()
        unmountIsland()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        cancelProgressTicker()
        // Detach only: backgroundWanted is cleared by the deliberate-end
        // paths before they destroy us, so if it is still set this destroy
        // was unexpected and MediaPlayback may restart us on the next
        // media report instead of leaving audio without a notification.
        MediaPlayback.detachService(this)
        // External stop (back on the playing tab) reaches us only here:
        // unmount the vivo island pill instead of leaving it hanging.
        unmountIsland()
        try { unregisterReceiver(noisyReceiver) } catch (_: Throwable) { }
        abandonAudioFocus()
        releaseWakeLock()
        session?.isActive = false
        session?.release()
        session = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun stopPlaybackAndSelf() {
        stopping = true
        cancelProgressTicker()
        // Clears backgroundWanted/retention first (posted), so trailing
        // pause/navigation/metadata reports cannot revive the session.
        MediaPlayback.stopPlayback()
        unmountIsland()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** Session over without touching page playback (tab gone, setting off, stale start). */
    private fun stopSessionAndSelf() {
        stopping = true
        cancelProgressTicker()
        MediaPlayback.endBackgroundSession()
        unmountIsland()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /**
     * Post (or re-post) the notification as the foreground-service
     * notification. Re-asserting startForeground on every refresh — rather
     * than NotificationManager.notify — is what keeps it persistent across
     * track transitions: if the user dismissed it (Android 14+ allows
     * dismissing FGS notifications) or an OEM surface dropped the paused/
     * buffering copy, the next state/metadata change puts the ongoing
     * media notification back instead of updating a notification that is
     * no longer there.
     */
    private fun showForeground(playing: Boolean, force: Boolean = false) {
        // Position-state reports refresh us far more often than the
        // notification itself changes; re-posting the FGS notification on
        // every tick churns SystemUI for nothing (the media session above
        // already carries the live position). Re-assert startForeground
        // whenever anything the notification shows actually changes —
        // play/pause, entering/leaving a track transition, new
        // title/artist/host/artwork — which covers every point where the
        // notification used to disappear.
        val signature = listOf(
            playing, MediaPlayback.isTransitioning(),
            MediaPlayback.title(), MediaPlayback.artist(), MediaPlayback.host(),
            System.identityHashCode(MediaPlayback.artwork()),
            // The notification now carries the in-app progress bar and
            // times, so each elapsed second while playing is a visible
            // change worth re-posting (the ticker drives this).
            if (MediaPlayback.durationMs() > 0 && !MediaPlayback.isTransitioning()) {
                MediaPlayback.positionMs() / 1_000L
            } else {
                -1L
            },
        ).joinToString("|")
        if (!force && signature == lastShownSignature) {
            // Signature unchanged, but the user/OEM may have dismissed the
            // notification since (Android 14+ allows dismissing FGS
            // notifications; OriginOS drops some paused copies). Verify
            // throttled — position reports arrive far more often — and
            // re-post if it is actually gone instead of updating a
            // notification that no longer exists.
            val now = android.os.SystemClock.uptimeMillis()
            if (now - lastPostedCheckMs < 5_000L) return
            lastPostedCheckMs = now
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            val stillPosted = try {
                nm?.activeNotifications?.any { it.id == NOTIF_ID } == true
            } catch (_: Throwable) { true }
            if (stillPosted) return
        }
        lastShownSignature = signature
        val notification = buildNotification(playing)
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIF_ID, notification)
            }
        } catch (_: Throwable) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            try { nm?.notify(NOTIF_ID, notification) } catch (_: Throwable) { }
        }
    }

    /**
     * Wake lock + audio focus while playing, and through a track
     * transition: releasing them in the ended→autoplay gap let the CPU
     * sleep / focus move on before the next track loaded, which could
     * stall or kill the very playback the notification describes. A
     * deliberate pause releases the wake lock as before.
     */
    private fun applyPowerState(playing: Boolean) {
        if (playing || MediaPlayback.isTransitioning()) {
            requestAudioFocus()
            acquireWakeLock()
        } else {
            releaseWakeLock()
        }
    }

    /** Rebuilds media-session state + notification from current MediaPlayback state. */
    private fun refresh() {
        if (stopping) return
        // Controlled tab closed, transition expired with no next track, or
        // the setting was turned off: nothing left to control, so the
        // service and notification go away. A mere pause/ended/navigation
        // between tracks does NOT land here any more — MediaPlayback
        // retains the controlled tab through the transition, so refresh
        // re-posts the notification (buffering) until the next track plays.
        if (MediaPlayback.controlled == null || !OxideNativeFlags.backgroundPlay) {
            stopSessionAndSelf()
            return
        }
        val playing = MediaPlayback.playingNow
        publishSession(playing)
        applyPowerState(playing)
        showForeground(playing)
        scheduleProgressTicker()
    }

    private fun publishSession(playing: Boolean) {
        val s = session ?: return
        val title = MediaPlayback.title()
        val artist = MediaPlayback.artist()
        val album = MediaPlayback.album()
        val meta = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST, artist)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, artist)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_DESCRIPTION, MediaPlayback.host())
            .putString(MediaMetadata.METADATA_KEY_MEDIA_ID, "oxide-background-audio")
        // Omit a blank album instead of publishing an empty string: some
        // OEM media surfaces treat present-but-empty fields as a broken
        // session and drop the capsule.
        if (album.isNotBlank()) meta.putString(MediaMetadata.METADATA_KEY_ALBUM, album)
        val transitioning = MediaPlayback.isTransitioning()
        val duration = MediaPlayback.durationMs()
        // Between tracks the old duration/position describe the previous
        // track; omit them until the next track's own metadata/position
        // reports land (metadataChanged refreshes us in place).
        if (duration > 0 && !transitioning) meta.putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
        // Artwork under every key OEM islands look at; Oxide mark as
        // fallback so the capsule never shows a blank/grey tile.
        val art = normalizedArtwork(MediaPlayback.artwork()) ?: fallbackArtwork()
        if (art != null) {
            meta.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art)
            meta.putBitmap(MediaMetadata.METADATA_KEY_ART, art)
            meta.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, art)
        }
        s.setMetadata(meta.build())

        // Next/previous are always offered: sites that expose Web Media
        // Session track handlers use them, and YouTube (which often does
        // not report NEXT/PREVIOUS through Gecko) falls back to its own
        // player next/previous controls in the content script.
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS
        val features = MediaPlayback.features()
        if (features and GeckoMediaSession.Feature.SEEK_TO != 0L || duration > 0) {
            actions = actions or PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_REWIND or PlaybackState.ACTION_FAST_FORWARD
        }
        val position = if (transitioning) -1L else MediaPlayback.positionMs()
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(
                    when {
                        playing && !transitioning -> PlaybackState.STATE_PLAYING
                        // Ended/next-loading (or Next just pressed): BUFFERING
                        // keeps lock-screen/island surfaces showing the
                        // session instead of dropping it as paused-and-done.
                        transitioning -> PlaybackState.STATE_BUFFERING
                        else -> PlaybackState.STATE_PAUSED
                    },
                    if (position >= 0) position else PlaybackState.PLAYBACK_POSITION_UNKNOWN,
                    if (playing && !transitioning) MediaPlayback.rate() else 0f,
                )
                .setBufferedPosition(if (position >= 0) position else 0L)
                .build()
        )
        // Keep the session tap target on the current playing tab.
        s.setSessionActivity(openAppPendingIntent())
        s.isActive = true
    }

    private fun servicePendingIntent(requestCode: Int, action: String): PendingIntent =
        PendingIntent.getService(
            this, requestCode,
            Intent(this, PlaybackService::class.java).setAction(action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

    private fun buildNotification(playing: Boolean): Notification {
        val openApp = openAppPendingIntent()
        val transitioning = MediaPlayback.isTransitioning()
        val durationMs = MediaPlayback.durationMs()
        val positionMs = MediaPlayback.positionMs()
        val timeText = if (durationMs > 0 && !transitioning) {
            "${formatMediaTime(positionMs)} / ${formatMediaTime(durationMs)}"
        } else {
            ""
        }
        val artistLine = listOf(MediaPlayback.artist(), timeText)
            .filter { it.isNotBlank() }.joinToString(" · ")
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_oxide)
            .setContentTitle(MediaPlayback.title())
            .setContentText(artistLine)
            .setSubText(MediaPlayback.host())
            .setContentIntent(openApp)
            .setDeleteIntent(servicePendingIntent(4, ACTION_STOP))
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                Notification.Builder(this, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_stat_oxide)
                    .setContentTitle("Oxide")
                    .setContentText("Background audio")
                    .build()
            )
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            // Ongoing for the whole session, not just while playing: the
            // paused/buffering copy between tracks was swipe-dismissible
            // (and dropped by some OEM surfaces), taking the controls with
            // it. Stop remains the deliberate way out; where the platform
            // still lets the user dismiss an FGS notification, the delete
            // intent above routes that to the same Stop.
            .setOngoing(true)
            .setColor(0xFFFF6B2B.toInt())
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        val art = normalizedArtwork(MediaPlayback.artwork()) ?: fallbackArtwork()
        art?.let { builder.setLargeIcon(it) }

        // Compact view: previous, play/pause, next. Stop stays as the
        // fourth expanded action (and swipe/delete also stops).
        val compact = ArrayList<Int>()
        var index = 0
        builder.addAction(
            Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.ic_notif_prev),
                "Previous", servicePendingIntent(2, ACTION_PREV)
            ).build()
        )
        compact.add(index++)
        builder.addAction(
            Notification.Action.Builder(
                Icon.createWithResource(
                    this, if (playing) R.drawable.ic_notif_pause else R.drawable.ic_notif_play
                ),
                if (playing) "Pause" else "Play",
                servicePendingIntent(1, ACTION_TOGGLE)
            ).build()
        )
        compact.add(index++)
        builder.addAction(
            Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.ic_notif_next),
                "Next", servicePendingIntent(3, ACTION_NEXT)
            ).build()
        )
        compact.add(index++)
        builder.addAction(
            Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.ic_notif_stop),
                "Stop", servicePendingIntent(4, ACTION_STOP)
            ).build()
        )

        // Progress bar like the in-app Now Playing card: setProgress
        // for surfaces that render the standard bar, plus a decorated
        // media custom view (artwork/title/artist/orange progress bar/
        // times) so the notification panel itself looks like the app
        // card. DecoratedMediaCustomViewStyle keeps the media-session
        // association, compact actions and lock-screen/QS controls.
        if (durationMs > 0 && !transitioning) {
            builder.setProgress(
                (durationMs / 1_000L).toInt().coerceAtLeast(1),
                (positionMs / 1_000L).toInt().coerceAtLeast(0),
                false
            )
        } else if (transitioning) {
            builder.setProgress(0, 0, true)
        }
        builder.setCustomContentView(mediaRemoteViews(expanded = false, art = art))
        builder.setCustomBigContentView(mediaRemoteViews(expanded = true, art = art))
        val token = session?.sessionToken
        if (token != null) {
            builder.setStyle(
                Notification.DecoratedMediaCustomViewStyle()
                    .setMediaSession(token)
                    .setShowActionsInCompactView(*compact.toIntArray())
            )
        } else {
            builder.setStyle(Notification.DecoratedCustomViewStyle())
        }
        // vivo/iQOO OriginOS: Origin Player only follows allowlisted
        // packages, so this notification also carries vivo's SuperX
        // island extras (own package, no impersonation) — see
        // addVivoIslandExtras. No-op everywhere else.
        if (isVivoIslandDevice()) addVivoIslandExtras(builder, playing, art)
        return builder.build()
    }

    /** m:ss (h:mm:ss past an hour), --:-- when unknown. */
    private fun formatMediaTime(ms: Long): String {
        if (ms < 0) return "--:--"
        val total = ms / 1_000L
        val h = total / 3_600L
        val m = (total % 3_600L) / 60L
        val sec = (total % 60L).toString().padStart(2, '0')
        return if (h > 0) "$h:${m.toString().padStart(2, '0')}:$sec" else "$m:$sec"
    }

    /**
     * The Now Playing card as notification content: same artwork,
     * title, artist, orange progress bar and position/duration times
     * as Home. Rebuilt on every refresh; the one-second ticker keeps
     * the bar and times moving while playing.
     */
    private fun mediaRemoteViews(expanded: Boolean, art: Bitmap?): RemoteViews {
        val views = RemoteViews(
            packageName,
            if (expanded) R.layout.notification_media_expanded
            else R.layout.notification_media_compact
        )
        val transitioning = MediaPlayback.isTransitioning()
        val durationMs = MediaPlayback.durationMs()
        val positionMs = MediaPlayback.positionMs()
        views.setTextViewText(R.id.media_title, MediaPlayback.title())
        views.setTextViewText(R.id.media_artist, MediaPlayback.artist())
        if (art != null) {
            views.setImageViewBitmap(R.id.media_artwork, art)
        } else {
            views.setImageViewResource(R.id.media_artwork, R.drawable.ic_stat_oxide)
        }
        if (durationMs > 0 && !transitioning) {
            val permille = ((positionMs.coerceAtLeast(0L) * 1_000L) / durationMs)
                .toInt().coerceIn(0, 1_000)
            views.setProgressBar(R.id.media_progress, 1_000, permille, false)
        } else {
            views.setProgressBar(R.id.media_progress, 1_000, 0, transitioning)
        }
        if (expanded) {
            views.setTextViewText(
                R.id.media_position,
                if (transitioning) "--:--" else formatMediaTime(positionMs)
            )
            views.setTextViewText(
                R.id.media_duration,
                if (transitioning) "--:--" else formatMediaTime(durationMs)
            )
        }
        views.setOnClickPendingIntent(R.id.media_root, openAppPendingIntent())
        // Thumbnail tap explicitly: same playing tab, no reload.
        views.setOnClickPendingIntent(R.id.media_artwork, openAppPendingIntent())
        return views
    }

    // ---- Vivo Origin Island (SuperX) -----------------------------------
    // Origin Player (the island/lock-screen/widget media surface) only
    // follows packages on vivo's own allowlist — Spotify, Apple Music,
    // YouTube Music, Chinese music apps — and no standard MediaSession,
    // however complete, joins that list (SimpMusic's vivo build works
    // around it by shipping under Spotify's package name; Oxide does not
    // impersonate another app). Separately, OriginOS renders an island
    // pill for notifications carrying `notification.superx.*` extras,
    // which any app may post from its own package. The wire format below
    // is implemented from the protocol documentation in the MIT-licensed
    // originos-toolkit project (docs/ORIGINISLAND.md), which reverse-
    // engineered it from OriginOS 6; see docs/DYNAMIC_ISLAND.md. It is
    // undocumented by vivo, so every step is best-effort and brand-gated:
    // if a build ignores the extras, the standard media notification and
    // session above are exactly what remains. The pill is a display
    // surface (title/artist/progress, tap opens Oxide); transport
    // controls stay on the notification/lock screen/session.

    private fun isVivoIslandDevice(): Boolean {
        val brand = Build.BRAND.orEmpty()
        val manufacturer = Build.MANUFACTURER.orEmpty()
        return brand.contains("vivo", ignoreCase = true) ||
            brand.contains("iqoo", ignoreCase = true) ||
            manufacturer.contains("vivo", ignoreCase = true) ||
            manufacturer.contains("iqoo", ignoreCase = true)
    }

    /** Whole-percent playback progress for the island ring, -1 when unknown. */
    private fun islandProgressPercent(): Int {
        val duration = MediaPlayback.durationMs()
        val position = MediaPlayback.positionMs()
        if (duration <= 0 || position < 0) return -1
        return ((position * 100) / duration).toInt().coerceIn(0, 100)
    }

    private fun addVivoIslandExtras(builder: Notification.Builder, playing: Boolean, art: Bitmap?) {
        try {
            registerIslandScene()
            val title = MediaPlayback.title()
            val artist = MediaPlayback.artist()
            val host = MediaPlayback.host()
            val transitioning = MediaPlayback.isTransitioning()
            val percent = islandProgressPercent()
            // Right-side templates: 1 rhythm, 2 progress, 3 loading,
            // 4 text+icon. The progress card (template 2) only resolves
            // while progress is meaningfully underway.
            val progressMode = playing && !transitioning && percent in 1 until 100
            val rightTemplate = when {
                transitioning -> 3
                progressMode -> 2
                playing -> 1
                else -> 4
            }
            // One Icon instance in every bundle, as the framework expects.
            val icon = art?.let { Icon.createWithBitmap(it) }
                ?: Icon.createWithResource(this, R.drawable.ic_stat_oxide)
            val accent = 0xFFFF6B2B.toInt()

            val extras = Bundle()
            extras.putInt("notification.superx.operation", 0) // show
            extras.putBoolean("notification.superx.showNotify", true)
            extras.putInt("notification.superx.template", if (progressMode) 2 else 1)
            extras.putString("notification.superx.scene", ISLAND_SCENE)
            extras.putInt("notification.superx.changedRecord", 0)

            val baseInfos = Bundle()
            baseInfos.putCharSequence("notification.superx.baseInfos.title", title)
            baseInfos.putCharSequence("notification.superx.baseInfos.content", artist)
            baseInfos.putParcelable("notification.superx.baseInfos.icon", icon)
            if (host.isNotBlank()) {
                baseInfos.putInt("notification.superx.baseInfos.subInfo", 1)
                baseInfos.putString("notification.superx.baseInfos.subText", host)
            }
            extras.putBundle("notification.superx.baseInfos", baseInfos)

            // Capsule: required for the framework's template resolution.
            val capsule = Bundle()
            capsule.putInt("notification.superx.capsule.state", 1)
            capsule.putCharSequence("notification.superx.capsule.content", title)
            capsule.putParcelable("notification.superx.capsule.icon", icon)
            extras.putBundle("notification.superx.capsule", capsule)

            val infos = Bundle()
            if (progressMode) {
                infos.putInt("notification.superx.infos.progress", percent)
                infos.putInt("notification.superx.infos.progressColor", accent)
                infos.putParcelableArrayList(
                    "notification.superx.infos.nodeIcon", arrayListOf(icon, icon)
                )
                infos.putParcelable("notification.superx.infos.indicatorIcon", icon)
                infos.putInt("notification.superx.infos.indicatorLoc", 1)
            } else {
                infos.putString(
                    "notification.superx.infos.describe",
                    host.ifBlank { title }
                )
                infos.putString("notification.superx.infos.coreInfo", artist)
                infos.putParcelable("notification.superx.infos.image", icon)
            }
            extras.putBundle("notification.superx.infos", infos)

            val shortInfos = Bundle()
            shortInfos.putString(
                "notification.superx.shortInfos.describeShort",
                host.ifBlank { title }
            )
            shortInfos.putString("notification.superx.shortInfos.coreInfoShort", artist)
            shortInfos.putParcelable("notification.superx.shortInfos.image", icon)
            extras.putBundle("notification.superx.shortInfos", shortInfos)

            val island = Bundle()
            island.putInt("island.superx.leftTemplate", 1)
            island.putInt("island.superx.rightTemplate", rightTemplate)
            val left = Bundle()
            left.putString("island.superx.leftInfo.content", title)
            left.putParcelable("island.superx.leftInfo.icon", icon)
            island.putBundle("island.superx.leftInfo", left)
            val right = Bundle()
            when (rightTemplate) {
                1 -> {
                    right.putInt("island.superx.rightInfo.waveState", 1)
                    right.putIntegerArrayList(
                        "island.superx.rightInfo.waveColor", arrayListOf(accent)
                    )
                }
                2 -> {
                    right.putInt("island.superx.rightInfo.progressValue", percent)
                    right.putInt("island.superx.rightInfo.progressState", 0)
                    right.putInt("island.superx.rightInfo.progressColor", accent)
                }
                3 -> right.putInt("island.superx.rightInfo.loadingColor", accent)
                else -> {
                    right.putString("island.superx.rightInfo.content", artist)
                    right.putParcelable("island.superx.rightInfo.icon", icon)
                }
            }
            island.putBundle("island.superx.rightInfo", right)
            extras.putBundle("notification.superx.island", island)

            builder.addExtras(extras)
            islandShown = true
        } catch (_: Throwable) {
            // Undocumented OEM extras must never break the notification.
        }
    }

    /**
     * vivo's own island clients register their scene through a hidden
     * NotificationManager method before the first island; do the same,
     * best-effort. Absent/blocked on other builds — extras still ride.
     */
    private fun registerIslandScene() {
        if (islandSceneRegistered) return
        islandSceneRegistered = true
        try {
            val method = NotificationManager::class.java.getMethod(
                "setSuperXInfosSceneList",
                MutableList::class.java, MutableList::class.java,
                MutableList::class.java, MutableList::class.java
            )
            method.invoke(
                getSystemService(Context.NOTIFICATION_SERVICE),
                arrayListOf(ISLAND_SCENE), arrayListOf("true"),
                arrayListOf(packageName), arrayListOf("true")
            )
        } catch (_: Throwable) { }
    }

    /** Graceful island unmount (operation = 2), then cancel. vivo only. */
    private fun unmountIsland() {
        if (!islandShown) return
        islandShown = false
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            val end = Bundle()
            end.putInt("notification.superx.operation", 2)
            val notification = Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_oxide)
                .addExtras(end)
                .build()
            nm.notify(NOTIF_ID, notification)
            nm.cancel(NOTIF_ID)
        } catch (_: Throwable) { }
    }

    /**
     * Artwork safe to parcel to SystemUI/OEM surfaces: software bitmap,
     * at most 512px on the long side, never recycled. A hardware-config
     * or oversized bitmap can make the whole media notification fail to
     * post on some OEM builds, taking the island/lock controls with it.
     */
    private fun normalizedArtwork(bmp: Bitmap?): Bitmap? {
        if (bmp == null || bmp.isRecycled || bmp.width <= 0 || bmp.height <= 0) return null
        return try {
            val maxSide = maxOf(bmp.width, bmp.height)
            val scaled = if (maxSide > 512) {
                val scale = 512f / maxSide
                Bitmap.createScaledBitmap(
                    bmp,
                    (bmp.width * scale).toInt().coerceAtLeast(1),
                    (bmp.height * scale).toInt().coerceAtLeast(1),
                    true
                )
            } else bmp
            if (scaled.config == Bitmap.Config.HARDWARE) {
                scaled.copy(Bitmap.Config.ARGB_8888, false)
            } else scaled
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Tap target for the notification/thumbnail/session: opens Oxide
     * on the exact playing tab (Dart selects it as-is, no reload),
     * not merely the app wherever it was left.
     */
    private fun openAppPendingIntent(): PendingIntent =
        PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(
                    MainActivity.EXTRA_OPEN_MEDIA_TAB,
                    MediaPlayback.controlledTabId()
                ),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

    private var cachedFallbackArt: Bitmap? = null

    /** Oxide launcher mark as a bitmap, for sites with no artwork. */
    private fun fallbackArtwork(): Bitmap? {
        cachedFallbackArt?.let { return it }
        return try {
            val drawable = packageManager.getApplicationIcon(packageName)
            val size = 512
            val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            cachedFallbackArt = bmp
            bmp
        } catch (_: Throwable) {
            null
        }
    }

    private fun requestAudioFocus() {
        val am = audioManager ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            val request = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build()
                )
                .setOnAudioFocusChangeListener(focusListener)
                .build()
                .also { focusRequest = it }
            try { am.requestAudioFocus(request) } catch (_: Throwable) { }
        } else {
            @Suppress("DEPRECATION")
            try {
                am.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
            } catch (_: Throwable) { }
        }
    }

    private fun abandonAudioFocus() {
        val am = audioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                focusRequest?.let { am.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(focusListener)
            }
        } catch (_: Throwable) { }
    }

    private fun acquireWakeLock() {
        // Screen-off streaming: keep the CPU awake for Gecko's network/audio
        // threads while playing. Released on pause/stop/destroy.
        try {
            val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as? PowerManager)
                ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Oxide:BackgroundAudio")
                ?.apply { setReferenceCounted(false) }
                .also { wakeLock = it }
            // Bounded: re-acquired by refresh while playing; a missed
            // release can no longer hold the CPU awake forever.
            lock?.acquire(WAKE_LOCK_TIMEOUT_MS) // refresh extends the bound
        } catch (_: Throwable) { }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Throwable) { }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(CHANNEL_ID, "Background audio", NotificationManager.IMPORTANCE_LOW)
        channel.setShowBadge(false)
        channel.lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        nm.createNotificationChannel(channel)
    }

    companion object {
        const val ACTION_TOGGLE = "org.oxide.browser.PLAYBACK_TOGGLE"
        const val ACTION_STOP = "org.oxide.browser.PLAYBACK_STOP"
        const val ACTION_NEXT = "org.oxide.browser.PLAYBACK_NEXT"
        const val ACTION_PREV = "org.oxide.browser.PLAYBACK_PREV"
        const val CHANNEL_ID = "oxide_playback"
        private const val WAKE_LOCK_TIMEOUT_MS = 30L * 60 * 1000
        /** Per-process token only the MediaSession PendingIntent carries;
         *  direct broadcasts from other apps to the exported receiver
         *  do not have it and are ignored. */
        @Volatile var mediaButtonToken: String = ""
            private set
        fun mintMediaButtonToken(): String =
            java.util.UUID.randomUUID().toString().also { mediaButtonToken = it }
        const val NOTIF_ID = 4107
        /** vivo SuperX scene name the island framework matches on. */
        const val ISLAND_SCENE = "TRAIN"

        fun start(ctx: Context) {
            if (!MediaPlayback.canBackgroundPlay()) return
            // Registered before the service exists so a later unexpected
            // destroy can be revived by the next media report. The
            // application context is held, never an Activity.
            val app = ctx.applicationContext
            MediaPlayback.onServiceRestartNeeded = { restart(app) }
            try {
                app.startForegroundService(Intent(app, PlaybackService::class.java))
            } catch (_: Throwable) {
                // Android may refuse a background start. Audio then simply stops, as before.
            }
        }

        /**
         * Revive a wanted session whose service died (e.g. mid-transition).
         * Unlike [start] this must also run while the next track is still
         * loading (not yet playing), so it gates on
         * [MediaPlayback.shouldRestartService] — wanted session, eligible
         * controlled tab, setting on — instead of canBackgroundPlay. A
         * deliberate Stop/foreground return clears the wanted flag first,
         * so this can never resurrect a session the user ended.
         */
        fun restart(ctx: Context) {
            if (!MediaPlayback.shouldRestartService()) return
            try {
                ctx.applicationContext.startForegroundService(
                    Intent(ctx.applicationContext, PlaybackService::class.java)
                )
            } catch (_: Throwable) {
                // Background FGS start refused: the next play/metadata
                // report retries while the session is still wanted.
            }
        }

        fun stop(ctx: Context) {
            // Deliberate end (back in the app / on the tab, setting off):
            // clear the wanted session so trailing media reports cannot
            // restart the service behind the user's back.
            MediaPlayback.endBackgroundSession()
            try {
                ctx.stopService(Intent(ctx, PlaybackService::class.java))
            } catch (_: Throwable) { }
        }
    }
}

/**
 * Manifest media-button receiver (declared exported for
 * ACTION_MEDIA_BUTTON, as Chrome/Media3 do). Headset/Bluetooth buttons
 * and OEM surfaces that route through the manifest receiver land here;
 * the active MediaSession callback handles the same commands when the
 * system routes there instead. Only acts while a standard tab is the
 * controlled background-audio tab — never starts playback from nothing,
 * and private/Tor tabs are never controlled, so they are unreachable.
 */
class MediaButtonReceiver : BroadcastReceiver() {
    companion object { const val EXTRA_TOKEN = "org.oxide.browser.MEDIA_BUTTON_TOKEN" }

    override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action != Intent.ACTION_MEDIA_BUTTON) return
        // Only the system-mediated MediaSession PendingIntent (which
        // carries our per-process token) may control playback. A direct
        // broadcast from another app to this exported receiver cannot.
        val expected = PlaybackService.mediaButtonToken
        if (expected.isEmpty() || intent.getStringExtra(EXTRA_TOKEN) != expected) return
        val event = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT, KeyEvent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT)
        } ?: return
        if (event.action != KeyEvent.ACTION_DOWN) return
        if (MediaPlayback.controlled == null || !OxideNativeFlags.backgroundPlay) return
        when (event.keyCode) {
            KeyEvent.KEYCODE_MEDIA_PLAY -> MediaPlayback.setPlayback(true)
            KeyEvent.KEYCODE_MEDIA_PAUSE -> MediaPlayback.setPlayback(false)
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK ->
                MediaPlayback.setPlayback(!MediaPlayback.playingNow)
            KeyEvent.KEYCODE_MEDIA_NEXT -> MediaPlayback.nextTrack()
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> MediaPlayback.previousTrack()
            KeyEvent.KEYCODE_MEDIA_STOP -> {
                MediaPlayback.stopPlayback()
                context?.let {
                    try {
                        it.stopService(Intent(it, PlaybackService::class.java))
                    } catch (_: Throwable) { }
                }
            }
        }
        // Resuming from a retained pause needs the service/notification
        // back if it died while paused; restart() gates on the wanted
        // session. Never after Stop/Pause: stopPlayback clears the wanted
        // flag asynchronously, so restarting here could revive a session
        // the user just ended.
        if (event.keyCode == KeyEvent.KEYCODE_MEDIA_PLAY ||
            event.keyCode == KeyEvent.KEYCODE_MEDIA_NEXT ||
            event.keyCode == KeyEvent.KEYCODE_MEDIA_PREVIOUS ||
            ((event.keyCode == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE ||
                event.keyCode == KeyEvent.KEYCODE_HEADSETHOOK) &&
                !MediaPlayback.playingNow)
        ) {
            context?.let { PlaybackService.restart(it) }
        }
    }
}
