// Downloads manager. This is the main Downloads screen: storage header, filter chips,
// active transfers with speed and ETA, completed files with a ⋮ menu, and a Paste Link to Download empty state.
// Settings are behind the ⚙️ button (download_settings_screen.dart).
import 'dart:async';

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/download_item.dart';
import '../services/checksum.dart';
import '../services/data_store.dart';
import '../services/download_starter.dart';
import '../services/platform_service.dart';
import '../services/virustotal.dart';
import '../models/tab_model.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/coach_marks.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_layout.dart';
import '../widgets/oxide_toast.dart';
import 'download_settings_screen.dart';
import 'pdf_viewer_screen.dart';
import '../theme/oxide_route.dart';

enum _Filter { all, active, images, videos, audio, documents, apks }

const _filterLabels = {
  _Filter.all: 'All',
  _Filter.active: 'Active',
  _Filter.images: 'Images',
  _Filter.videos: 'Videos',
  _Filter.audio: 'Audio',
  _Filter.documents: 'Documents',
  _Filter.apks: 'APKs',
};

/// Statuses that still need the user: transfers, pauses, and failures.
const _activeStatuses = {
  'pending',
  'waiting_wifi',
  'waiting_connection',
  'running',
  'paused',
  'failed',
  // Finished but held in VirusTotal quarantine (checking, or awaiting
  // the user's consent to save an unknown/suspicious/unverified file).
  'quarantined',
};

bool _isOnionSource(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  return host == 'onion' || host.endsWith('.onion');
}

