// Downloads manager: the pure logic behind the screen. No platform calls here, so it is unit tested.

/// Filter chips and card icons. The kind comes from the file extension.
enum DownloadKind { image, video, audio, document, apk, other }

bool _isOnionUrl(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  return host == 'onion' || host.endsWith('.onion');
}

const _imageExts = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'avif', 'bmp'};
const _videoExts = {'mp4', 'webm', 'mkv', 'mov', 'avi', 'm4v', '3gp'};
const _audioExts = {'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'wav', 'flac'};
const _documentExts = {
  'pdf',
  'txt',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
  'odt',
  'ods',
  'odp',
  'rtf',
  'csv',
  'epub',
};

/// Plain-language phrase for a native download error code (and
/// the codes). Lower-case phrase, no full stop, so callers can
/// embed it ("Could not start: …", "Failed — …"). Unknown codes keep the
/// generic phrase instead of leaking a raw code to the user.
String downloadErrorText(String? code) {
  if (code == null || code.isEmpty) return 'the download stopped';
  if (code.startsWith('http_')) {
    final status = code.substring(5);
    return RegExp(r'^[0-9]{3}$').hasMatch(status)
        ? 'the server returned HTTP $status'
        : 'the server refused the download';
  }
  return switch (code) {
    'tor_not_connected' => 'Tor is not connected',
    'tor_disconnected' => 'Tor disconnected during the download',
    'unsupported_scheme' => 'only http(s) links can be downloaded',
    'truncated_download' || 'incomplete_download' =>
      'the connection ended before the file was complete',
    'content_length_mismatch' || 'unexpected_extra_bytes' =>
      'the file size did not match what the server promised',
    'content_range_mismatch' ||
    'range_unsupported' => 'the server does not support resuming this download',
    'validator_changed' =>
      'the file changed on the server, so the download cannot resume',
    'https_downgrade' =>
      'the server tried to move the download to an insecure connection',
    'wifi_lost' => 'Wi-Fi was lost; the download waits for Wi-Fi',
    'waiting_wifi' => 'waiting for Wi-Fi',
    'waiting_connection' => 'waiting for connection',
    'exif_strip_failed' =>
      'metadata could not be removed (an animated image cannot be stripped; '
          'turn off metadata stripping to save it), so the file was not saved',
    'save_failed' => 'the file could not be saved',
    'no_space' => 'there is not enough storage space',
    'cancelled' => 'the download was cancelled',
    'virustotal_malicious' => 'VirusTotal flagged this file as malicious, so it was blocked and deleted',
    'quarantine_declined' => 'the held file was deleted instead of being saved',
    'tor_active_direct_blocked' =>
      'Tor is on, so a direct download would reveal your real IP',
    'onion_requires_tor' => 'onion links can only download through Tor',
    _ => 'the download stopped',
  };
}

String downloadExtension(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot == fileName.length - 1) return '';
  return fileName.substring(dot + 1).toLowerCase();
}

DownloadKind downloadKindFor(String fileName) {
  final ext = downloadExtension(fileName);
  if (ext == 'apk') return DownloadKind.apk;
  if (_imageExts.contains(ext)) return DownloadKind.image;
  if (_videoExts.contains(ext)) return DownloadKind.video;
  if (_audioExts.contains(ext)) return DownloadKind.audio;
  if (_documentExts.contains(ext)) return DownloadKind.document;
  return DownloadKind.other;
}

/// Lucide icon name for a kind (the card's fallback when there is no thumbnail).
String downloadKindIcon(DownloadKind kind) => switch (kind) {
  DownloadKind.image => 'image',
  DownloadKind.video => 'film',
  DownloadKind.audio => 'music',
  DownloadKind.document => 'file_text',
  DownloadKind.apk => 'package',
  DownloadKind.other => 'file',
};

/// Host of the source URL without "www.". Falls back to the raw text for unparseable input.
String downloadDomainFor(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  if (host.isEmpty) return url;
  return host.startsWith('www.') ? host.substring(4) : host;
}

