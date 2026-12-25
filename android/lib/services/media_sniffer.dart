import '../models/download_item.dart';
import '../models/settings_model.dart';
import 'download_starter.dart';
import 'platform_service.dart';

/// UC-style local media sniffing, Dart side.
/// The built-in oxide_media_sniffer WebExtension observes requests a
/// standard tab already made and reports direct media files plus HLS/DASH
/// manifests; when the user opens Download media it also scans the page
/// DOM in every frame (embedded players, og:video, JSON-LD), and flags
/// blob:/MSE playback and segment-only streams so the sheet can answer
/// honestly instead of "nothing found". Private/Tor tabs, onion hosts and
/// YouTube/googlevideo are excluded in the extension and again natively;
/// [isExcluded] repeats the check here so a stale or forged channel reply
/// can never surface a download the rules forbid. Streams are flagged
/// ([SniffedMediaKind.stream]) but never downloaded — Oxide does not fetch
/// HLS/DASH segments or touch DRM.
/// UI integration: call [MediaSniffer.fetch] with the current page URL,
/// show the items, and start a chosen one with [MediaSniffer.download]
/// (which goes through [DownloadStarter], so save-location, Wi-Fi-only,
/// EXIF and VirusTotal settings all apply). Only offer this in standard
/// tabs; the native side returns nothing for private/Tor/onion pages.
enum SniffedMediaKind { video, audio, stream }

/// Pure classification of one URL: what it is, and its format tag
/// (mp4/webm/mp3/m4a/ogg for files, hls/dash for manifests).
class MediaClassification {
  final SniffedMediaKind kind;
  final String format;
  const MediaClassification(this.kind, this.format);

  bool get isStream => kind == SniffedMediaKind.stream;
}

/// One media file (or manifest) a standard tab already loaded.
class SniffedMedia {
  final String url;
  final String pageUrl;

  /// WebExtension tab id, or -1 when unknown. Not a Dart tab id.
  final int tabId;
  final SniffedMediaKind kind;

  /// mp4/webm/mp3/m4a/ogg, or hls/dash for a manifest.
  final String format;
  final String contentType;

  /// Bytes, or -1 when the server did not say.
  final int contentLength;
  final int seenAtMs;

  /// Human label for finds with no meaningful file name (blob/MSE).
  final String label;

  /// Native matched this find to the tab showing the requested page, even
  /// though an embedded player's host differs from the page host.
  final bool matchedTab;

  const SniffedMedia({
    required this.url,
    this.pageUrl = '',
    this.tabId = -1,
    required this.kind,
    required this.format,
    this.contentType = '',
    this.contentLength = -1,
    this.seenAtMs = 0,
    this.label = '',
    this.matchedTab = false,
  });

  /// Direct files only. A manifest is a playlist of segments (often
  /// DRM-protected); Oxide flags it but does not download it.
  bool get downloadable =>
      kind != SniffedMediaKind.stream &&
      !MediaSniffer.isExcluded(url, pageUrl: pageUrl);

  String get host => Uri.tryParse(url)?.host.toLowerCase() ?? '';

  /// Why a stream cannot be downloaded, in plain language for the sheet.
  /// Empty for downloadable files.
  String get streamReason => switch (format) {
    'hls' => 'HLS streaming playlist — no single file to download',
    'dash' => 'DASH streaming playlist — no single file to download',
    'segment' => 'Streaming in segments — no single file to download',
    'mse' => 'Streamed in chunks in the player — no single file to download',
    _ =>
      kind == SniffedMediaKind.stream
          ? 'Streaming media — cannot download'
          : '',
  };

