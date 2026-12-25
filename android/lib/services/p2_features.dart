import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/download_item.dart';
import 'local_store_crypto.dart';
import 'profiles.dart';

class RssItem {
  final String title, link;
  const RssItem(this.title, this.link);
}

/// A saved media link, optionally downloaded for offline playback.
/// [localUri] is the saved file (content:// from MediaStore/SAF, or a
/// file:// path on old Android) produced by the normal download engine;
/// it is only set once that download finished (and passed VirusTotal
/// quarantine when that is on). [pendingJobId]/[pendingFileName]/
/// [pendingSinceMs] follow an in-flight offline download so leaving and
/// reopening the playlist — or restarting the app — can still reconcile
/// it against the native job list / download library.
class MediaItem {
  final String title, url;
  final String? localUri;
  final String? localFileName;
  final int? localSizeBytes;
  final int? downloadedAtMs;
  final int? pendingJobId;
  final String? pendingFileName;
  final int? pendingSinceMs;
  final String? downloadError;

  const MediaItem(
    this.title,
    this.url, {
    this.localUri,
    this.localFileName,
    this.localSizeBytes,
    this.downloadedAtMs,
    this.pendingJobId,
    this.pendingFileName,
    this.pendingSinceMs,
    this.downloadError,
  });

  bool get hasLocalFile => localUri != null && localUri!.isNotEmpty;
  bool get downloadPending => pendingFileName != null;

  MediaItem copyWith({
    String? title,
    String? localUri,
    String? localFileName,
    int? localSizeBytes,
    int? downloadedAtMs,
    int? pendingJobId,
    String? pendingFileName,
    int? pendingSinceMs,
    String? downloadError,
    bool clearLocal = false,
    bool clearPending = false,
    bool clearError = false,
  }) => MediaItem(
    title ?? this.title,
    url,
    localUri: clearLocal ? null : (localUri ?? this.localUri),
    localFileName: clearLocal ? null : (localFileName ?? this.localFileName),
    localSizeBytes: clearLocal ? null : (localSizeBytes ?? this.localSizeBytes),
    downloadedAtMs: clearLocal ? null : (downloadedAtMs ?? this.downloadedAtMs),
    pendingJobId: clearPending ? null : (pendingJobId ?? this.pendingJobId),
    pendingFileName: clearPending
        ? null
        : (pendingFileName ?? this.pendingFileName),
    pendingSinceMs: clearPending
        ? null
        : (pendingSinceMs ?? this.pendingSinceMs),
    downloadError: clearError ? null : (downloadError ?? this.downloadError),
  );

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    if (localUri != null) 'localUri': localUri,
    if (localFileName != null) 'localFileName': localFileName,
    if (localSizeBytes != null) 'localSizeBytes': localSizeBytes,
    if (downloadedAtMs != null) 'downloadedAtMs': downloadedAtMs,
    if (pendingJobId != null) 'pendingJobId': pendingJobId,
    if (pendingFileName != null) 'pendingFileName': pendingFileName,
    if (pendingSinceMs != null) 'pendingSinceMs': pendingSinceMs,
    if (downloadError != null) 'downloadError': downloadError,
  };

  static MediaItem? fromJson(dynamic e) {
    if (e is! Map) return null;
    final u = '${e['url'] ?? ''}';
    final uri = Uri.tryParse(u);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    // A local file reference is only ever a saved-download URI. Anything
    // else (a crafted playlist entry pointing at app-private files) drops
    // the local fields; native re-checks provenance on open/delete too.
    final rawLocal = e['localUri'];
    final localUri =
        rawLocal is String &&
            (rawLocal.startsWith('content://') ||
                rawLocal.startsWith('file://'))
        ? rawLocal
        : null;
    int? nonNegInt(Object? v) => v is num && v >= 0 ? v.toInt() : null;
    String? nonEmpty(Object? v) => v is String && v.isNotEmpty ? v : null;
    return MediaItem(
      '${e['title'] ?? u}',
      u,
      localUri: localUri,
      localFileName: localUri == null ? null : nonEmpty(e['localFileName']),
      localSizeBytes: localUri == null ? null : nonNegInt(e['localSizeBytes']),
      downloadedAtMs: localUri == null ? null : nonNegInt(e['downloadedAtMs']),
      pendingJobId: nonNegInt(e['pendingJobId']),
      pendingFileName: nonEmpty(e['pendingFileName']),
      pendingSinceMs: nonNegInt(e['pendingSinceMs']),
      downloadError: nonEmpty(e['downloadError']),
    );
  }
}

const mediaExtensions = {
  'mp4',
  'webm',
  'mkv',
  'mov',
  'avi',
  'm4v',
  '3gp',
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'oga',
  'opus',
  'wav',
  'flac',
};