DownloadKind? _kindOfFilter(_Filter f) => switch (f) {
  _Filter.images => DownloadKind.image,
  _Filter.videos => DownloadKind.video,
  _Filter.audio => DownloadKind.audio,
  _Filter.documents => DownloadKind.document,
  _Filter.apks => DownloadKind.apk,
  _ => null,
};

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  List<Map<String, dynamic>> _jobs = const [];
  List<DownloadItem> _library = const [];
  bool _libraryLoaded = false;
  // Saved live downloads (the store is the source of truth; this is the last read).
  List<LiveEntry> _live = const [];
  List<LiveEntry> _interrupted = const [];
  _Filter _filter = _Filter.all;
  ({int free, int total})? _storage;
  final TransferMeter _meter = TransferMeter();
  final Map<String, Future<Uint8List?>> _thumbs = {};
  Timer? _poll;
  // Refresh, library load, and delete are serialised on one queue so a refresh whose
  // snapshot predates a delete can never re-add (and persist) the deleted file afterwards.
  Future<void> _queue = Future<void>.value();
  bool _refreshActive = false;
  bool _refreshAgain = false;
  final List<Completer<void>> _refreshWaiters = [];
  // Saved URIs deleted on this screen (with when); a stale 'done' job for one is never
  // copied back. Entries expire so re-downloading the same file later in this session,
  // which may reuse the URI, is not blocked forever.
  final Map<String, DateTime> _deletedUris = {};

  bool _isDeleted(String? uri) {
    final at = uri == null ? null : _deletedUris[uri];
    if (at == null) return false;
    if (DateTime.now().difference(at) > const Duration(minutes: 2)) {
      _deletedUris.remove(uri);
      return false;
    }
    return true;
  }

  bool _pasteOpen = false;

  Future<void> _serialized(Future<void> Function() op) {
    final run = _queue.then((_) => op());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  @override
  void initState() {
    super.initState();
    _loadLibrary();
    _refreshStorage();
    _refresh();
  }

  /// Every live-list change runs inside DataStore's lock against the
  /// freshest stored list. Saving this screen's snapshot could resurrect an
  /// entry another path (DownloadStarter, a second screen) had just removed,
  /// or drop one it had just added. [change] mutates the decoded entries and
  /// returns whether to persist.
  Future<bool> _updateLive(
    bool Function(List<LiveEntry> entries) change,
  ) async {
    var current = _live;
    final ok = await DataStore.updateDownloadLive((items) {
      final entries = items
          .map(LiveEntry.fromJson)
          .whereType<LiveEntry>()
          .toList();
      current = entries;
      if (!change(entries)) return false;
      items
        ..clear()
        ..addAll(entries.map((e) => e.toJson()));
      return true;
    });
    _live = current;
    return ok;
  }

  Future<bool> _forgetLive(LiveEntry entry) => _updateLive((entries) {
    final before = entries.length;
    entries.removeWhere((e) => e.same(entry));
    return entries.length != before;
  });

  /// Tell native this terminal job has been handled (copied into the
  /// library, dismissed, retried or deleted) so it can evict the job and its
  /// URL now instead of retaining them on a timer. Best effort: the native
  /// retention bounds still apply if the ack is lost.
  Future<void> _ackJob(int id) async {
    if (id < 0) return;
    try {
      await PlatformService.instance.downloadAck(id);
    } catch (_) {
      // Older native side without the ack: retention heuristics cover it.
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadLibrary() => _serialized(() async {
    final raw = await DataStore.downloadLibrary();
    // Never merge back a file deleted while this read was in flight.
    final items = raw
        .map(DownloadItem.fromJson)
        .whereType<DownloadItem>()
        .where((e) => !_isDeleted(e.savedUri))
        .toList();
    // Entries stored before the Tor-source rule still carry the
    // address on disk; fromJson scrubbed them in memory, so write
    // the scrubbed library back once instead of leaving it stored.
    final needsScrub = raw.any(
      (e) =>
          (e['viaTor'] == true || _isOnionSource('${e['url'] ?? ''}')) &&
          '${e['url'] ?? ''}'.isNotEmpty,
    );
    if (!mounted) return;
    setState(() {
      // A finished job may have been copied in while the library was loading. Keep one entry per saved URI.
      final seen = _library.map((e) => e.savedUri).toSet();
      final merged = [..._library, ...items.where((e) => seen.add(e.savedUri))];
      _library = merged
        ..sort((a, b) => b.completedAtMs.compareTo(a.completedAtMs));
      _libraryLoaded = true;
    });
    if (needsScrub) await _saveLibrary();
  });

  Future<bool> _saveLibrary() =>
      DataStore.saveDownloadLibrary(_library.map((e) => e.toJson()).toList());

  Future<void> _refreshStorage() async {
    final res = await PlatformService.instance.downloadStorage();
    if (!mounted) return;
    final free = res['free'];
    final total = res['total'];
    setState(() {
      _storage = (res['ok'] == true && free is num && total is num && total > 0)
          ? (free: free.toInt(), total: total.toInt())
          : null;
    });
  }

  /// Coalesces concurrent refreshes (poll timer, controls, paste, retry) onto the
  /// serial queue; callers that arrive mid-refresh wait for one follow-up pass with a fresh
  /// snapshot instead of racing the in-flight one.
  Future<void> _refresh() {
    if (_refreshActive) {
      _refreshAgain = true;
      final waiter = Completer<void>();
      _refreshWaiters.add(waiter);
      return waiter.future;
    }
    _refreshActive = true;
    return _serialized(() async {
      try {
        do {
          _refreshAgain = false;
          await _refreshOnce();
        } while (_refreshAgain && mounted);
      } finally {
        _refreshActive = false;
        final waiters = [..._refreshWaiters];
        _refreshWaiters.clear();
        for (final w in waiters) {
          if (!w.isCompleted) w.complete();
        }
      }
    });
  }

  /// Reads the native job list. Finished jobs are copied into the library (once, keyed by saved URI).
  Future<void> _refreshOnce() async {
    final res = await PlatformService.instance.downloadStatus();
    if (!mounted) return;
    final raw = res['jobs'];
    final jobs = raw is List
        ? raw
              .whereType<Map>()
              .map((m) => m.cast<String, dynamic>())
              // Only this profile's jobs: another profile's finished
              // download must not land in this profile's library.
              .where(DownloadStarter.jobBelongsToActiveProfile)
              .toList()
        : <Map<String, dynamic>>[];
    final now = DateTime.now();
    var added = false;
    final known = _library.map((e) => e.savedUri).toSet();
    // Done jobs whose file is in the library once this refresh ends.
    final ackKnown = <int>[];
    final ackAdded = <int>[];
    for (final j in jobs) {
      final id = (j['id'] as num?)?.toInt() ?? -1;
      final status = j['status'];
      if (status == 'running') {
        _meter.update(id, (j['downloaded'] as num?)?.toInt() ?? 0, now);
      }
      final uri = j['savedUri'];
      if (status == 'done' && uri is String && known.contains(uri)) {
        ackKnown.add(id);
      }
      if (status == 'done' &&
          uri is String &&
          !known.contains(uri) &&
          !_isDeleted(uri)) {
        ackAdded.add(id);
        known.add(uri);
        final total = (j['total'] as num?)?.toInt() ?? -1;
        final downloaded = (j['downloaded'] as num?)?.toInt() ?? 0;
        _library = [
          DownloadItem(
            fileName: j['fileName'] as String? ?? 'download',
            savedUri: uri,
            // Never copy a Tor job's source address into the
            // persisted library (see DownloadItem.toJson).
            url: j['viaTor'] == true ? '' : (j['url'] as String? ?? ''),
            viaTor: j['viaTor'] == true,
            sizeBytes: total > 0 ? total : downloaded,
            completedAtMs: now.millisecondsSinceEpoch,
          ),
          ..._library,
        ];
        added = true;
        // No post-save VirusTotal dialog: with the check on, the file was
        // held in native quarantine and only exported after a clean
        // verdict or explicit consent. A manual re-check stays in the
        // completed card's menu.
      }
    }
    var librarySaved = true;
    if (added) {
      librarySaved = await _saveLibrary();
      _refreshStorage();
    }
    // Ack only what is durably handled. A failed library save keeps
    // the newly finished jobs native-side so a later refresh can copy them.
    for (final id in ackKnown) {
      await _ackJob(id);
    }
    if (librarySaved) {
      for (final id in ackAdded) {
        await _ackJob(id);
      }
    }
    // Reconcile inside the store lock against the freshest saved
    // list (DownloadStarter writes there directly), never a stale snapshot.
    // Fallback if the stored list cannot be read (change never runs then):
    // reconcile the last known entries rather than crashing on a late final.
    var r = reconcileLive(_live, jobs);
    await DataStore.updateDownloadLive((items) {
      final saved = items
          .map(LiveEntry.fromJson)
          .whereType<LiveEntry>()
          .toList();
      r = reconcileLive(saved, jobs);
      if (r.stored.length == saved.length) return false;
      items
        ..clear()
        ..addAll(r.stored.map((e) => e.toJson()));
      return true;
    });
    if (!mounted) return;
    if (!mounted) return;
    setState(() {
      _live = r.stored;
      _interrupted = r.interrupted;
      _jobs = jobs.where((j) => !_isDeleted(j['savedUri'] as String?)).toList();
    });
    _ensurePolling();
  }

  /// Polls once a second only while a transfer is live. An idle screen makes no calls.
  /// waiting_wifi counts as live — native keeps waiting internally and later flips
  /// to running/done on its own, so stopping the poll froze the card on "Waiting for Wi-Fi".
  void _ensurePolling() {
    final live = _jobs.any(
      (j) =>
          j['status'] == 'running' ||
          j['status'] == 'pending' ||
          j['status'] == 'waiting_wifi' ||
          j['status'] == 'waiting_connection' ||
          // Quarantine still checking (or clean and exporting): keep
          // polling. Held-for-consent needs no poll; the card's own
          // Save/Delete actions refresh.
          (j['status'] == 'quarantined' &&
              vtVerdictFromName(j['vtVerdict']) == null),
    );
    if (live && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
    } else if (!live && _poll != null) {
      _poll!.cancel();
      _poll = null;
    }
  }

  Future<void> _pasteUrl() async {
    if (_pasteOpen) return;
    _pasteOpen = true;
    try {
      final url = await showDialog<String>(
        context: context,
        builder: (_) => const _PasteDialog(),
      );
      if (url == null || url.isEmpty || !mounted) return;
      // While Tor is on (starting, connected, or errored — anything but off) this
      // download must go through the Tor SOCKS proxy or not at all. DownloadStarter refuses
      // a viaTor start when the Tor-download setting is off, and native refuses when Tor is
      // not connected; it never falls back to a direct connection revealing the real IP.
      final torOn = ref.read(torProvider).phase != TorPhase.off;
      final res = await DownloadStarter.start(
        settings: ref.read(settingsProvider),
        url: url,
        viaTor: torOn,
      );
      if (!mounted) return;
      OxideToast.show(context, res.message);
      await _refresh();
    } finally {
      _pasteOpen = false;
    }
  }

  void _openSettings() {
    Navigator.of(context)
        .push(OxidePageRoute(builder: (_) => const DownloadSettingsScreen()));
  }

  // ---- Active transfers ----

  Future<void> _control(Future<Map<String, dynamic>> Function() action) async {
    await action();
    await _refresh();
  }

  Future<void> _remove(int id) async {
    _meter.forget(id);
    // Forget the saved entry first. Otherwise the cancelled job would show as Interrupted.
    final job = _jobs.where((j) => j['id'] == id).toList();
    if (job.isNotEmpty) {
      final entry = LiveEntry(
        url: job.first['url'] as String? ?? '',
        fileName: job.first['fileName'] as String? ?? '',
        viaTor: job.first['viaTor'] == true,
      );
      await _forgetLive(entry);
    }
    await PlatformService.instance.downloadCancel(id);
    // Dismissed (failed) or cancelled — native may evict it now.
    await _ackJob(id);
    await _refresh();
  }

  /// Starts the same download again. A failed or interrupted job is replaced.
  Future<void> _retry({
    required String url,
    required String fileName,
    required bool viaTor,
    int? jobId,
  }) async {
    if (jobId != null) {
      _meter.forget(jobId);
      await PlatformService.instance.downloadCancel(jobId);
      // The failed job is replaced; native may evict it now.
      await _ackJob(jobId);
    }
    // Drop the saved entry first. DownloadStarter saves the new one, and an identical entry would block it.
    final entry = LiveEntry(url: url, fileName: fileName, viaTor: viaTor);
    final wasSaved = _live.any(entry.same);
    await _forgetLive(entry);
    final res = await DownloadStarter.start(
      settings: ref.read(settingsProvider),
      url: url,
      fileName: fileName,
      viaTor: viaTor,
    );
    if (!res.started && wasSaved) {
      // Put the entry back inside the lock, unless another path
      // already re-added it — never by restoring a stale snapshot.
      await _updateLive((entries) {
        if (entries.any(entry.same)) return false;
        entries.add(entry);
        return true;
      });
    }
    if (!mounted) return;
    OxideToast.show(context, res.message);
    await _refresh();
  }

  Future<void> _forgetInterrupted(LiveEntry entry) async {
    await _forgetLive(entry);
    if (!mounted) return;
    setState(
      () => _interrupted = _interrupted.where((e) => !e.same(entry)).toList(),
    );
  }

  /// Consent to save a quarantined file (unknown/suspicious/unverified).
  Future<void> _quarantineRelease(int id) async {
    final res = await PlatformService.instance.downloadQuarantineRelease(id);
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, 'This held file is no longer available.');
    }
    await _refresh();
  }

  /// Refuse a quarantined file: native deletes it unsaved, then the job
  /// and its live entry are dropped so no failed/interrupted card remains.
  Future<void> _quarantineDiscard(Map<String, dynamic> j) async {
    final id = (j['id'] as num?)?.toInt() ?? -1;
    final res = await PlatformService.instance.downloadQuarantineDiscard(id);
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, 'This held file is no longer available.');
      await _refresh();
      return;
    }
    await _forgetLive(
      LiveEntry(
        url: j['url'] as String? ?? '',
        fileName: j['fileName'] as String? ?? '',
        viaTor: j['viaTor'] == true,
      ),
    );
    await _ackJob(id);
    if (mounted) {
      OxideToast.show(context, 'Held file deleted. Nothing was saved.');
    }
    await _refresh();
  }

  // ---- Completed files ----

  Future<void> _open(
    DownloadItem item, {
    required bool share,
    bool forceExternal = false,
    bool play = false,
  }) async {
    // PDFs open in Oxide's inline viewer; Share and the menu's
    // "Open in Another App" still hand the file to another app.
    if (!share && !forceExternal && isPdfFileName(item.fileName)) {
      await Navigator.of(context).push(
        OxidePageRoute(
          builder: (_) => PdfViewerScreen(
            uri: item.savedUri,
            fileName: item.fileName,
            // A tapped PDF link opens in a new tab — Tor for onion
            // links, standard otherwise; mailto has no tab to open in
            // and is copy-only in the viewer dialog.
            onOpenLink: (url) {
              if (url.toLowerCase().startsWith('mailto:')) return;
              ref
                  .read(browserProvider.notifier)
                  .createTab(
                    kind: _isOnionSource(url)
                        ? TabKind.onion
                        : TabKind.standard,
                    url: url,
                  );
              Navigator.of(context).popUntil((route) => route.isFirst);
            },
          ),
        ),
      );
      return;
    }
    final res = await PlatformService.instance.downloadOpen(
      uri: item.savedUri,
      fileName: item.fileName,
      share: share,
      play: play,
    );
    if (!mounted || res['ok'] == true) return;
    OxideToast.show(context, switch (res['reason']) {
      'no_app' =>
        play
            ? 'No media player on this phone can play this file.'
            : 'No app on this phone can open this file.',
      'not_found' => 'This file is no longer there.',
      _ => play ? 'Could not play this file.' : 'Could not open this file.',
    });
  }

  Future<void> _rename(DownloadItem item) async {
    final ext = downloadExtension(item.fileName);
    final typed = await showDialog<String>(
      context: context,
      builder: (ctx) => _RenameDialog(
        baseName: downloadBaseName(item.fileName),
        extension: ext,
      ),
    );
    if (typed == null || !mounted) return;
    final newName = renamedDownloadName(item.fileName, typed);
    if (newName == null) {
      OxideToast.show(context, 'Give the file a name first.');
      return;
    }
    if (newName == item.fileName) return;
    final res = await PlatformService.instance.downloadRename(
      uri: item.savedUri,
      newName: newName,
    );
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, switch (res['reason']) {
        'exists' => 'A file with that name is already there.',
        'not_found' => 'This file is no longer there.',
        _ => 'Could not rename this file.',
      });
      return;
    }
    final savedName = res['fileName'] as String? ?? newName;
    final savedUri = res['uri'] as String? ?? item.savedUri;
    await _serialized(() async {
      _library = [
        for (final e in _library)
          if (e.savedUri == item.savedUri)
            e.copyWith(fileName: savedName, savedUri: savedUri)
          else
            e,
      ];
      await _saveLibrary();
    });
    _thumbs.remove(item.savedUri);
    if (!mounted) return;
    setState(() {});
    OxideToast.show(context, 'Renamed to $savedName');
  }

  Future<void> _copySource(DownloadItem item) async {
    if (item.url.isEmpty) {
      OxideToast.show(context, 'No source link was saved for this file.');
      return;
    }
    await Clipboard.setData(ClipboardData(text: item.url));
    if (mounted) OxideToast.show(context, 'Source link copied.');
  }

  Future<void> _vtCheck(DownloadItem item) async {
    // The lookup connects directly: never while Tor is active, even
    // for a file that was not itself downloaded through Tor.
    if (ref.read(torProvider).phase != TorPhase.off) {
      OxideToast.show(
        context,
        'Tor is on, so the VirusTotal check was not run. It would reveal your real IP.'
            .tr,
      );
      return;
    }
    final s = ref.read(settingsProvider);
    if (!vtShouldCheck(
      enabled: s.virusTotalEnabled,
      apiKey: s.virusTotalApiKey,
      viaTor: item.viaTor,
    )) {
      return;
    }
    final res = await PlatformService.instance.downloadSha256Uri(item.savedUri);
    if (!mounted || res['sha256'] is! String) return;
    final result = await vtLookupHash(
      res['sha256'] as String,
      s.virusTotalApiKey,
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text(
          'VirusTotal check: {0}'.trf([item.fileName]),
          style: OxideTypography.screenHeader,
        ),
        content: Text(switch (result.verdict) {
          VtVerdict.malicious =>
            'VirusTotal: {0} engines flag this file as malicious. '
                    'Do not open it.'
                .trf([result.malicious]),
          VtVerdict.suspicious =>
            'VirusTotal: {0} engine(s) find this file suspicious. '
                    'Be careful.'
                .trf([result.suspicious]),
          VtVerdict.clean =>
            ('VirusTotal: no engine flags this file. That is not a '
                    'guarantee it is safe.')
                .tr,
          VtVerdict.unknown =>
            ('VirusTotal does not know this file yet. It has not been '
                    'checked by anyone — be careful.')
                .tr,
          VtVerdict.error =>
            'VirusTotal check failed. The file was not verified.'.tr,
        }, style: OxideTypography.settingSubtitle),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'OK'.tr,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _checksum(DownloadItem item) async {
    final res = await PlatformService.instance.downloadSha256Uri(item.savedUri);
    if (!mounted) return;
    if (res['ok'] != true || res['sha256'] is! String) {
      OxideToast.show(context, 'Could not read this file.');
      return;
    }
    final hash = res['sha256'] as String;
    await showDialog<void>(
      context: context,
      builder: (ctx) => _ChecksumDialog(fileName: item.fileName, hash: hash),
    );
  }

  Future<void> _delete(DownloadItem item) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Delete this file?'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          '{0} will be removed from this phone.'.trf([item.fileName]),
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Delete'.tr,
              style: TextStyle(color: OxideColors.statusBurn),
            ),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    // Tombstone first, then delete on the serial queue, so no refresh or library
    // load that started earlier can copy this file back in (and persist the resurrection).
    _deletedUris[item.savedUri] = DateTime.now();
    await _serialized(() async {
      final res = await PlatformService.instance.downloadDelete(item.savedUri);
      if (res['ok'] != true) {
        _deletedUris.remove(item.savedUri);
        if (mounted) OxideToast.show(context, 'Could not delete this file.');
        return;
      }
      // Ack the finished job so native evicts it (and its URL) now;
      // cancelling a done job did not drop it, so a refresh could copy it back.
      for (final j in _jobs) {
        if (j['savedUri'] == item.savedUri && j['id'] is num) {
          await _ackJob((j['id'] as num).toInt());
        }
      }
      // Persist the removal even if the screen closed mid-delete; only the UI update is
      // skipped when unmounted, otherwise the stored library resurrects the deleted file.
      _library = _library.where((e) => e.savedUri != item.savedUri).toList();
      await _saveLibrary();
      if (!mounted) return;
      setState(() {});
      _refreshStorage();
    });
  }

  Future<Uint8List?> _thumbFor(String uri) {
    return _thumbs.putIfAbsent(uri, () async {
      final res = await PlatformService.instance.downloadThumb(uri);
      final bytes = res['bytes'];
      return res['ok'] == true && bytes is Uint8List ? bytes : null;
    });
  }

  // ---- Build ----

  bool _matchesFilter(DownloadKind kind, bool active) {
    if (_filter == _Filter.all) return true;
    if (_filter == _Filter.active) return active;
    return _kindOfFilter(_filter) == kind;
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final custom = settings.downloadLocation.startsWith('content://');

    final activeJobs = _jobs
        .where((j) => _activeStatuses.contains(j['status']))
        .toList();
    final activeVisible = sortDownloadQueue(
      activeJobs
          .where(
            (j) => _matchesFilter(
              downloadKindFor(j['fileName'] as String? ?? ''),
              true,
            ),
          )
          .toList(),
    );
    final queue = downloadQueueSummary(activeJobs);
    final doneVisible = _library
        .where((e) => _matchesFilter(e.kind, false))
        .toList();
    final interruptedVisible = _interrupted
        .where((e) => _matchesFilter(downloadKindFor(e.fileName), true))
        .toList();
    final empty =
        activeVisible.isEmpty &&
        interruptedVisible.isEmpty &&
        doneVisible.isEmpty;

    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      body: Stack(
        children: [
          SafeArea(
            bottom: false,
            child: OxideContentWidth(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                    child: Row(
                      children: [
                        // Same back affordance as every sibling pushed screen.
                        IconButton(
                          tooltip: 'Back'.tr,
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: OxideIcon(
                            'back',
                            size: 22,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'Downloads'.tr,
                            style: OxideTypography.screenHeader,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _pasteUrl,
                          icon: OxideIcon(
                            'plus',
                            size: 18,
                            color: OxideColors.accentPrimary,
                          ),
                          label: Text(
                            'Paste URL'.tr,
                            style: TextStyle(
                              color: OxideColors.accentPrimary,
                              fontFamily: OxideTypography.ui,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Download settings'.tr,
                          onPressed: _openSettings,
                          icon: OxideIcon(
                            'settings',
                            size: 22,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      kOxidePageGutter,
                      kOxideRowGap,
                      kOxidePageGutter,
                      4,
                    ),
                    child: _StorageHeader(
                      storage: _storage,
                      location: custom ? 'Custom folder' : 'Downloads/Oxide',
                    ),
                  ),
                  SizedBox(
                    height: 52,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          for (final f in _Filter.values)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(_filterLabels[f]!),
                                selected: _filter == f,
                                onSelected: (_) => setState(() => _filter = f),
                                showCheckmark: false,
                                selectedColor: OxideColors.accentTint,
                                backgroundColor: OxideColors.surfaceCard,
                                side: BorderSide(
                                  color: _filter == f
                                      ? OxideColors.accentPrimary
                                      : OxideColors.borderSubtle,
                                ),
                                labelStyle: TextStyle(
                                  fontFamily: OxideTypography.ui,
                                  fontWeight: FontWeight.w600,
                                  color: _filter == f
                                      ? OxideColors.accentPrimary
                                      : OxideColors.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: !_libraryLoaded && _jobs.isEmpty
                        ? const Center(
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : empty
                        ? _EmptyState(
                            filterLabel: _filter == _Filter.all
                                ? null
                                : _filterLabels[_filter],
                            onPaste: _pasteUrl,
                          )
                        : ListView(
                            padding: const EdgeInsets.fromLTRB(
                              kOxidePageGutter,
                              4,
                              kOxidePageGutter,
                              32,
                            ),
                            children: [
                              if (queue.total > 1 &&
                                  (_filter == _Filter.all ||
                                      _filter == _Filter.active))
                                _queueCard(queue, activeJobs),
                              for (final e in interruptedVisible)
                                _interruptedCard(e),
                              for (final j in activeVisible) _activeCard(j),
                              for (final item in doneVisible)
                                _completedCard(item),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
          const CoachMarkOverlay(
            surface: 'downloads',
            steps: kDownloadsCoachSteps,
            bottomInset: 24,
          ),
        ],
      ),
    );
  }

  /// Queue header: bucket counts, aggregate progress and bulk
  /// Pause all / Resume all over the existing per-job controls.
  Widget _queueCard(
    DownloadQueueSummary queue,
    List<Map<String, dynamic>> jobs,
  ) {
    List<int> idsWhere(Set<String> statuses) => [
      for (final j in jobs)
        if (statuses.contains(j['status']) && j['id'] is num)
          (j['id'] as num).toInt(),
    ];
    final runningIds = idsWhere({'running'});
    final pausedIds = idsWhere({'paused'});
    return Container(
      key: const ValueKey('download-queue-card'),
      margin: const EdgeInsets.only(bottom: kOxideCardGap),
      padding: const EdgeInsets.all(kOxideCardPadding),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OxideIcon('list', size: 18, color: OxideColors.accentPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Queue · ${queue.label}',
                  style: TextStyle(
                    color: OxideColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    fontFamily: OxideTypography.ui,
                  ),
                ),
              ),
            ],
          ),
          if (queue.progress != null) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: queue.progress,
                minHeight: 4,
                color: OxideColors.accentPrimary,
                backgroundColor: OxideColors.surfaceElevated,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${formatBytes(queue.downloadedBytes)} of '
              '${formatBytes(queue.totalBytes)}',
              style: TextStyle(
                color: OxideColors.textSecondary,
                fontSize: 12,
                fontFamily: OxideTypography.ui,
              ),
            ),
          ],
          if (runningIds.isNotEmpty || pausedIds.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                if (runningIds.isNotEmpty)
                  _pill('Pause all'.tr, () async {
                    for (final id in runningIds) {
                      await PlatformService.instance.downloadPause(id);
                    }
                    await _refresh();
                  }),
                if (pausedIds.isNotEmpty)
                  _pill('Resume all'.tr, () async {
                    for (final id in pausedIds) {
                      await PlatformService.instance.downloadResume(id);
                    }
                    await _refresh();
                  }),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _activeCard(Map<String, dynamic> j) {
    final id = (j['id'] as num?)?.toInt() ?? -1;
    final status = j['status'] as String? ?? '';
    final name = j['fileName'] as String? ?? 'download';
    final downloaded = (j['downloaded'] as num?)?.toInt() ?? 0;
    final total = (j['total'] as num?)?.toInt() ?? -1;
    final viaTor = j['viaTor'] == true;
    final failed = status == 'failed';
    final quarantined = status == 'quarantined';
    final vtVerdict = vtVerdictFromName(j['vtVerdict']);
    final heldForConsent =
        quarantined &&
        vtVerdict != null &&
        vtQuarantineAction(vtVerdict) == VtQuarantineAction.holdForConsent;
    final speed = status == 'running' ? _meter.speedOf(id) : 0.0;
    final eta = TransferMeter.eta(
      total: total,
      downloaded: downloaded,
      speed: speed,
    );

    final String line;
    if (failed) {
      line = 'Failed: ${_errorText(j['error'] as String?)}';
    } else if (quarantined && vtVerdict == null) {
      line = 'Checking with VirusTotal… held back, not saved yet';
    } else if (heldForConsent) {
      line = vtHeldText(
        vtVerdict,
        malicious: (j['vtMalicious'] as num?)?.toInt() ?? 0,
        suspicious: (j['vtSuspicious'] as num?)?.toInt() ?? 0,
      );
    } else if ((status == 'waiting_wifi' || status == 'waiting_connection')) {
      final pos = downloadQueuePosition(_jobs, id);
      // Offline: say plainly it resumes by itself, and show real
      // progress instead of "Unknown size" when total is not known yet.
      final waiting = status == 'waiting_connection'
          ? 'Waiting for connection · resumes automatically'
          : 'Waiting for Wi-Fi · resumes on Wi-Fi';
      line =
          '$waiting${pos != null && pos > 1 ? ' · Queued #$pos' : ''}'
          '${downloaded > 0 ? ' · ${_progressText(downloaded, total)}' : (total > 0 ? ' · ${formatBytes(total)}' : '')}';
    } else if (status == 'pending') {
      final pos = downloadQueuePosition(_jobs, id);
      line = pos != null && pos > 1 ? 'Queued #$pos' : 'Starting…';
    } else if (status == 'paused') {
      line = 'Paused · ${_progressText(downloaded, total)}';
    } else {
      final parts = [
        _progressText(downloaded, total),
        if (speed > 0) formatSpeed(speed),
        if (eta != null) '${formatEta(eta)} left',
      ];
      line = parts.join(' · ');
    }

    return _Card(
      key: ValueKey('active-$id'),
      leading: _KindBox(kind: downloadKindFor(name), danger: failed),
      title: name,
      subtitle: line,
      tag: viaTor ? 'via Tor' : null,
      progress:
          failed ||
              quarantined ||
              status == 'pending' ||
              (status == 'waiting_wifi' || status == 'waiting_connection')
          ? null
          : (total > 0 ? (downloaded / total).clamp(0.0, 1.0) : null),
      showProgress: !failed && !quarantined,
      actions: [
        if (heldForConsent)
          _pill('Save Anyway'.tr, () => _quarantineRelease(id)),
        if (heldForConsent)
          _pill('Delete File'.tr, () => _quarantineDiscard(j), danger: true),
        // No Retry for a VirusTotal-blocked file: it would only fetch the
        // same malicious bytes again.
        if (failed && j['error'] != 'virustotal_malicious')
          _pill(
            'Retry'.tr,
            () => _retry(
              url: j['url'] as String? ?? '',
              fileName: name,
              viaTor: viaTor,
              jobId: id,
            ),
          ),
        if (failed) _pill('Remove'.tr, () => _remove(id), danger: true),
        if (!failed && status == 'running' && j['resumable'] == true)
          _pill(
            'Pause'.tr,
            () => _control(() => PlatformService.instance.downloadPause(id)),
          ),
        if (status == 'paused')
          _pill(
            'Resume'.tr,
            () => _control(() => PlatformService.instance.downloadResume(id)),
          ),
        if (!failed && !heldForConsent)
          _pill('Cancel'.tr, () => _remove(id), danger: true),
      ],
    );
  }

  /// A download the app had started but no longer has (for example, after a restart).
  Widget _interruptedCard(LiveEntry e) {
    return _Card(
      key: ValueKey('interrupted-${e.url}-${e.fileName}'),
      leading: _KindBox(kind: downloadKindFor(e.fileName), danger: true),
      title: e.fileName,
      subtitle: 'Interrupted. Retry to download it again.'.tr,
      tag: e.viaTor ? 'via Tor' : null,
      actions: [
        _pill(
          'Retry'.tr,
          () => _retry(url: e.url, fileName: e.fileName, viaTor: e.viaTor),
        ),
        _pill('Remove'.tr, () => _forgetInterrupted(e), danger: true),
      ],
    );
  }

  Widget _completedCard(DownloadItem item) {
    final kind = item.kind;
    final domain = item.viaTor
        ? 'Tor download'
        : item.url.isEmpty
        ? 'Unknown source'
        : downloadDomainFor(item.url);
    final size = item.sizeBytes >= 0
        ? formatBytes(item.sizeBytes)
        : 'Unknown size';
    return _Card(
      key: ValueKey('done-${item.savedUri}'),
      onTap: () => _open(item, share: false),
      leading: kind == DownloadKind.image || kind == DownloadKind.video
          ? _Thumb(future: _thumbFor(item.savedUri), kind: kind)
          : _KindBox(kind: kind),
      title: item.fileName,
      subtitle: '$size · $domain',
      tag: item.viaTor ? 'via Tor' : null,
      trailing: PopupMenuButton<String>(
        tooltip: 'More'.tr,
        color: OxideColors.surfaceElevated,
        icon: OxideIcon(
          'more_vert',
          size: 20,
          color: OxideColors.textSecondary,
        ),
        onSelected: (v) {
          switch (v) {
            case 'open':
              _open(item, share: false);
            case 'open_external':
              _open(item, share: false, forceExternal: true);
            case 'play':
              _open(item, share: false, forceExternal: true, play: true);
            case 'rename':
              _rename(item);
            case 'share':
              _open(item, share: true);
            case 'copy':
              _copySource(item);
            case 'checksum':
              _checksum(item);
            case 'virustotal':
              _vtCheck(item);
            case 'delete':
              _delete(item);
          }
        },
        itemBuilder: (_) => [
          _menuItem('open', 'Open', 'external_link'),
          if (item.isMedia) _menuItem('play', 'Play in Media Player', 'play'),
          if (isPdfFileName(item.fileName))
            _menuItem('open_external', 'Open in Another App', 'external_link'),
          _menuItem('rename', 'Rename', 'edit'),
          _menuItem('share', 'Share', 'share'),
          if (item.url.isNotEmpty) _menuItem('copy', 'Copy Source URL', 'link'),
          _menuItem('checksum', 'SHA-256 Checksum', 'hash'),
          if (vtShouldCheck(
            enabled: ref.read(settingsProvider).virusTotalEnabled,
            apiKey: ref.read(settingsProvider).virusTotalApiKey,
            viaTor: item.viaTor,
          ))
            _menuItem('virustotal', 'Check with VirusTotal', 'shield_check'),
          _menuItem('delete', 'Delete', 'trash', danger: true),
        ],
      ),
    );
  }

  PopupMenuItem<String> _menuItem(
    String value,
    String label,
    String icon, {
    bool danger = false,
  }) {
    final color = danger ? OxideColors.statusBurn : OxideColors.textPrimary;
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          OxideIcon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Text(
            label.tr,
            style: TextStyle(color: color, fontFamily: OxideTypography.ui),
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, VoidCallback onTap, {bool danger = false}) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: OxideColors.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: danger ? OxideColors.statusBurn : OxideColors.borderSubtle,
          ),
        ),
        child: Text(
          label.tr,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFamily: OxideTypography.ui,
            color: danger ? OxideColors.statusBurn : OxideColors.textPrimary,
          ),
        ),
      ),
    );
  }

  static String _progressText(int downloaded, int total) => total > 0
      ? '${(downloaded / total * 100).floor().clamp(0, 100)}% · '
            '${formatBytes(downloaded)} of ${formatBytes(total)}'
      : '${formatBytes(downloaded)} so far';

  static String _errorText(String? code) {
    if (code == null || code.isEmpty) return 'the download stopped';
    // http_<code> carries the status; anything else after the prefix is not
    // shown raw.
    if (code.startsWith('http_')) {
      final status = code.substring(5);
      return int.tryParse(status) != null
          ? 'the server returned HTTP $status'
          : 'the server refused the download';
    }
    return switch (code) {
      'tor_not_connected' => 'Tor is not connected',
      // Animated images cannot be stripped frame-safely; say what to
      // change instead of a bare failure.
      'exif_strip_failed' =>
        'metadata could not be removed (animated images cannot be stripped), so the file was not saved. '
            'Turn off metadata stripping in Download settings to save it as-is',
      'save_failed' => 'could not save the file',
      'range_unsupported' => 'the server does not support resuming, so the partial download cannot continue',
      'truncated_download' || 'incomplete_download' =>
        'the connection ended before the whole file arrived',
      'content_range_mismatch' || 'content_length_mismatch' =>
        'the server sent a different file than the one that was started',
      'validator_changed' => 'the file changed on the server while downloading. Retry to get the new version',
      'unexpected_extra_bytes' =>
        'the server sent more data than the file size it declared',
      'https_downgrade' => 'the server tried to redirect this secure download to an insecure address, so it was stopped',
      'wifi_lost' => 'Wi-Fi was lost during the download',
      'virustotal_malicious' => 'VirusTotal flagged this file as harmful, so it was blocked and deleted. Nothing was saved',
      'quarantine_declined' =>
        'the held file was deleted instead of being saved',
      'tor_active_direct_blocked' =>
        'Tor is on, so a direct download would reveal your real IP',
      'onion_requires_tor' => 'onion links can only download through Tor',
      _ => 'the download stopped',
    };
  }
}

// ---- Widgets ----

class _StorageHeader extends StatelessWidget {
  final ({int free, int total})? storage;
  final String location;
  const _StorageHeader({required this.storage, required this.location});

  @override
  Widget build(BuildContext context) {
    final s = storage;
    final used = s == null
        ? 0.0
        : ((s.total - s.free) / s.total).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(kOxideCardPadding),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Free space · $location',
                  style: TextStyle(
                    color: OxideColors.textSecondary,
                    fontSize: 12,
                    fontFamily: OxideTypography.ui,
                  ),
                ),
              ),
              if (s != null)
                Text(
                  '${formatBytes(s.free)} free of ${formatBytes(s.total)}',
                  style: TextStyle(
                    color: OxideColors.textPrimary,
                    fontSize: 12,
                    fontFamily: OxideTypography.ui,
                  ),
                ),
            ],
          ),
          if (s != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: used,
                minHeight: 6,
                color: OxideColors.accentPrimary,
                backgroundColor: OxideColors.surfaceElevated,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final String? filterLabel;
  final VoidCallback onPaste;
  const _EmptyState({required this.filterLabel, required this.onPaste});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        child: OxideEmptyState(
          icon: 'download',
          title: filterLabel == null
              ? 'No downloads yet'
              : 'No $filterLabel downloads',
          message: filterLabel == null
              ? 'Files you download appear here. Paste a link to start '
                    'a multi-segment download.'
              : 'Nothing in this filter yet. Everything you have '
                    'downloaded is under All.',
          actionLabel: filterLabel == null ? 'Paste Link to Download' : null,
          onAction: filterLabel == null ? onPaste : null,
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final Widget leading;
  final String title;
  final String subtitle;
  final String? tag;
  final double? progress;
  final bool showProgress;
  final List<Widget> actions;
  final Widget? trailing;
  final VoidCallback? onTap;

  _Card({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    this.tag,
    this.progress,
    this.showProgress = false,
    this.actions = const [],
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: kOxideCardGap),
      padding: const EdgeInsets.all(kOxideCardPadding),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                leading,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: OxideColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          fontFamily: OxideTypography.ui,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              subtitle.tr,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: OxideColors.textSecondary,
                                fontSize: 12,
                                fontFamily: OxideTypography.ui,
                              ),
                            ),
                          ),
                          if (tag != null) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: OxideColors.statusOnionBg,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                tag!,
                                style: TextStyle(
                                  color: OxideColors.statusOnion,
                                  fontSize: 10,
                                  fontFamily: OxideTypography.ui,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            if (showProgress) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  color: OxideColors.accentPrimary,
                  backgroundColor: OxideColors.surfaceElevated,
                ),
              ),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: kOxideRowGap,
                runSpacing: kOxideRowGap,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KindBox extends StatelessWidget {
  final DownloadKind kind;
  final bool danger;
  const _KindBox({required this.kind, this.danger = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: OxideIcon(
        danger ? 'alert_circle' : downloadKindIcon(kind),
        size: 20,
        color: danger ? OxideColors.statusBurn : OxideColors.textSecondary,
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  final Future<Uint8List?> future;
  final DownloadKind kind;
  const _Thumb({required this.future, required this.kind});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: 44,
        height: 44,
        child: FutureBuilder<Uint8List?>(
          future: future,
          builder: (context, snap) {
            final bytes = snap.data;
            if (bytes == null) return _KindBox(kind: kind);
            return Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            );
          },
        ),
      ),
    );
  }
}