  /// A safe file name for [DownloadStarter]: the URL's last segment when it
  /// already ends in the right extension, else host + format.
  String get suggestedFileName {
    if (label.isNotEmpty) return label;
    final uri = Uri.tryParse(url);
    final segments =
        uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const [];
    if (segments.isNotEmpty) {
      // Strip bidi/zero-width controls a hostile file name can use to
      // disguise its real extension, then force the extension to the
      // classified format: a video/mp4 served as movie.apk must be
      // saved as movie.mp4, never as the type the sheet did not show.
      final name = sanitizeDownloadFileName(
        segments.last.replaceAll(
          RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF]'),
          '',
        ),
      );
      if (name.toLowerCase().endsWith('.$format')) return name;
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      return sanitizeDownloadFileName(
        '${stem.isEmpty ? 'media' : stem}.$format',
      );
    }
    return sanitizeDownloadFileName('${host.isEmpty ? 'media' : host}.$format');
  }

  /// Parses one channel item; null when it is not usable sniffed media
  /// (unknown kind/format, excluded host, or unclassifiable URL).
  static SniffedMedia? fromMap(Map<dynamic, dynamic> m) {
    final url = (m['url'] as String? ?? '').trim();
    final pageUrl = (m['pageUrl'] as String? ?? '').trim();
    if (url.isEmpty || MediaSniffer.isExcluded(url, pageUrl: pageUrl)) {
      return null;
    }
    final contentType = (m['contentType'] as String? ?? '').trim();
    // blob:/MSE sightings carry the page URL itself; there is no media URL
    // to classify, only the honest "it streams in chunks" flag.
    final classified = m['format'] == 'mse' && m['kind'] == 'stream'
        ? const MediaClassification(SniffedMediaKind.stream, 'mse')
        : MediaSniffer.classify(url, contentType: contentType);
    if (classified == null) return null;
    // The channel's kind/format must agree with local classification; a
    // mismatch means the reply is not what it claims, so trust neither.
    final kind = switch (m['kind']) {
      'video' => SniffedMediaKind.video,
      'audio' => SniffedMediaKind.audio,
      'stream' => SniffedMediaKind.stream,
      _ => null,
    };
    if (kind == null || kind != classified.kind) return null;
    return SniffedMedia(
      url: url,
      pageUrl: pageUrl,
      tabId: (m['tabId'] as num?)?.toInt() ?? -1,
      kind: kind,
      format: classified.format,
      contentType: contentType,
      contentLength: (m['contentLength'] as num?)?.toInt() ?? -1,
      seenAtMs: (m['seenAtMs'] as num?)?.toInt() ?? 0,
      label: (m['label'] as String? ?? '').trim(),
      matchedTab: m['matchedTab'] == true,
    );
  }

  SniffedMedia _mergedWith(SniffedMedia other) => SniffedMedia(
    url: url,
    pageUrl: pageUrl.isNotEmpty ? pageUrl : other.pageUrl,
    tabId: tabId >= 0 ? tabId : other.tabId,
    kind: kind,
    format: format,
    contentType: contentType.isNotEmpty ? contentType : other.contentType,
    contentLength: contentLength > 0 ? contentLength : other.contentLength,
    seenAtMs: seenAtMs > other.seenAtMs ? seenAtMs : other.seenAtMs,
    label: label.isNotEmpty ? label : other.label,
    matchedTab: matchedTab || other.matchedTab,
  );
}

class MediaSniffer {
  MediaSniffer._();