/// File name for an offline media download: the URL's last segment when
/// it looks like media, else the title (keeping a media extension from
/// either). Never invents an extension — a mislabelled container would
/// only fail to play.
String mediaFileNameFor(MediaItem item) {
  final uri = Uri.tryParse(item.url);
  final segs = uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? [];
  final fromUrl = segs.isEmpty ? '' : sanitizeDownloadFileName(segs.last);
  if (mediaExtensions.contains(downloadExtension(fromUrl))) return fromUrl;
  final fromTitle = sanitizeDownloadFileName(item.title);
  if (mediaExtensions.contains(downloadExtension(fromTitle))) return fromTitle;
  if (fromUrl.isNotEmpty && fromUrl != 'download') return fromUrl;
  return fromTitle;
}

/// Where a pending offline download stands, reconciled from the native
/// job list and (after a restart / job eviction) the download library.
enum MediaDownloadState { none, active, quarantined, done, failed }

class MediaDownloadMatch {
  final MediaDownloadState state;
  final int? jobId;
  final String? status;
  final String? savedUri;
  final String? fileName;
  final int? sizeBytes;
  final String? error;
  final String? vtVerdict;
  final int vtMalicious;
  final int vtSuspicious;
  final int downloaded;
  final int total;
  final bool viaTor;

  const MediaDownloadMatch(
    this.state, {
    this.jobId,
    this.status,
    this.savedUri,
    this.fileName,
    this.sizeBytes,
    this.error,
    this.vtVerdict,
    this.vtMalicious = 0,
    this.vtSuspicious = 0,
    this.downloaded = 0,
    this.total = -1,
    this.viaTor = false,
  });
}

/// Matches [item]'s pending download against native [jobs] (snapshot
/// maps) and saved [library] entries (DownloadItem JSON). The exact job
/// id wins; otherwise URL + pending file name, newest job first. A
/// library entry only counts when it completed at/after the download
/// started, so an older download of the same link is never adopted.
MediaDownloadMatch matchMediaDownload(
  MediaItem item,
  List<Map<String, dynamic>> jobs,
  List<Map<String, dynamic>> library,
) {
  if (!item.downloadPending) {
    return const MediaDownloadMatch(MediaDownloadState.none);
  }
  Map<String, dynamic>? job;
  for (final j in jobs) {
    if (item.pendingJobId != null &&
        (j['id'] as num?)?.toInt() == item.pendingJobId) {
      job = j;
      break;
    }
  }
  if (job == null) {
    final candidates =
        jobs
            .where(
              (j) =>
                  j['url'] == item.url && j['fileName'] == item.pendingFileName,
            )
            .toList()
          ..sort(
            (a, b) => ((b['id'] as num?)?.toInt() ?? 0).compareTo(
              (a['id'] as num?)?.toInt() ?? 0,
            ),
          );
    if (candidates.isNotEmpty) job = candidates.first;
  }
  if (job != null) {
    final status = job['status'] as String? ?? '';
    final id = (job['id'] as num?)?.toInt();
    final total = (job['total'] as num?)?.toInt() ?? -1;
    final downloaded = (job['downloaded'] as num?)?.toInt() ?? 0;
    return switch (status) {
      'done' => MediaDownloadMatch(
        MediaDownloadState.done,
        jobId: id,
        status: status,
        savedUri: job['savedUri'] as String?,
        fileName: job['fileName'] as String?,
        sizeBytes: total > 0 ? total : downloaded,
        downloaded: downloaded,
        total: total,
        viaTor: job['viaTor'] == true,
      ),
      'quarantined' => MediaDownloadMatch(
        MediaDownloadState.quarantined,
        jobId: id,
        status: status,
        fileName: job['fileName'] as String?,
        vtVerdict: job['vtVerdict'] as String?,
        vtMalicious: (job['vtMalicious'] as num?)?.toInt() ?? 0,
        vtSuspicious: (job['vtSuspicious'] as num?)?.toInt() ?? 0,
        downloaded: downloaded,
        total: total,
        viaTor: job['viaTor'] == true,
      ),
      'failed' || 'cancelled' => MediaDownloadMatch(
        MediaDownloadState.failed,
        jobId: id,
        status: status,
        fileName: job['fileName'] as String?,
        error: job['error'] as String? ?? status,
        downloaded: downloaded,
        total: total,
        viaTor: job['viaTor'] == true,
      ),
      _ => MediaDownloadMatch(
        MediaDownloadState.active,
        jobId: id,
        status: status,
        fileName: job['fileName'] as String?,
        downloaded: downloaded,
        total: total,
        viaTor: job['viaTor'] == true,
      ),
    };
  }
  final since = item.pendingSinceMs ?? 0;
  Map<String, dynamic>? best;
  for (final e in library) {
    if (e['url'] != item.url || e['fileName'] != item.pendingFileName) {
      continue;
    }
    final at = (e['completedAtMs'] as num?)?.toInt() ?? 0;
    if (at < since) continue;
    if (best == null || at > ((best['completedAtMs'] as num?)?.toInt() ?? 0)) {
      best = e;
    }
  }
  if (best != null && best['savedUri'] is String) {
    return MediaDownloadMatch(
      MediaDownloadState.done,
      status: 'done',
      savedUri: best['savedUri'] as String,
      fileName: best['fileName'] as String?,
      sizeBytes: (best['sizeBytes'] as num?)?.toInt(),
      viaTor: best['viaTor'] == true,
    );
  }
  return const MediaDownloadMatch(MediaDownloadState.none);
}