/// Rename dialog: edits the base name only; the extension stays so the
/// file keeps opening in the same apps. Owns its controller.
class _RenameDialog extends StatefulWidget {
  final String baseName;
  final String extension;
  const _RenameDialog({required this.baseName, required this.extension});
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _ctl = TextEditingController(
    text: widget.baseName,
  );
  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Rename file'.tr, style: OxideTypography.screenHeader),
      content: TextField(
        controller: _ctl,
        autofocus: true,
        autocorrect: false,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: 'File name'.tr,
          suffixText: widget.extension.isEmpty ? null : '.${widget.extension}',
        ),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel'.tr),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _ctl.text),
          child: Text(
            'Rename'.tr,
            style: TextStyle(
              color: OxideColors.accentPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// Asks for a link. The dialog owns its controller, so the text field never outlives it.
class _PasteDialog extends StatefulWidget {
  const _PasteDialog();

  @override
  State<_PasteDialog> createState() => _PasteDialogState();
}

class _PasteDialogState extends State<_PasteDialog> {
  final TextEditingController _ctl = TextEditingController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text(
        'Paste Link to Download'.tr,
        style: OxideTypography.screenHeader,
      ),
      content: TextField(
        controller: _ctl,
        autofocus: true,
        autocorrect: false,
        keyboardType: TextInputType.url,
        decoration: const InputDecoration(labelText: 'https://'),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel'.tr),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _ctl.text.trim()),
          child: Text('Download'.tr),
        ),
      ],
    );
  }
}