  static const Map<String, SniffedMediaKind> _direct = {
    'mp4': SniffedMediaKind.video,
    'webm': SniffedMediaKind.video,
    'mov': SniffedMediaKind.video,
    'm4v': SniffedMediaKind.video,
    'ogv': SniffedMediaKind.video,
    'mkv': SniffedMediaKind.video,
    '3gp': SniffedMediaKind.video,
    '3gpp': SniffedMediaKind.video,
    'mpg': SniffedMediaKind.video,
    'mpeg': SniffedMediaKind.video,
    'mp3': SniffedMediaKind.audio,
    'm4a': SniffedMediaKind.audio,
    'm4b': SniffedMediaKind.audio,
    'ogg': SniffedMediaKind.audio,
    'oga': SniffedMediaKind.audio,
    'opus': SniffedMediaKind.audio,
    'wav': SniffedMediaKind.audio,
    'flac': SniffedMediaKind.audio,
    'aac': SniffedMediaKind.audio,
  };
  static const Map<String, String> _manifests = {'m3u8': 'hls', 'mpd': 'dash'};
  static const Set<String> _segments = {
    'ts',
    'm4s',
    'cmfv',
    'cmfa',
    'cmft',
    'm4f',
  };
  static final RegExp _mediaExtRe = RegExp(
    r'\.(mp4|webm|mov|m4v|ogv|mkv|3gp|3gpp|mpg|mpeg|mp3|m4a|m4b|ogg|oga|opus|wav|flac|aac|m3u8|mpd)(?:[?#&;/]|$)',
    caseSensitive: false,
  );
  static const Map<String, MediaClassification> _contentTypes = {
    'video/mp4': MediaClassification(SniffedMediaKind.video, 'mp4'),
    'video/webm': MediaClassification(SniffedMediaKind.video, 'webm'),
    'video/ogg': MediaClassification(SniffedMediaKind.video, 'ogg'),
    'video/quicktime': MediaClassification(SniffedMediaKind.video, 'mov'),
    'video/x-m4v': MediaClassification(SniffedMediaKind.video, 'm4v'),
    'video/3gpp': MediaClassification(SniffedMediaKind.video, '3gp'),
    'video/x-matroska': MediaClassification(SniffedMediaKind.video, 'mkv'),
    'video/mpeg': MediaClassification(SniffedMediaKind.video, 'mpg'),
    'audio/mpeg': MediaClassification(SniffedMediaKind.audio, 'mp3'),
    'audio/mp3': MediaClassification(SniffedMediaKind.audio, 'mp3'),
    'audio/mp4': MediaClassification(SniffedMediaKind.audio, 'm4a'),
    'audio/x-m4a': MediaClassification(SniffedMediaKind.audio, 'm4a'),
    'audio/ogg': MediaClassification(SniffedMediaKind.audio, 'ogg'),
    'audio/m4a': MediaClassification(SniffedMediaKind.audio, 'm4a'),
    'audio/opus': MediaClassification(SniffedMediaKind.audio, 'opus'),
    'audio/wav': MediaClassification(SniffedMediaKind.audio, 'wav'),
    'audio/x-wav': MediaClassification(SniffedMediaKind.audio, 'wav'),
    'audio/wave': MediaClassification(SniffedMediaKind.audio, 'wav'),
    'audio/flac': MediaClassification(SniffedMediaKind.audio, 'flac'),
    'audio/x-flac': MediaClassification(SniffedMediaKind.audio, 'flac'),
    'audio/aac': MediaClassification(SniffedMediaKind.audio, 'aac'),
    'audio/x-aac': MediaClassification(SniffedMediaKind.audio, 'aac'),
    'application/vnd.apple.mpegurl': MediaClassification(
      SniffedMediaKind.stream,
      'hls',
    ),
    'application/x-mpegurl': MediaClassification(
      SniffedMediaKind.stream,
      'hls',
    ),
    'audio/x-mpegurl': MediaClassification(SniffedMediaKind.stream, 'hls'),
    'audio/mpegurl': MediaClassification(SniffedMediaKind.stream, 'hls'),
    'application/mpegurl': MediaClassification(SniffedMediaKind.stream, 'hls'),
    'video/vnd.apple.mpegurl': MediaClassification(
      SniffedMediaKind.stream,
      'hls',
    ),
    'application/dash+xml': MediaClassification(
      SniffedMediaKind.stream,
      'dash',
    ),
    'video/mp2t': MediaClassification(SniffedMediaKind.stream, 'segment'),
    'video/iso.segment': MediaClassification(
      SniffedMediaKind.stream,
      'segment',
    ),
  };
  static const List<String> _excludedHosts = [
    'youtube.com',
    'youtube-nocookie.com',
    'youtu.be',
    'googlevideo.com',
    'ytimg.com',
  ];
  static final RegExp _drmHint = RegExp(
    r'(widevine|playready|fairplay|license|licence|drm)',
    caseSensitive: false,
  );