String _strip(String s) => s
    .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .trim();

/// Largest feed body [parseFeed] will scan. A feed server controls the
/// body, so parsing is bounded before any regex runs over it; the
/// 100-item cap alone does not bound bytes scanned.
const int kMaxFeedChars = 2 * 1024 * 1024;

List<RssItem> parseFeed(String xml) {
  final body = xml.length > kMaxFeedChars
      ? xml.substring(0, kMaxFeedChars)
      : xml;
  final items = <RssItem>[];
  for (final m in RegExp(
    r'<(?:item|entry)\b[^>]*>(.*?)</(?:item|entry)>',
    dotAll: true,
  ).allMatches(body)) {
    final b = m.group(1)!;
    final t =
        RegExp(
          r'<title[^>]*>(.*?)</title>',
          dotAll: true,
        ).firstMatch(b)?.group(1) ??
        '';
    var l =
        RegExp(
          r'<link[^>]*>(.*?)</link>',
          dotAll: true,
        ).firstMatch(b)?.group(1) ??
        '';
    if (l.trim().isEmpty)
      l = RegExp(r'<link[^>]*href="([^"]+)"').firstMatch(b)?.group(1) ?? '';
    final title = _strip(t), link = _strip(l);
    if (title.isNotEmpty &&
        (link.startsWith('http://') || link.startsWith('https://')))
      items.add(RssItem(title, link));
    if (items.length >= 100) break;
  }
  return items;
}

class P2Store {
  static String get _kFeeds =>
      Profiles.keyFor('rss_feeds_v1', profileId: Profiles.cachedActiveId);
  static String get _kMedia =>
      Profiles.keyFor('media_playlist_v1', profileId: Profiles.cachedActiveId);

  static Future<List<String>> feeds() async {
    final key = _kFeeds;
    final p = await SharedPreferences.getInstance();
    return await LocalStoreCrypto.readStringList(p, key) ?? [];
  }

  static Future<void> addFeed(String u) async {
    final key = _kFeeds;
    final p = await SharedPreferences.getInstance();
    final f = await LocalStoreCrypto.readStringList(p, key) ?? [];
    if (!f.contains(u)) f.add(u);
    await LocalStoreCrypto.writeStringList(p, key, f);
  }

  static Future<void> removeFeed(String u) async {
    final key = _kFeeds;
    final p = await SharedPreferences.getInstance();
    final f = (await LocalStoreCrypto.readStringList(p, key) ?? [])
      ..remove(u);
    await LocalStoreCrypto.writeStringList(p, key, f);
  }

  static Future<List<MediaItem>> media() async {
    final key = _kMedia;
    final p = await SharedPreferences.getInstance();
    final raw = await LocalStoreCrypto.readPlain(p, key);
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          if (MediaItem.fromJson(e) case final m?) m,
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveMedia(List<MediaItem> list, {String? key}) async {
    key ??= _kMedia;
    final p = await SharedPreferences.getInstance();
    await LocalStoreCrypto.writePlain(
      p,
      key,
      jsonEncode([for (final e in list.take(200)) e.toJson()]),
    );
  }

  static Future<void> addMedia(MediaItem m) async {
    final key = _kMedia;
    final list = await media();
    list.removeWhere((e) => e.url == m.url);
    list.insert(0, m);
    await _saveMedia(list, key: key);
  }

  static Future<void> removeMedia(String url) async {
    final key = _kMedia;
    final list = await media()
      ..removeWhere((e) => e.url == url);
    await _saveMedia(list, key: key);
  }

  /// Replaces the stored item with the same URL (offline download state).
  /// No-op when the item was removed meanwhile, so a late download
  /// reconcile cannot resurrect a deleted playlist entry.
  static Future<void> updateMedia(MediaItem m) async {
    final key = _kMedia;
    final list = await media();
    final i = list.indexWhere((e) => e.url == m.url);
    if (i < 0) return;
    list[i] = m;
    await _saveMedia(list, key: key);
  }
}

/// Legacy split-view stub, kept for compatibility. The real dual-live
/// split view (second GeckoView surface) lives in lib/state/split_view.dart;
/// see docs/SPLIT_VIEW.md.
class SplitViewState {
  final String? primaryId, secondaryId;
  const SplitViewState({this.primaryId, this.secondaryId});
  bool get active =>
      primaryId != null && secondaryId != null && primaryId != secondaryId;
}
