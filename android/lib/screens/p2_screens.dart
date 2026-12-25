import 'dart:async';

import '../services/app_language.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/download_item.dart';
import '../services/data_store.dart';
import '../services/download_starter.dart';
import '../services/home_widgets.dart';
import '../services/host_classification.dart';
import '../services/p2_features.dart';
import '../services/platform_service.dart';
import '../services/virustotal.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/oxide_progress.dart';
import '../widgets/settings_kit.dart';

class RssScreen extends StatefulWidget {
  final void Function(String url) onOpen;
  const RssScreen({super.key, required this.onOpen});
  @override
  State<RssScreen> createState() => _RssState();
}

class _RssState extends State<RssScreen> {
  List<String> feeds = [];
  List<RssItem> items = [];
  String status = '';
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    feeds = await P2Store.feeds();
    if (mounted) setState(() {});
  }

  /// A feed address Oxide may fetch directly: http(s) to a public
  /// host, no credentials, no onion/local-network targets.
  static bool _feedUrlOk(Uri uri) =>
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !isNonPublicHost(uri.host);

  Future<void> _fetch(String url) async {
    // Feeds fetch directly, outside Tor: refuse while Tor is on.
    var torOn = false;
    try {
      torOn =
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(torProvider).phase !=
          TorPhase.off;
    } catch (_) {}
    if (torOn) {
      setState(
        () => status = 'Tor is on, so feeds are not fetched. Turn Tor off to load this feed.'
            .tr,
      );
      return;
    }
    setState(() => status = 'Loading…');
    final c = HttpClient();
    try {
      var uri = Uri.parse(url);
      if (!_feedUrlOk(uri)) throw const FormatException('bad feed url');
      // Follow redirects by hand so every hop is re-checked: no
      // https-to-http downgrade and no redirect to a local address.
      HttpClientResponse? res;
      for (var hop = 0; hop <= 5; hop++) {
        final req = await c.getUrl(uri).timeout(const Duration(seconds: 15));
        req.followRedirects = false;
        req.headers.set('User-Agent', 'OxideBrowser RSS');
        res = await req.close().timeout(const Duration(seconds: 15));
        if (res.isRedirect) {
          final location = res.headers.value('location');
          await res.drain<void>();
          if (location == null || hop == 5) {
            throw const FormatException('bad redirect');
          }
          final next = uri.resolve(location);
          if (!_feedUrlOk(next) ||
              (uri.scheme == 'https' && next.scheme != 'https')) {
            throw const FormatException('bad redirect');
          }
          uri = next;
          continue;
        }
        break;
      }
      if (res == null || res.statusCode < 200 || res.statusCode >= 300) {
        throw const FormatException('bad status');
      }
      // Bounded body with a total deadline: a hostile feed cannot
      // stream forever or exhaust memory.
      final bytes = <int>[];
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      await for (final chunk in res.timeout(const Duration(seconds: 20))) {
        if (DateTime.now().isAfter(deadline)) {
          throw const FormatException('feed too slow');
        }
        bytes.addAll(chunk);
        if (bytes.length > 2 * 1024 * 1024) {
          throw const FormatException('feed too large');
        }
      }
      items = parseFeed(utf8.decode(bytes, allowMalformed: true));
      status = items.isEmpty
          ? 'No articles in this feed yet. Tap the feed later to check again.'
          : '${items.length} articles';
    } catch (_) {
      status =
          'Could not load this feed. Check the URL and your '
          'connection, then tap the feed to try again.';
    } finally {
      c.close(force: true);
    }
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Add RSS feed'.tr, style: OxideTypography.screenHeader),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          style: TextStyle(
            color: OxideColors.textPrimary,
            fontFamily: OxideTypography.ui,
            fontSize: 14,
          ),
          decoration: dialogDeco('https://example.com/feed.xml'),
        ),
        actions: [
          dialogCancelButton(c),
          dialogActionButton('Add', () => Navigator.pop(c, true)),
        ],
      ),
    );
    final u = ctrl.text.trim();
    final uri = Uri.tryParse(u);
    if (ok == true && uri != null && _feedUrlOk(uri)) {
      await P2Store.addFeed(u);
      await _load();
      _fetch(u);
    } else if (ok == true && mounted) {
      OxideToast.show(context, 'Enter a public http(s) feed address.'.tr);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'RSS Reader',
      subtitle: 'Your feeds, fetched on this phone only.',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title: 'Add RSS feed',
              subtitle: 'Paste a feed URL',
              iconName: 'rss',
              onTap: _add,
            ),
          ],
        ),
        const GroupLabel('Feeds'),
        CardBlock(
          children: [
            if (feeds.isEmpty)
              const OxideEmptyState(
                compact: true,
                icon: 'rss',
                title: 'No feeds yet',
                message:
                    'Tap Add RSS feed and paste a feed URL. Feeds '
                    'are stored and fetched on this phone only.',
              ),
            for (var i = 0; i < feeds.length; i++) ...[
              if (i > 0) const DividerLine(),
              _feedRow(feeds[i]),
            ],
          ],
        ),
        if (status.isNotEmpty || items.isNotEmpty) ...[
          const GroupLabel('Articles'),
          if (status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Text(status, style: OxideTypography.settingSubtitle),
            ),
          if (items.isNotEmpty)
            CardBlock(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const DividerLine(),
                  _articleRow(items[i]),
                ],
              ],
            ),
        ],
      ],
    );
  }

  Widget _feedRow(String feed) {
    return InkWell(
      onTap: () => _fetch(feed),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            OxideIcon('rss', size: 20, color: OxideColors.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                feed,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OxideTypography.settingTitle,
              ),
            ),
            IconButton(
              tooltip: 'Remove feed'.tr,
              icon: OxideIcon(
                'trash',
                size: 20,
                color: OxideColors.textSecondary,
              ),
              onPressed: () async {
                await P2Store.removeFeed(feed);
                _load();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _articleRow(RssItem item) {
    return InkWell(
      onTap: () => widget.onOpen(item.link),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title, style: OxideTypography.settingTitle),
                  const SizedBox(height: 3),
                  Text(
                    item.link,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OxideTypography.settingSubtitle,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OxideIcon('chevron_right', size: 20, color: OxideColors.textMuted),
          ],
        ),
      ),
    );
  }
}