  /// Pure: classifies [url] (a recognised [contentType] wins over the
  /// extension; an unrecognised one falls back to it, then to a media
  /// extension buried in a proxy path/query, then to query hints such as
  /// ?mime=video/mp4). Segments (.ts/.m4s/…) classify as stream/segment:
  /// never downloadable, but proof the page streams. Null when the URL is
  /// not media at all. Mirrors classify() in the extension background.
  static MediaClassification? classify(String url, {String? contentType}) {
    final ct = (contentType ?? '').split(';').first.trim().toLowerCase();
    final byType = _contentTypes[ct];
    if (byType != null) return byType;
    final ext = _extensionOf(url);
    final direct = _direct[ext];
    if (direct != null) return MediaClassification(direct, ext);
    final manifest = _manifests[ext];
    if (manifest != null) {
      return MediaClassification(SniffedMediaKind.stream, manifest);
    }
    if (_segments.contains(ext)) {
      return const MediaClassification(SniffedMediaKind.stream, 'segment');
    }
    final buried = _mediaExtRe.firstMatch(url);
    if (buried != null) {
      final bext = buried.group(1)!.toLowerCase();
      final bdirect = _direct[bext];
      if (bdirect != null) return MediaClassification(bdirect, bext);
      final bmanifest = _manifests[bext];
      if (bmanifest != null) {
        return MediaClassification(SniffedMediaKind.stream, bmanifest);
      }
    }
    final hint = _queryHint(url);
    if (hint != null) return hint;
    final path = url.split(RegExp(r'[?#]')).first.toLowerCase();
    if (RegExp(r'/(hls|dash|stream|streams|live)/').hasMatch(path) &&
        RegExp(r'(playlist|manifest|master|index|chunklist)').hasMatch(path) &&
        (ct.isEmpty ||
            ct == 'application/octet-stream' ||
            ct == 'text/plain' ||
            ct == 'application/xml' ||
            ct == 'text/xml')) {
      return MediaClassification(
        SniffedMediaKind.stream,
        path.contains('/dash/') ? 'dash' : 'hls',
      );
    }
    return null;
  }

  static MediaClassification? _queryHint(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    for (final key in const [
      'mime',
      'mimetype',
      'format',
      'filetype',
      'type',
      'ext',
    ]) {
      final value = uri.queryParameters[key]?.trim().toLowerCase();
      if (value == null || value.isEmpty) continue;
      final byType = _contentTypes[value];
      if (byType != null) return byType;
      final direct = _direct[value];
      if (direct != null) return MediaClassification(direct, value);
      final manifest = _manifests[value];
      if (manifest != null) {
        return MediaClassification(SniffedMediaKind.stream, manifest);
      }
      if (value == 'hls' || value == 'dash') {
        return MediaClassification(SniffedMediaKind.stream, value);
      }
    }
    return null;
  }

  static String _extensionOf(String url) {
    final path = url.split(RegExp(r'[?#]')).first.split(';').first;
    final slash = path.lastIndexOf('/');
    final dot = path.lastIndexOf('.');
    if (dot <= slash || dot == path.length - 1) return '';
    return path.substring(dot + 1).toLowerCase();
  }

  static bool _hostExcluded(String host) {
    if (host.isEmpty) return true;
    if (host == 'onion' || host.endsWith('.onion')) return true;
    return _excludedHosts.any((s) => host == s || host.endsWith('.$s'));
  }