String formatBytes(int bytes) {
  if (bytes < 0) return 'Unknown size';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  if (unit == 0) return '$bytes B';
  final digits = value >= 100 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

String formatSpeed(double bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 B/s';
  return '${formatBytes(bytesPerSecond.round())}/s';
}

/// "45s", "3m 10s", "1h 2m". Used as "<value> left".
String formatEta(Duration eta) {
  final total = eta.inSeconds < 0 ? 0 : eta.inSeconds;
  if (total < 60) return '${total}s';
  final minutes = total ~/ 60;
  if (minutes < 60) return '${minutes}m ${total % 60}s';
  return '${minutes ~/ 60}h ${minutes % 60}m';
}

/// Speed and ETA from successive byte counts. Speed is an exponential moving average so the number does not jump.
class TransferMeter {
  final Map<int, _Sample> _samples = {};

  /// Records the byte count at [now] and returns the smoothed speed in bytes per second.
  double update(int id, int bytes, DateTime now) {
    final prev = _samples[id];
    if (prev == null || bytes < prev.bytes) {
      _samples[id] = _Sample(bytes, now, 0);
      return 0;
    }
    final seconds = now.difference(prev.at).inMilliseconds / 1000.0;
    if (seconds <= 0) return prev.speed;
    final instant = (bytes - prev.bytes) / seconds;
    final speed = prev.speed == 0 ? instant : prev.speed * 0.7 + instant * 0.3;
    _samples[id] = _Sample(bytes, now, speed);
    return speed;
  }

  double speedOf(int id) => _samples[id]?.speed ?? 0;

  void forget(int id) => _samples.remove(id);

  /// Time left, or null when the total is unknown or nothing has arrived yet.
  static Duration? eta({
    required int total,
    required int downloaded,
    required double speed,
  }) {
    if (total <= 0 || speed <= 0 || downloaded >= total) return null;
    return Duration(
      milliseconds: ((total - downloaded) / speed * 1000).round(),
    );
  }
}

class _Sample {
  final int bytes;
  final DateTime at;
  final double speed;
  const _Sample(this.bytes, this.at, this.speed);
}

/// A finished download, kept in the library so it survives a restart.
class DownloadItem {
  final String fileName;
  final String savedUri;
  final String url;
  final bool viaTor;
  final int sizeBytes;
  final int completedAtMs;

  const DownloadItem({
    required this.fileName,
    required this.savedUri,
    required this.url,
    required this.viaTor,
    required this.sizeBytes,
    required this.completedAtMs,
  });

  DownloadKind get kind => downloadKindFor(fileName);

  bool get isMedia => kind == DownloadKind.video || kind == DownloadKind.audio;

  DownloadItem copyWith({String? fileName, String? savedUri}) => DownloadItem(
    fileName: fileName ?? this.fileName,
    savedUri: savedUri ?? this.savedUri,
    url: url,
    viaTor: viaTor,
    sizeBytes: sizeBytes,
    completedAtMs: completedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'fileName': fileName,
    'savedUri': savedUri,
    // A Tor download's source address is never persisted in the
    // library (it would outlive Tor Burn on a normal surface, with
    // its onion host shown as the source domain). The saved file
    // itself stays manageable; only the source link is dropped.
    'url': viaTor ? '' : url,
    'viaTor': viaTor,
    'sizeBytes': sizeBytes,
    'completedAtMs': completedAtMs,
  };

  /// Returns null for an entry that is missing its URI or name (corrupt data is dropped, not shown).
  static DownloadItem? fromJson(Map<String, dynamic> m) {
    final name = m['fileName'];
    final uri = m['savedUri'];
    if (name is! String || name.isEmpty || uri is! String || uri.isEmpty) {
      return null;
    }
    final viaTor = m['viaTor'] == true;
    final rawUrl = m['url'] is String ? m['url'] as String : '';
    return DownloadItem(
      fileName: name,
      savedUri: uri,
      // Scrub entries stored before this rule (and any onion source,
      // however it was recorded) on read.
      url: viaTor || _isOnionUrl(rawUrl) ? '' : rawUrl,
      viaTor: viaTor,
      sizeBytes: m['sizeBytes'] is num ? (m['sizeBytes'] as num).toInt() : -1,
      completedAtMs: m['completedAtMs'] is num
          ? (m['completedAtMs'] as num).toInt()
          : 0,
    );
  }
}

/// A download the app started (from a link, the paste dialog, or Retry). Saved so that a download
/// cut short by an app restart can be shown as Interrupted and retried. The native job list is memory only.
class LiveEntry {
  final String url;
  final String fileName;
  final bool viaTor;

  const LiveEntry({
    required this.url,
    required this.fileName,
    required this.viaTor,
  });

  bool same(LiveEntry other) =>
      url == other.url && fileName == other.fileName && viaTor == other.viaTor;

  Map<String, dynamic> toJson() => {
    'url': url,
    'fileName': fileName,
    'viaTor': viaTor,
  };

  /// Null for an entry without a URL or name (corrupt data is dropped).
  static LiveEntry? fromJson(Map<String, dynamic> m) {
    final url = m['url'];
    final name = m['fileName'];
    if (url is! String || url.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    return LiveEntry(url: url, fileName: name, viaTor: m['viaTor'] == true);
  }
}

class LiveReconcile {
  /// Entries to keep saved: still running, paused, waiting, or interrupted.
  final List<LiveEntry> stored;

  /// Entries with no native job at all. They were cut short (for example by an app restart).
  final List<LiveEntry> interrupted;

  const LiveReconcile(this.stored, this.interrupted);
}

/// Matches saved entries against the native job list. A job that finished, failed, or was cancelled
/// is shown by its own card, so its entry is dropped. An entry with no job at all is interrupted.
LiveReconcile reconcileLive(
  List<LiveEntry> live,
  List<Map<String, dynamic>> jobs,
) {
  final stored = <LiveEntry>[];
  final interrupted = <LiveEntry>[];
  // Each native job accounts for at most one saved entry, and the route (viaTor) is part of
  // the identity: a Tor entry is never reconciled against a direct job, or the other way round.
  final claimed = <int>{};
  for (final entry in live) {
    bool matches(int i) {
      final j = jobs[i];
      return !claimed.contains(i) &&
          j['url'] == entry.url &&
          j['fileName'] == entry.fileName &&
          (j['viaTor'] == true) == entry.viaTor;
    }

    bool running(int i) => const {
      'pending',
      'waiting_wifi',
      'waiting_connection',
      'running',
      'paused',
      // Held in VirusTotal quarantine (checking or awaiting consent):
      // still live, never an interrupted duplicate.
      'quarantined',
    }.contains(jobs[i]['status']);
    var matchIndex = -1;
    // Prefer a still-running job, so a finished duplicate never hides a live one.
    for (var i = 0; i < jobs.length && matchIndex < 0; i++) {
      if (matches(i) && running(i)) matchIndex = i;
    }
    for (var i = 0; i < jobs.length && matchIndex < 0; i++) {
      if (matches(i)) matchIndex = i;
    }
    if (matchIndex < 0) {
      interrupted.add(entry);
      stored.add(entry);
      continue;
    }
    claimed.add(matchIndex);
    final stillRunning = running(matchIndex);
    if (stillRunning) stored.add(entry);
    // Otherwise the job is done, failed, or cancelled, and its own card or the library shows it.
  }
  return LiveReconcile(stored, interrupted);
}

/// Adds [entry] unless an identical one is already saved. Returns the new list.
List<LiveEntry> addLive(List<LiveEntry> live, LiveEntry entry) =>
    live.any(entry.same) ? live : [...live, entry];

/// A safe single file name from untrusted text (a URL path part or a page-supplied name).
/// Any directory part is dropped, separators and control characters are removed, a name that
/// is only dots falls back to `download`, Windows reserved names are prefixed, and the result
/// is capped at 200 characters with its extension kept. The text is used as given: callers
/// must not percent-decode it again (URL path segments are already decoded once).
String sanitizeDownloadFileName(String raw) {
  var name = raw.replaceAll('\\', '/');
  name = name.substring(name.lastIndexOf('/') + 1);
  // Bidi/zero-width controls too: U+202E and friends can make a saved
  // name display with a spoofed extension in file managers.
  name = name.replaceAll(
    RegExp(
      r'[\x00-\x1f\x7f<>:"|?*\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u2069\ufeff]',
    ),
    '',
  );
  name = name.trim();
  while (name.endsWith('.') || name.endsWith(' ')) {
    name = name.substring(0, name.length - 1);
  }
  while (name.startsWith('.') && name.replaceAll('.', '').isEmpty) {
    name = name.substring(1);
  }
  if (name.isEmpty) return 'download';
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  const reserved = {
    'con',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };
  if (reserved.contains(stem.toLowerCase())) name = '_$name';
  const maxLength = 200;
  if (name.length > maxLength) {
    final ext = dot > 0 && name.length - dot <= 16 ? name.substring(dot) : '';
    final keep = maxLength - ext.length;
    // Cut on a rune boundary so a surrogate pair is never split.
    final buffer = StringBuffer();
    for (final rune in name.runes) {
      final char = String.fromCharCode(rune);
      if (buffer.length + char.length > keep) break;
      buffer.write(char);
    }
    name = buffer.toString() + ext;
  }
  return name.isEmpty ? 'download' : name;
}

/// Download queue grouping. Pure logic over the native job maps
/// the Downloads screen already polls: {id, status, downloaded, total}.
/// Buckets: running, queued (pending / waiting for Wi-Fi), paused, and
/// needs-attention (failed / quarantined).
class DownloadQueueSummary {
  const DownloadQueueSummary({
    required this.running,
    required this.queued,
    required this.paused,
    required this.attention,
    required this.downloadedBytes,
    required this.totalBytes,
  });

  final int running;
  final int queued;
  final int paused;
  final int attention;

  /// Aggregate bytes across running+queued+paused jobs with a known total.
  final int downloadedBytes;
  final int totalBytes;

  int get active => running + queued + paused;
  int get total => active + attention;

  /// 0.1 aggregate progress, or null when no job knows its total.
  double? get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : null;

  /// "2 downloading · 1 queued · 1 paused" (empty buckets omitted).
  String get label => [
    if (running > 0) '$running downloading',
    if (queued > 0) '$queued queued',
    if (paused > 0) '$paused paused',
    if (attention > 0) '$attention needs attention',
  ].join(' · ');
}

int _jobInt(Map<String, dynamic> j, String key) =>
    (j[key] as num?)?.toInt() ?? 0;

DownloadQueueSummary downloadQueueSummary(List<Map<String, dynamic>> jobs) {
  var running = 0, queued = 0, paused = 0, attention = 0;
  var downloaded = 0, total = 0;
  for (final j in jobs) {
    final status = j['status'] as String? ?? '';
    switch (status) {
      case 'running':
        running++;
      case 'pending' || 'waiting_wifi' || 'waiting_connection':
        queued++;
      case 'paused':
        paused++;
      case 'failed' || 'quarantined':
        attention++;
      default:
        continue;
    }
    if (status == 'running' || status == 'paused') {
      final t = _jobInt(j, 'total');
      if (t > 0) {
        total += t;
        downloaded += _jobInt(j, 'downloaded').clamp(0, t);
      }
    }
  }
  return DownloadQueueSummary(
    running: running,
    queued: queued,
    paused: paused,
    attention: attention,
    downloadedBytes: downloaded,
    totalBytes: total,
  );
}

/// Queue display order: running first, then queued, paused, and finally
/// failed/quarantined. Stable within a bucket (native order kept).
List<Map<String, dynamic>> sortDownloadQueue(List<Map<String, dynamic>> jobs) {
  int rank(Map<String, dynamic> j) => switch (j['status']) {
    'running' => 0,
    'pending' || 'waiting_wifi' || 'waiting_connection' => 1,
    'paused' => 2,
    _ => 3,
  };
  final indexed = [for (var i = 0; i < jobs.length; i++) (i, jobs[i])];
  indexed.sort((a, b) {
    final r = rank(a.$2).compareTo(rank(b.$2));
    return r != 0 ? r : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 1-based position among queued jobs for [jobId], or null when the job is
/// not queued. Shown as "Queued #n" so waiting order is visible.
int? downloadQueuePosition(List<Map<String, dynamic>> jobs, int jobId) {
  var pos = 0;
  for (final j in sortDownloadQueue(jobs)) {
    final status = j['status'];
    if (status == 'pending' ||
        status == 'waiting_wifi' ||
        status == 'waiting_connection') {
      pos++;
      if (_jobInt(j, 'id') == jobId) return pos;
    }
  }
  return null;
}

/// Builds the new file name for a rename: the user edits the base name,
/// the original extension is kept (so the file still opens in the same
/// apps), path separators and control characters are dropped, and an
/// empty result returns null so the caller can refuse plainly.
String? renamedDownloadName(String currentName, String typedBase) {
  var base = typedBase.trim().replaceAll(
    RegExp(
      r'[/\\\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u2069\ufeff]',
    ),
    '_',
  );
  final ext = downloadExtension(currentName);
  if (ext.isNotEmpty && base.toLowerCase().endsWith('.$ext')) {
    base = base.substring(0, base.length - ext.length - 1).trim();
  }
  base = base.replaceAll(RegExp(r'\.+\s*$'), '').trim();
  if (base.isEmpty) return null;
  if (base.length > 100) base = base.substring(0, 100).trim();
  return ext.isEmpty ? base : '$base.$ext';
}

/// Base name shown in the rename dialog (extension kept separately).
String downloadBaseName(String fileName) {
  final ext = downloadExtension(fileName);
  if (ext.isEmpty) return fileName;
  return fileName.substring(0, fileName.length - ext.length - 1);
}