/// Saved media links, with optional offline download through the normal
/// download engine (same save folder, Tor routing and VirusTotal
/// quarantine as any download). A downloaded item stores its saved-file
/// URI and plays/opens from disk; deleting the file keeps the link.
/// Opened from Home's Now Playing queue button it is the Media Queue:
/// the real current media session (standard tabs only, never private or
/// Tor) with its controls on top, then the saved playlist below. The
/// queue button used to open the tab grid, which read as a bug.
class MediaPlaylistScreen extends ConsumerStatefulWidget {
  final void Function(String url) onOpen;

  /// Current Now Playing session when opened as the media queue; null
  /// when opened as the plain playlist from Settings.
  final HomeMediaData? nowPlaying;
  final VoidCallback? onMediaPlayPause;
  final VoidCallback? onMediaNext;
  final VoidCallback? onMediaPrevious;

  /// Now Playing thumbnail tap: select the exact playing tab.
  final ValueChanged<String>? onOpenMediaTab;

  const MediaPlaylistScreen({
    super.key,
    required this.onOpen,
    this.nowPlaying,
    this.onMediaPlayPause,
    this.onMediaNext,
    this.onMediaPrevious,
    this.onOpenMediaTab,
  });
  @override
  ConsumerState<MediaPlaylistScreen> createState() => _MediaState();
}

class _MediaState extends ConsumerState<MediaPlaylistScreen> {
  List<MediaItem> items = [];
  final Map<String, MediaDownloadMatch> _matches = {};
  final Set<String> _busy = {};
  Timer? _poll;
  Timer? _mediaPoll;
  bool _reconciling = false;
  HomeMediaData? _nowPlaying;

  /// Playing-pages history (most recent first), polled with Now
  /// Playing. Native auto-removes entries on Stop/tab close/no-next
  /// track, so stopped pages disappear from here by themselves.
  List<HomeMediaData> _history = const [];

  bool get _isQueue => widget.nowPlaying != null;