  /// Pure: true when [url] (on [pageUrl]) must never be offered — non-web
  /// scheme, onion, YouTube/googlevideo, or a DRM licence endpoint.
  static bool isExcluded(String url, {String pageUrl = ''}) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return true;
    }
    if (_hostExcluded(uri.host.toLowerCase())) return true;
    if (pageUrl.trim().isNotEmpty) {
      final page = Uri.tryParse(pageUrl.trim());
      if (page == null || _hostExcluded(page.host.toLowerCase())) return true;
    }
    if (_drmHint.hasMatch(uri.path)) return true;
    return false;
  }

  /// Pure: parses the channel's item list, dropping anything unusable.
  static List<SniffedMedia> parseItems(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) ...[SniffedMedia.fromMap(e)].whereType<SniffedMedia>(),
    ];
  }

  /// Pure: one entry per URL, keeping the richest fields of each report
  /// (the extension reports before-request and again with headers).
  static List<SniffedMedia> dedupe(List<SniffedMedia> items) {
    final byKey = <String, SniffedMedia>{};
    for (final item in items) {
      // Segment sightings collapse per CDN host and blob/MSE per page:
      // one honest "it streams" row, not hundreds of chunk URLs. A real
      // manifest (hls/dash) makes the segment row redundant, dropped below.
      final key = switch (item.format) {
        'segment' => 'segment|${item.host}',
        'mse' => 'mse|${item.pageUrl}',
        _ => item.url,
      };
      final previous = byKey[key];
      byKey[key] = previous == null ? item : previous._mergedWith(item);
    }
    final values = byKey.values.toList();
    final hasManifest = values.any(
      (i) => i.format == 'hls' || i.format == 'dash',
    );
    if (hasManifest) {
      values.removeWhere((i) => i.format == 'segment');
    }
    return values;
  }

  /// Pure: only the finds whose page host matches [pageUrl]'s host.
  /// An excluded or unusable [pageUrl] (private/onion/YouTube) yields none.
  static List<SniffedMedia> filterForPage(
    List<SniffedMedia> items,
    String pageUrl,
  ) {
    final page = Uri.tryParse(pageUrl.trim());
    if (page == null || _hostExcluded(page.host.toLowerCase())) return const [];
    final host = page.host.toLowerCase();
    return items
        .where(
          (i) =>
              i.matchedTab ||
              Uri.tryParse(i.pageUrl)?.host.toLowerCase() == host,
        )
        .toList();
  }

  /// Pure: display order — downloadable video, then audio, then streams;
  /// larger files first within a kind, newest first as the tiebreak.
  static List<SniffedMedia> sortForDisplay(List<SniffedMedia> items) {
    int rank(SniffedMediaKind k) => switch (k) {
      SniffedMediaKind.video => 0,
      SniffedMediaKind.audio => 1,
      SniffedMediaKind.stream => 2,
    };
    return [...items]..sort((a, b) {
      final byKind = rank(a.kind).compareTo(rank(b.kind));
      if (byKind != 0) return byKind;
      final bySize = b.contentLength.compareTo(a.contentLength);
      if (bySize != 0) return bySize;
      // Manifests before bare segment/MSE sightings within streams.
      int streamRank(SniffedMedia i) => switch (i.format) {
        'hls' || 'dash' => 0,
        'segment' => 1,
        'mse' => 2,
        _ => 0,
      };
      final byStream = streamRank(a).compareTo(streamRank(b));
      if (byStream != 0) return byStream;
      return b.seenAtMs.compareTo(a.seenAtMs);
    });
  }

  /// Finds for the current page (or [tabId] when known), de-duplicated and
  /// in display order. Empty when native has nothing or does not answer.
  static Future<List<SniffedMedia>> fetch({int? tabId, String? pageUrl}) async {
    final reply = await PlatformService.instance.mediaSniffed(
      tabId: tabId,
      pageUrl: pageUrl,
    );
    if (reply['ok'] != true) return const [];
    var items = dedupe(parseItems(reply['items']));
    if (pageUrl != null && pageUrl.trim().isNotEmpty) {
      items = filterForPage(items, pageUrl);
    }
    return sortForDisplay(items);
  }

  /// Starts [item] through the normal download path. Streams and excluded
  /// URLs are refused with a plain-language message and nothing is started.
  /// Never call this for a private/Tor tab: sniffed items only ever come
  /// from standard tabs, and the download is a standard-tab download.
  static Future<({bool started, String message, int? jobId, String fileName})>
  download(SniffedMedia item, {required SettingsState settings}) {
    if (item.kind == SniffedMediaKind.stream) {
      return Future.value((
        started: false,
        message: '${item.streamReason}. Oxide does not download streams.',
        jobId: null,
        fileName: '',
      ));
    }
    if (!item.downloadable) {
      return Future.value((
        started: false,
        message: 'This media cannot be downloaded in Oxide.',
        jobId: null,
        fileName: '',
      ));
    }
    return DownloadStarter.start(
      settings: settings,
      url: item.url,
      fileName: item.suggestedFileName,
    );
  }
}