class _ChecksumDialog extends StatefulWidget {
  final String fileName;
  final String hash;
  const _ChecksumDialog({required this.fileName, required this.hash});

  @override
  State<_ChecksumDialog> createState() => _ChecksumDialogState();
}

class _ChecksumDialogState extends State<_ChecksumDialog> {
  final TextEditingController _expected = TextEditingController();
  String? _result;

  @override
  void dispose() {
    _expected.dispose();
    super.dispose();
  }

  void _check() {
    final typed = _expected.text;
    if (Checksum.normalize(typed) == null) {
      setState(
        () => _result = 'That is not a SHA-256 value (64 hex characters).',
      );
      return;
    }
    setState(
      () => _result = Checksum.matches(widget.hash, typed)
          ? 'Checksum matches.'
          : 'Checksum does NOT match. Do not open this file.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text('SHA-256 Checksum'.tr, style: OxideTypography.screenHeader),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.fileName, style: OxideTypography.settingSubtitle),
            const SizedBox(height: 8),
            SelectableText(widget.hash, style: OxideTypography.monoSmall),
            const SizedBox(height: 12),
            TextField(
              controller: _expected,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Compare with a published SHA-256 (optional)'.tr,
              ),
              onSubmitted: (_) => _check(),
            ),
            if (_result != null) ...[
              const SizedBox(height: 8),
              Text(_result!.tr, style: OxideTypography.settingSubtitle),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: widget.hash));
            if (context.mounted) OxideToast.show(context, 'Checksum copied.');
          },
          child: Text('Copy'.tr),
        ),
        TextButton(onPressed: _check, child: Text('Compare'.tr)),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Close'.tr),
        ),
      ],
    );
  }
}