  @override
  void initState() {
    super.initState();
    _nowPlaying = widget.nowPlaying;
    _load();
    if (_isQueue) {
      // History only at open: Now Playing keeps the passed session
      // until the first poll tick replaces it with the live one.
      HomeMedia.history().then((h) {
        if (mounted) setState(() => _history = h);
      });
    }
    if (_isQueue) {
      // Keep the queue's Now Playing row live while it is open (title,
      // playing state, position), same 1 s cadence as Home.
      _mediaPoll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _refreshNowPlaying(),
      );
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _mediaPoll?.cancel();
    super.dispose();
  }

  Future<void> _refreshNowPlaying() async {
    final fresh = await HomeMedia.state();
    final history = await HomeMedia.history();
    if (mounted) {
      setState(() {
        _nowPlaying = fresh;
        _history = history;
      });
    }
  }

  void _mediaControl(VoidCallback? action) {
    action?.call();
    // Reflect the new playing state promptly instead of waiting for
    // the next poll tick.
    Future<void>.delayed(const Duration(milliseconds: 350), _refreshNowPlaying);
  }

  void _toast(String message) {
    if (mounted) OxideToast.show(context, message);
  }

  Future<void> _load() async {
    items = await P2Store.media();
    if (mounted) setState(() {});
    await _reconcile();
  }

  void _replace(MediaItem item) {
    final i = items.indexWhere((e) => e.url == item.url);
    if (i >= 0) items[i] = item;
  }

  /// Follows pending offline downloads to completion: a finished job's
  /// saved URI becomes the item's local file (and is recorded in the
  /// download library, so Downloads shows it too); a failed/blocked job
  /// clears the pending state with the reason kept on the item.
  Future<void> _reconcile() async {
    if (_reconciling || !items.any((e) => e.downloadPending)) {
      _ensurePolling();
      return;
    }
    _reconciling = true;
    try {
      final res = await PlatformService.instance.downloadStatus();
      final raw = res['jobs'];
      final jobs = raw is List
          ? raw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .where(DownloadStarter.jobBelongsToActiveProfile)
                .toList()
          : <Map<String, dynamic>>[];
      final library = await DataStore.downloadLibrary();
      for (final item in [...items]) {
        if (!item.downloadPending) continue;
        final match = matchMediaDownload(item, jobs, library);
        _matches[item.url] = match;
        switch (match.state) {
          case MediaDownloadState.done:
            final savedUri = match.savedUri;
            if (savedUri == null || savedUri.isEmpty) break;
            final oldLocal = item.localUri;
            final done = item.copyWith(
              localUri: savedUri,
              localFileName: match.fileName ?? item.pendingFileName,
              localSizeBytes: match.sizeBytes,
              downloadedAtMs: DateTime.now().millisecondsSinceEpoch,
              clearPending: true,
              clearError: true,
            );
            // Record in the download library too (locked, deduped by URI),
            // so the file is visible/manageable in Downloads as well.
            await DataStore.updateDownloadLibrary((entries) {
              if (entries.any((e) => e['savedUri'] == savedUri)) return false;
              entries.insert(
                0,
                DownloadItem(
                  fileName: done.localFileName ?? 'download',
                  savedUri: savedUri,
                  url: match.viaTor ? '' : item.url,
                  viaTor: match.viaTor,
                  sizeBytes: match.sizeBytes ?? -1,
                  completedAtMs: done.downloadedAtMs!,
                ).toJson(),
              );
              return true;
            });
            await P2Store.updateMedia(done);
            _replace(done);
            _matches.remove(item.url);
            // Re-download replaced an older local copy: remove it so it
            // does not linger as an orphan (best effort).
            if (oldLocal != null && oldLocal != savedUri) {
              await PlatformService.instance.downloadDelete(oldLocal);
            }
            _toast('Downloaded for offline: ${done.localFileName}');
          case MediaDownloadState.failed:
            final failed = item.copyWith(
              clearPending: true,
              downloadError: downloadErrorText(match.error),
            );
            await P2Store.updateMedia(failed);
            _replace(failed);
            _matches.remove(item.url);
            if (match.jobId != null) {
              await PlatformService.instance.downloadAck(match.jobId!);
            }
          case MediaDownloadState.active:
          case MediaDownloadState.quarantined:
            if (match.jobId != null && match.jobId != item.pendingJobId) {
              final updated = item.copyWith(pendingJobId: match.jobId);
              await P2Store.updateMedia(updated);
              _replace(updated);
            }
          case MediaDownloadState.none:
            break;
        }
      }
    } finally {
      _reconciling = false;
    }
    if (mounted) setState(() {});
    _ensurePolling();
  }

  void _ensurePolling() {
    final live = _matches.values.any(
      (m) =>
          m.state == MediaDownloadState.active ||
          (m.state == MediaDownloadState.quarantined &&
              vtVerdictFromName(m.vtVerdict) == null),
    );
    if (live && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _reconcile());
    } else if (!live && _poll != null) {
      _poll!.cancel();
      _poll = null;
    }
  }

  Future<void> _add() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Save media link'.tr, style: OxideTypography.screenHeader),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          style: TextStyle(
            color: OxideColors.textPrimary,
            fontFamily: OxideTypography.ui,
            fontSize: 14,
          ),
          decoration: dialogDeco('https://…/video.mp4'),
        ),
        actions: [
          dialogCancelButton(c),
          dialogActionButton('Save', () => Navigator.pop(c, true)),
        ],
      ),
    );
    final u = ctrl.text.trim();
    final uri = Uri.tryParse(u);
    if (ok != true ||
        uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      if (ok == true) _toast('Enter a full http(s) media link.');
      return;
    }
    // Re-adding a link keeps any downloaded file for it.
    final existing = items.where((e) => e.url == u).firstOrNull;
    final name = mediaFileNameFor(MediaItem(u, u));
    await P2Store.addMedia(
      existing ??
          MediaItem(
            mediaExtensions.contains(downloadExtension(name)) ? name : u,
            u,
          ),
    );
    await _load();
  }

  Future<void> _download(MediaItem item) async {
    if (_busy.contains(item.url)) return;
    final match = _matches[item.url];
    if (match != null &&
        (match.state == MediaDownloadState.active ||
            match.state == MediaDownloadState.quarantined)) {
      _toast('This download is already in progress.');
      return;
    }
    // A streaming manifest (.m3u8/.mpd) is not the media itself; saving
    // it will not play offline. Say so instead of pretending otherwise.
    final ext = downloadExtension(mediaFileNameFor(item));
    if ((ext == 'm3u8' || ext == 'mpd') &&
        !await _confirm(
          'Streaming link'.tr,
          ('This is a streaming playlist ({0}), not a media file. '
                  'Downloading it will not play offline. Download anyway?')
              .trf([ext]),
          'Download',
        )) {
      return;
    }
    _busy.add(item.url);
    try {
      // Same Tor rule as every download: while Tor is on, the file comes
      // through Tor or not at all (and VirusTotal is skipped for Tor).
      final torOn = ref.read(torProvider).phase != TorPhase.off;
      final res = await DownloadStarter.start(
        settings: ref.read(settingsProvider),
        url: item.url,
        fileName: mediaFileNameFor(item),
        viaTor: torOn,
      );
      _toast(res.message);
      if (!res.started) return;
      final pending = item.copyWith(
        pendingJobId: res.jobId,
        pendingFileName: res.fileName,
        pendingSinceMs: DateTime.now().millisecondsSinceEpoch,
        clearError: true,
      );
      await P2Store.updateMedia(pending);
      _replace(pending);
      if (mounted) setState(() {});
      await _reconcile();
    } finally {
      _busy.remove(item.url);
    }
  }

  Future<void> _playOffline(MediaItem item) async {
    final uri = item.localUri;
    if (uri == null) return;
    final res = await PlatformService.instance.downloadOpen(
      uri: uri,
      fileName: item.localFileName ?? mediaFileNameFor(item),
    );
    if (!mounted || res['ok'] == true) return;
    if (res['reason'] == 'no_app') {
      _toast('No app on this phone can play this file.');
      return;
    }
    // The file is gone (deleted outside Oxide): forget the local copy so
    // the item offers Download again instead of a dead Play.
    final cleared = item.copyWith(clearLocal: true);
    await P2Store.updateMedia(cleared);
    _replace(cleared);
    if (mounted) setState(() {});
    _toast('The downloaded file is no longer there.');
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(title.tr, style: OxideTypography.screenHeader),
        content: Text(body.tr, style: OxideTypography.settingSubtitle),
        actions: [
          dialogCancelButton(c),
          dialogActionButton(
            action,
            () => Navigator.pop(c, true),
            danger:
                action == 'Delete' || action == 'Remove' || action == 'Forget',
          ),
        ],
      ),
    );
    return go == true;
  }

  /// Deletes the downloaded file only; the saved link stays.
  Future<void> _deleteFile(MediaItem item) async {
    final uri = item.localUri;
    if (uri == null) return;
    if (!await _confirm(
      'Delete downloaded file?'.tr,
      '{0} will be removed from this phone. The saved link stays in '
              'the playlist.'
          .trf([item.localFileName ?? 'This file'.tr]),
      'Delete',
    )) {
      return;
    }
    final res = await PlatformService.instance.downloadDelete(uri);
    if (res['ok'] != true) {
      // Already gone, or not deletable from here: let the user forget the
      // local copy explicitly rather than being stuck with it.
      if (!mounted ||
          !await _confirm(
            'Could not delete the file'.tr,
            ('Oxide could not delete it (it may already be gone). '
                    'Forget the downloaded copy anyway?')
                .tr,
            'Forget',
          )) {
        return;
      }
    }
    final cleared = item.copyWith(clearLocal: true);
    await P2Store.updateMedia(cleared);
    _replace(cleared);
    if (mounted) setState(() {});
  }

  Future<void> _quarantineRelease(MediaItem item) async {
    final id = _matches[item.url]?.jobId ?? item.pendingJobId;
    if (id == null) return;
    final res = await PlatformService.instance.downloadQuarantineRelease(id);
    if (res['ok'] != true) _toast('This held file is no longer available.');
    await _reconcile();
  }

  Future<void> _quarantineDiscard(MediaItem item) async {
    final id = _matches[item.url]?.jobId ?? item.pendingJobId;
    if (id == null) return;
    final res = await PlatformService.instance.downloadQuarantineDiscard(id);
    if (res['ok'] != true) {
      _toast('This held file is no longer available.');
      await _reconcile();
      return;
    }
    await PlatformService.instance.downloadAck(id);
    final cleared = item.copyWith(
      clearPending: true,
      downloadError: 'the held file was deleted instead of being saved',
    );
    await P2Store.updateMedia(cleared);
    _replace(cleared);
    _matches.remove(item.url);
    if (mounted) setState(() {});
    _toast('Held file deleted. Nothing was saved.');
  }

  /// Cancels the offline download only; the saved link stays.
  Future<void> _cancelDownload(MediaItem item) async {
    final match = _matches[item.url];
    final id = match?.jobId ?? item.pendingJobId;
    if (id == null) return;
    await PlatformService.instance.downloadCancel(id);
    await PlatformService.instance.downloadAck(id);
    final cleared = item.copyWith(
      clearPending: true,
      downloadError: 'the download was cancelled',
    );
    await P2Store.updateMedia(cleared);
    _replace(cleared);
    _matches.remove(item.url);
    if (mounted) setState(() {});
    _toast('Download cancelled. The saved link stays.');
  }

  Future<void> _remove(MediaItem item) async {
    final match = _matches[item.url];
    final held = match?.state == MediaDownloadState.quarantined;
    if (!await _confirm(
      'Remove from playlist?'.tr,
      item.hasLocalFile
          ? 'The link and its downloaded file will both be deleted.'.tr
          : held
          ? 'The link will be removed and the held file deleted unsaved.'.tr
          : 'The saved link will be removed.'.tr,
      'Remove',
    )) {
      return;
    }
    if (match?.jobId != null &&
        (match!.state == MediaDownloadState.active || held)) {
      if (held && vtVerdictFromName(match.vtVerdict) != null) {
        await PlatformService.instance.downloadQuarantineDiscard(match.jobId!);
      } else {
        await PlatformService.instance.downloadCancel(match.jobId!);
      }
      await PlatformService.instance.downloadAck(match.jobId!);
    }
    if (item.localUri != null) {
      final res = await PlatformService.instance.downloadDelete(item.localUri!);
      if (res['ok'] != true && mounted) {
        _toast('Could not delete the downloaded file; link kept.');
        return;
      }
    }
    await P2Store.removeMedia(item.url);
    _matches.remove(item.url);
    await _load();
  }

  String _subtitle(MediaItem item) {
    final match = _matches[item.url];
    if (match?.state == MediaDownloadState.quarantined) {
      final verdict = vtVerdictFromName(match!.vtVerdict);
      return verdict == null
          ? 'Checking with VirusTotal… held back, not saved yet'
          : vtHeldText(
              verdict,
              malicious: match.vtMalicious,
              suspicious: match.vtSuspicious,
            );
    }
    if (match?.state == MediaDownloadState.active) {
      final pct = match!.total > 0
          ? ' ${(match.downloaded / match.total * 100).floor()}%'
          : '';
      return 'Downloading…$pct · ${item.pendingFileName ?? ''}';
    }
    if (item.hasLocalFile) {
      final size = item.localSizeBytes != null
          ? ' · ${formatBytes(item.localSizeBytes!)}'
          : '';
      return 'Downloaded$size · tap to play offline';
    }
    if (item.downloadPending) {
      return 'Download interrupted. Download again to retry.';
    }
    if (item.downloadError != null) {
      return 'Download failed: ${item.downloadError}';
    }
    return item.url;
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: _isQueue ? 'Media Queue' : 'Media Playlist',
      subtitle: _isQueue
          ? 'What is playing in your tabs, then your saved media. '
                'Downloaded items play from this phone with no connection.'
          : 'Downloaded items play from this phone with no connection. '
                'Downloads use your download settings (save folder, Tor '
                'routing, VirusTotal checks).',
      children: [
        if (_isQueue) ...[
          const GroupLabel('Now playing'),
          CardBlock(children: [_nowPlayingRow()]),
          const GroupLabel('Playing history'),
          CardBlock(
            children: _history.isEmpty
                ? const [
                    OxideEmptyState(
                      compact: true,
                      icon: 'list_music',
                      title: 'Nothing played yet',
                      message:
                          'Pages you play appear here. Stopping playback '
                          'removes them automatically.',
                    ),
                  ]
                : [
                    for (var i = 0; i < _history.length; i++) ...[
                      if (i > 0) const DividerLine(),
                      _historyRow(_history[i]),
                    ],
                  ],
          ),
        ],
        CardBlock(
          children: [
            ActionRow(
              title: 'Save media link',
              subtitle: 'Video or audio link, stored on this phone only',
              iconName: 'circle_play',
              onTap: _add,
            ),
          ],
        ),
        const GroupLabel('Saved media'),
        CardBlock(
          children: [
            if (items.isEmpty)
              const OxideEmptyState(
                compact: true,
                icon: 'circle_play',
                title: 'No saved media yet',
                message:
                    'Save a video or audio link here to open it, or '
                    'download it for offline playback. Stored on '
                    'this phone only.',
              ),
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const DividerLine(),
              _tile(items[i]),
            ],
          ],
        ),
      ],
    );
  }

  /// The live session at the top of the queue: real artwork/title/host
  /// and controls when media is playing in a standard tab, an honest
  /// empty state when nothing is. Never shows private/Tor media (the
  /// native session only ever reports standard tabs).
  Widget _nowPlayingRow() {
    final m = _nowPlaying ?? HomeMediaData.empty;
    final subtitle = !m.hasMedia
        ? 'Media from your tabs appears here'
        : [
            if (m.artist.isNotEmpty) m.artist,
            if (m.host.isNotEmpty && m.host != m.artist) m.host,
            m.playing ? 'Playing' : 'Paused',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Semantics(
                button: m.hasMedia && m.tabId.isNotEmpty,
                label: 'Open playing tab',
                child: GestureDetector(
                  onTap: m.hasMedia && m.tabId.isNotEmpty
                      ? () {
                          Navigator.of(context).pop();
                          widget.onOpenMediaTab?.call(m.tabId);
                        }
                      : null,
                  behavior: HitTestBehavior.opaque,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 56,
                      height: 56,
                      color: OxideColors.accentPrimary.withValues(
                        alpha: m.hasMedia ? .20 : .10,
                      ),
                      child: m.artwork != null
                          ? Image.memory(
                              m.artwork!,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => Center(
                                child: OxideIcon(
                                  'list_music',
                                  size: 26,
                                  color: OxideColors.accentPrimary,
                                ),
                              ),
                            )
                          : Center(
                              child: OxideIcon(
                                'list_music',
                                size: 26,
                                color: m.hasMedia
                                    ? OxideColors.accentPrimary
                                    : OxideColors.textSecondary,
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.hasMedia && m.title.isNotEmpty
                          ? m.title
                          : 'Nothing playing',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: OxideTypography.settingTitle,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: OxideTypography.settingSubtitle,
                    ),
                    if (m.canSeek) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: m.progress ?? 0,
                          minHeight: 4,
                          backgroundColor: OxideColors.textSecondary.withValues(
                            alpha: .25,
                          ),
                          valueColor: AlwaysStoppedAnimation(
                            OxideColors.accentPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${HomeMediaData.formatTime(m.positionMs)} / '
                        '${HomeMediaData.formatTime(m.durationMs)}',
                        style: OxideTypography.settingSubtitle,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Opacity(
            opacity: m.hasMedia ? 1 : .38,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _queueControl(
                  'skip_back',
                  'Previous track',
                  m.hasMedia
                      ? () => _mediaControl(widget.onMediaPrevious)
                      : null,
                ),
                const SizedBox(width: 18),
                _queueControl(
                  m.playing ? 'pause' : 'play',
                  m.playing ? 'Pause' : 'Play',
                  m.hasMedia
                      ? () => _mediaControl(widget.onMediaPlayPause)
                      : null,
                  primary: true,
                ),
                const SizedBox(width: 18),
                _queueControl(
                  'skip_forward',
                  'Next track',
                  m.hasMedia ? () => _mediaControl(widget.onMediaNext) : null,
                ),
                const SizedBox(width: 18),
                _queueControl(
                  'stop',
                  'Stop',
                  m.hasMedia
                      ? () async {
                          await HomeMedia.control('stop');
                          await _refreshNowPlaying();
                        }
                      : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// One playing-history page: thumbnail (tap opens that exact tab,
  /// no reload), title, artist/host, live progress and state. The row
  /// vanishes on the next poll after playback is stopped.
  Widget _historyRow(HomeMediaData m) {
    final subtitle = [
      if (m.artist.isNotEmpty) m.artist,
      if (m.host.isNotEmpty && m.host != m.artist) m.host,
      m.playing ? 'Playing' : 'Paused',
      if (m.canSeek)
        '${HomeMediaData.formatTime(m.positionMs)} / '
            '${HomeMediaData.formatTime(m.durationMs)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Semantics(
            button: m.tabId.isNotEmpty,
            label: 'Open playing tab',
            child: GestureDetector(
              onTap: m.tabId.isNotEmpty
                  ? () {
                      Navigator.of(context).pop();
                      widget.onOpenMediaTab?.call(m.tabId);
                    }
                  : null,
              behavior: HitTestBehavior.opaque,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 52,
                  height: 52,
                  color: OxideColors.accentPrimary.withValues(alpha: .16),
                  child: m.artwork != null
                      ? Image.memory(
                          m.artwork!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => Center(
                            child: OxideIcon(
                              'list_music',
                              size: 24,
                              color: OxideColors.accentPrimary,
                            ),
                          ),
                        )
                      : Center(
                          child: OxideIcon(
                            'list_music',
                            size: 24,
                            color: OxideColors.accentPrimary,
                          ),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.title.isNotEmpty ? m.title : m.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OxideTypography.settingTitle,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OxideTypography.settingSubtitle,
                ),
                if (m.canSeek) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: m.progress ?? 0,
                      minHeight: 4,
                      backgroundColor: OxideColors.textSecondary.withValues(
                        alpha: .25,
                      ),
                      valueColor: AlwaysStoppedAnimation(
                        OxideColors.accentPrimary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _queueControl(
    String icon,
    String label,
    VoidCallback? onTap, {
    bool primary = false,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: primary ? 48 : 40,
          height: primary ? 48 : 40,
          decoration: primary
              ? const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [Color(0xFFFF7A33), Color(0xFFF2541B)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                )
              : null,
          child: Center(
            child: OxideIcon(
              icon,
              size: primary ? 21 : 22,
              color: primary ? Colors.white : OxideColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(MediaItem i) {
    final match = _matches[i.url];
    final held =
        match?.state == MediaDownloadState.quarantined &&
        vtVerdictFromName(match!.vtVerdict) != null;
    final active =
        match?.state == MediaDownloadState.active ||
        match?.state == MediaDownloadState.quarantined;
    final subtitleColor = held || i.downloadError != null
        ? OxideColors.statusBurn
        : OxideColors.textSecondary;
    return InkWell(
      onTap: () {
        if (i.hasLocalFile) {
          _playOffline(i);
        } else if (active) {
          _toast(_subtitle(i));
        } else {
          widget.onOpen(i.url);
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                OxideIcon(
                  i.hasLocalFile
                      ? 'circle_play'
                      : active
                      ? 'download'
                      : 'circle_play',
                  size: 22,
                  color: i.hasLocalFile || active
                      ? OxideColors.accentPrimary
                      : OxideColors.textSecondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: OxideTypography.settingTitle,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _subtitle(i),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: OxideTypography.settingSubtitle.copyWith(
                          color: subtitleColor,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'More'.tr,
                  icon: OxideIcon(
                    'more_vert',
                    size: 20,
                    color: OxideColors.textSecondary,
                  ),
                  color: OxideColors.surfaceElevated,
                  shape: oxideDialogShape,
                  onSelected: (v) {
                    switch (v) {
                      case 'play_offline':
                        _playOffline(i);
                      case 'open_online':
                        widget.onOpen(i.url);
                      case 'download':
                        _download(i);
                      case 'save_anyway':
                        _quarantineRelease(i);
                      case 'delete_held':
                        _quarantineDiscard(i);
                      case 'delete_file':
                        _deleteFile(i);
                      case 'cancel_download':
                        _cancelDownload(i);
                      case 'remove':
                        _remove(i);
                    }
                  },
                  itemBuilder: (_) => [
                    if (i.hasLocalFile)
                      PopupMenuItem(
                        value: 'play_offline',
                        child: Text('Play offline'.tr),
                      ),
                    PopupMenuItem(
                      value: 'open_online',
                      child: Text('Open online'.tr),
                    ),
                    if (match?.state == MediaDownloadState.active)
                      PopupMenuItem(
                        value: 'cancel_download',
                        child: Text('Cancel download'.tr),
                      ),
                    if (!active)
                      PopupMenuItem(
                        value: 'download',
                        child: Text(
                          i.hasLocalFile
                              ? 'Download again'
                              : 'Download for offline',
                        ),
                      ),
                    if (held) ...[
                      PopupMenuItem(
                        value: 'save_anyway',
                        child: Text('Save anyway'.tr),
                      ),
                      PopupMenuItem(
                        value: 'delete_held',
                        child: Text('Delete held file'.tr),
                      ),
                    ],
                    if (i.hasLocalFile)
                      PopupMenuItem(
                        value: 'delete_file',
                        child: Text('Delete downloaded file'.tr),
                      ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text('Remove from playlist'.tr),
                    ),
                  ],
                ),
              ],
            ),
            if (match?.state == MediaDownloadState.active) ...[
              const SizedBox(height: 10),
              OxideProgress(
                label: 'Downloading for offline…',
                fraction: match!.total > 0
                    ? (match.downloaded / match.total).clamp(0.0, 1.0)
                    : null,
                detail: match.total > 0
                    ? '${formatBytes(match.downloaded)} of '
                          '${formatBytes(match.total)}'
                    : '${formatBytes(match.downloaded)} so far',
                onCancel: () => _cancelDownload(i),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
