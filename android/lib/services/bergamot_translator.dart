import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Mozilla Bergamot / Firefox Translations offline packs.
/// Privacy contract: page text is NEVER sent to a server. The only network
/// traffic is opt-in downloading of model files from Mozilla's Remote
/// Settings CDN when the user taps Download. Translation runs locally in
/// the bundled oxide_translate extension with the Bergamot WASM engine
/// (v0.6.0, MPL-2.0; provenance in
/// android/app/src/main/assets/oxide_translate/NOTICE.md).
class BergamotEngineUnavailable implements Exception {
  final String message;
  const BergamotEngineUnavailable([
    this.message = 'Bergamot translation engine is unavailable.',
  ]);
  @override
  String toString() => message;
}

/// The bundled engine, pinned. WASM record major version 3.x pairs with
/// model major versions 1.x/2.x from `translations-models` (not the
/// zstd-compressed `translations-models-v2` 3.x packs, which need the
/// 4.x WASM). Re-fetch with tools/fetch-bergamot.sh.
abstract final class BergamotBundledEngine {
  static const release = 'v0.6.0';
  static const wasmBytes = 4960506;
  static const wasmSha256 =
      'a3a89d9ad0a4ed8f27bf3e403701b23f5709816f6376438503f2fa5b0182c2dc';
  static const glueBytes = 100187;
  static const glueSha256 =
      'faff1ef6285b0d26f01787776fd49299dfb756ecb9688aa990c250e66797b47d';
  static const minModelMajor = 1;
  static const maxModelMajor = 2;
}

class BergamotLanguage {
  final String code;
  final String name;
  const BergamotLanguage(this.code, this.name);
}

/// English-anchored Bergamot languages (subset shown in UI; records may
/// contain more). Sizes are roughly 22–37 MB per direction.
const bergamotLanguages = <BergamotLanguage>[
  BergamotLanguage('en', 'English'),
  BergamotLanguage('ar', 'Arabic'),
  BergamotLanguage('bn', 'Bengali'),
  BergamotLanguage('bg', 'Bulgarian'),
  BergamotLanguage('ca', 'Catalan'),
  BergamotLanguage('cs', 'Czech'),
  BergamotLanguage('da', 'Danish'),
  BergamotLanguage('de', 'German'),
  BergamotLanguage('el', 'Greek'),
  BergamotLanguage('es', 'Spanish'),
  BergamotLanguage('et', 'Estonian'),
  BergamotLanguage('fa', 'Persian'),
  BergamotLanguage('fi', 'Finnish'),
  BergamotLanguage('fr', 'French'),
  BergamotLanguage('hi', 'Hindi'),
  BergamotLanguage('hr', 'Croatian'),
  BergamotLanguage('hu', 'Hungarian'),
  BergamotLanguage('id', 'Indonesian'),
  BergamotLanguage('it', 'Italian'),
  BergamotLanguage('ja', 'Japanese'),
  BergamotLanguage('ko', 'Korean'),
  BergamotLanguage('nl', 'Dutch'),
  BergamotLanguage('nb', 'Norwegian'),
  BergamotLanguage('pl', 'Polish'),
  BergamotLanguage('pt', 'Portuguese'),
  BergamotLanguage('ro', 'Romanian'),
  BergamotLanguage('ru', 'Russian'),
  BergamotLanguage('sk', 'Slovak'),
  BergamotLanguage('sl', 'Slovenian'),
  BergamotLanguage('sv', 'Swedish'),
  BergamotLanguage('tr', 'Turkish'),
  BergamotLanguage('uk', 'Ukrainian'),
  BergamotLanguage('ur', 'Urdu'),
  BergamotLanguage('vi', 'Vietnamese'),
  BergamotLanguage('zh-Hans', 'Chinese (Simplified)'),
  BergamotLanguage('zh-Hant', 'Chinese (Traditional)'),
];

String bergamotLanguageName(String code) => bergamotLanguages
    .firstWhere(
      (l) => l.code == code,
      orElse: () => BergamotLanguage(code, code.toUpperCase()),
    )
    .name;

/// Directional pack id, e.g. `es-en`.
String bergamotPair(String from, String to) => '$from-$to';

/// Packs needed for from->to. Non-English pairs pivot via English.
List<String> bergamotPlan(String from, String to) {
  if (from == to) return const [];
  if (from == 'en' || to == 'en') return [bergamotPair(from, to)];
  return [bergamotPair(from, 'en'), bergamotPair('en', to)];
}

class BergamotFile {
  final String fileType; // model | lex | vocab | srcvocab | trgvocab
  final String name;
  final String version;
  final String hash;
  final int size;
  final String location;
  const BergamotFile({
    required this.fileType,
    required this.name,
    required this.version,
    required this.hash,
    required this.size,
    required this.location,
  });
  String get url =>
      'https://firefox-settings-attachments.cdn.mozilla.net/$location';
}

class BergamotPack {
  final String from;
  final String to;
  final List<BergamotFile> files;
  const BergamotPack(this.from, this.to, this.files);
  String get id => bergamotPair(from, to);
  int get totalBytes => files.fold(0, (a, f) => a + f.size);
  bool get complete =>
      files.any((f) => f.fileType == 'model') &&
      files.any((f) => f.fileType == 'lex') &&
      files.any((f) => f.fileType.contains('vocab'));
}

/// Compares Remote Settings record versions like `2.1`, `1.0a1`.
/// A prerelease (`a` suffix) sorts before its release, as in Firefox.
int bergamotVersionCompare(String a, String b) {
  (List<int>, int) parse(String v) {
    final m = RegExp(r'^(\d+(?:\.\d+)*)(?:a(\d+))?$').firstMatch(v.trim());
    if (m == null) return (const [0], -1);
    return (
      m.group(1)!.split('.').map(int.parse).toList(),
      m.group(2) == null ? 1 << 30 : int.parse(m.group(2)!),
    );
  }

  final (av, ap) = parse(a);
  final (bv, bp) = parse(b);
  for (var i = 0; i < av.length || i < bv.length; i++) {
    final x = i < av.length ? av[i] : 0;
    final y = i < bv.length ? bv[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return ap.compareTo(bp);
}

int bergamotMajorVersion(String version) =>
    int.tryParse(version.split('.').first) ?? 0;

/// Parse Mozilla Remote Settings `translations-models` records JSON.
/// Firefox rule: every file of a pack must carry the exact version of its
/// `model` record, so records are grouped by (pair, version) and the
/// highest *complete* version within the bundled engine's supported model
/// major range wins. Mixing per-file highest versions can pair a 2.x model
/// with a 1.x vocab and break translation.
List<BergamotPack> parseBergamotRecords(String body) {
  final decoded = jsonDecode(body);
  final data = decoded is Map ? decoded['data'] : null;
  if (data is! List) return const [];
  // (pair, version) -> files by type; (pair, version) -> (from, to)
  final groups = <String, Map<String, BergamotFile>>{};
  final meta = <String, (String, String, String)>{};
  for (final raw in data) {
    if (raw is! Map) continue;
    final from = raw['fromLang']?.toString() ?? '';
    final to = raw['toLang']?.toString() ?? '';
    final type = raw['fileType']?.toString() ?? '';
    final version = raw['version']?.toString() ?? '';
    final att = raw['attachment'];
    if (from.isEmpty || to.isEmpty || type.isEmpty || version.isEmpty) continue;
    if (att is! Map) continue;
    final major = bergamotMajorVersion(version);
    if (major < BergamotBundledEngine.minModelMajor ||
        major > BergamotBundledEngine.maxModelMajor) {
      continue;
    }
    final file = BergamotFile(
      fileType: type,
      name: raw['name']?.toString() ?? att['filename']?.toString() ?? type,
      version: version,
      hash: att['hash']?.toString() ?? raw['hash']?.toString() ?? '',
      size: (att['size'] as num?)?.toInt() ?? 0,
      location: att['location']?.toString() ?? '',
    );
    if (file.location.isEmpty) continue;
    final key = '${bergamotPair(from, to)}@$version';
    groups.putIfAbsent(key, () => {})[type] = file;
    meta[key] = (from, to, version);
  }
  const order = {
    'model': 0,
    'lex': 1,
    'vocab': 2,
    'srcvocab': 3,
    'trgvocab': 4,
  };
  final best = <String, BergamotPack>{};
  groups.forEach((key, byType) {
    final (from, to, version) = meta[key]!;
    final files = byType.values.toList()
      ..sort(
        (a, b) => (order[a.fileType] ?? 9).compareTo(order[b.fileType] ?? 9),
      );
    final pack = BergamotPack(from, to, files);
    if (!pack.complete) return;
    final old = best[pack.id];
    if (old == null ||
        bergamotVersionCompare(version, old.files.first.version) > 0) {
      best[pack.id] = pack;
    }
  });
  return best.values.toList()..sort((a, b) => a.id.compareTo(b.id));
}

/// Whole-body fetcher, kept for compatibility / simple fakes. Prefer
/// [BergamotStreamFetcher]: whole-body loads a ~20 MB model into memory and
/// cannot resume.
typedef BergamotFetcher = Future<List<int>> Function(Uri uri);

/// One streamed HTTP response. [abort] tears the connection down promptly
/// (used on cancel / error); [headers] keys are lower-case.
class BergamotStreamResponse {
  final int statusCode;
  final Stream<List<int>> body;
  final int? contentLength;
  final Map<String, String> headers;
  final void Function()? abort;
  const BergamotStreamResponse({
    required this.statusCode,
    required this.body,
    this.contentLength,
    this.headers = const {},
    this.abort,
  });
}

/// Streaming fetcher seam. When [rangeStart] is > 0 the implementation must
/// send `Range: bytes=<rangeStart>-`; the server may answer 206 (resume) or
/// 200 (range ignored, body restarts from byte 0) — both are handled.
typedef BergamotStreamFetcher = Future<BergamotStreamResponse> Function(
  Uri uri, {
  int? rangeStart,
});

/// Cooperative cancellation for a pack download. Cancelling keeps every
/// `.part` file on disk, so the next attempt resumes where this one stopped.
class BergamotCancelToken {
  bool _cancelled = false;
  final _listeners = <void Function()>{};

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const BergamotDownloadCancelled();
  }

  void _addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void _removeListener(void Function() listener) => _listeners.remove(listener);
}

class BergamotDownloadCancelled implements Exception {
  const BergamotDownloadCancelled();
  @override
  String toString() => 'Download cancelled.';
}

/// Aggregate progress for one pack (all files, including bytes resumed
/// from `.part` files already on disk).
class BergamotDownloadProgress {
  final String pair;
  final int bytesDone;
  final int totalBytes;
  const BergamotDownloadProgress({
    required this.pair,
    required this.bytesDone,
    required this.totalBytes,
  });

  /// 0.1, or null when the catalog gave no sizes.
  double? get fraction =>
      totalBytes > 0 ? (bytesDone / totalBytes).clamp(0.0, 1.0) : null;

  /// 0.100 (0 when the total is unknown).
  double get percent => (fraction ?? 0) * 100;

  @override
  String toString() => 'BergamotDownloadProgress($pair $bytesDone/$totalBytes)';
}

typedef BergamotProgressCallback = void Function(
  BergamotDownloadProgress progress,
);

/// Body exceeded its catalog size: the `.part` is not a valid resume
/// prefix and is discarded (unlike network/cancel failures).
class _BergamotOversize extends StateError {
  _BergamotOversize(super.message);
}

const _maxFileBytes = 80 * 1024 * 1024;
const _maxCatalogBytes = 32 * 1024 * 1024;

Future<BergamotStreamResponse> _httpStream(Uri uri, {int? rangeStart}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  try {
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.userAgentHeader, 'OxideBrowser/1.2');
    if (rangeStart != null && rangeStart > 0) {
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
    }
    final res = await req.close().timeout(const Duration(seconds: 60));
    Stream<List<int>> body() async* {
      try {
        // Idle timeout between chunks, not a total-download deadline: a
        // 37 MB pack on a slow link may legitimately take minutes.
        yield* res.timeout(const Duration(minutes: 2));
      } finally {
        client.close(force: true);
      }
    }

    return BergamotStreamResponse(
      statusCode: res.statusCode,
      body: body(),
      contentLength: res.contentLength >= 0 ? res.contentLength : null,
      headers: {
        if (res.headers.value(HttpHeaders.contentRangeHeader) != null)
          HttpHeaders.contentRangeHeader: res.headers.value(
            HttpHeaders.contentRangeHeader,
          )!,
      },
      abort: () => client.close(force: true),
    );
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
}

/// Adapts a whole-body [BergamotFetcher] to the streaming seam (slicing the
/// body for a range request). Only for injected fakes/legacy callers; the
/// real path streams via [_httpStream] and never buffers a model file.
BergamotStreamFetcher _adaptFetcher(BergamotFetcher fetch) {
  return (uri, {rangeStart}) async {
    final bytes = await fetch(uri);
    final start = rangeStart ?? 0;
    if (start > 0) {
      if (start >= bytes.length) {
        return BergamotStreamResponse(
          statusCode: HttpStatus.requestedRangeNotSatisfiable,
          body: const Stream.empty(),
          headers: {HttpHeaders.contentRangeHeader: 'bytes */${bytes.length}'},
        );
      }
      return BergamotStreamResponse(
        statusCode: HttpStatus.partialContent,
        body: Stream.value(bytes.sublist(start)),
        contentLength: bytes.length - start,
        headers: {
          HttpHeaders.contentRangeHeader:
              'bytes $start-${bytes.length - 1}/${bytes.length}',
        },
      );
    }
    return BergamotStreamResponse(
      statusCode: HttpStatus.ok,
      body: Stream.value(bytes),
      contentLength: bytes.length,
    );
  };
}

/// File name safe to place inside the pack dir: catalog names are remote
/// input, so strip any directory components.
String _safeFileName(String name) {
  final base = name.split(RegExp(r'[/\\]')).last.trim();
  if (base.isEmpty || base == '.' || base == '..') {
    throw StateError('Invalid Bergamot file name: $name');
  }
  return base;
}

/// Downloads/stores packs under systemTemp/oxide_bergamot (app cache on
/// Android). Metadata in SharedPreferences. Model download is opt-in only;
/// callers must not download while Tor is on (identity leak via CDN).
/// Downloads stream to `<name>.part` files (never whole-file in memory),
/// fetch up to [maxConcurrentFiles] files in parallel, and resume an
/// existing `.part` with an HTTP Range request. Files are size-verified,
/// then atomically renamed into place and `pack.json` (with each file's
/// catalog hash, verified natively before use) is written last — so a
/// failed/cancelled download never leaves a half-installed pack, and its
/// `.part` files stay for the next attempt to resume.
class BergamotModelManager {
  BergamotModelManager({
    BergamotFetcher? fetcher,
    BergamotStreamFetcher? streamFetcher,
    Directory? root,
    this.maxConcurrentFiles = 4,
  }) : _stream =
           streamFetcher ??
           (fetcher != null ? _adaptFetcher(fetcher) : _httpStream),
       _root = root ?? Directory('${Directory.systemTemp.path}/oxide_bergamot');

  final BergamotStreamFetcher _stream;
  final Directory _root;

  /// Upper bound on simultaneous file downloads within one pack.
  final int maxConcurrentFiles;

  /// Where packs live; handed to native, which streams pack files to the
  /// translation extension after SHA-256 verification.
  String get rootPath => _root.path;
  static const recordsUrl =
      'https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models/records';
  static const _installedKey = 'bergamot_installed_v1';

  // Session catalog cache: the records document is large and identical for
  // every pack, so fetch it once per app session (shared across manager
  // instances) instead of once per download. Failures are not cached.
  static List<BergamotPack>? _catalogCache;
  static Future<List<BergamotPack>>? _catalogInFlight;

  /// Drops the session catalog cache (next [catalog] refetches).
  static void clearCatalogCache() {
    _catalogCache = null;
    _catalogInFlight = null;
  }

  Future<List<BergamotPack>> catalog({bool forceRefresh = false}) async {
    if (!forceRefresh) {
      final cached = _catalogCache;
      if (cached != null) return cached;
      final inFlight = _catalogInFlight;
      if (inFlight != null) return inFlight;
    }
    final future = _fetchCatalog();
    _catalogInFlight = future;
    try {
      final packs = await future;
      _catalogCache = packs;
      return packs;
    } finally {
      if (identical(_catalogInFlight, future)) _catalogInFlight = null;
    }
  }

  Future<List<BergamotPack>> _fetchCatalog() async {
    final res = await _stream(Uri.parse(recordsUrl));
    if (res.statusCode != HttpStatus.ok) {
      res.abort?.call();
      throw HttpException('HTTP ${res.statusCode} for $recordsUrl');
    }
    final chunks = <int>[];
    await for (final chunk in res.body) {
      chunks.addAll(chunk);
      if (chunks.length > _maxCatalogBytes) {
        res.abort?.call();
        throw const HttpException('Bergamot catalog too large');
      }
    }
    return parseBergamotRecords(utf8.decode(chunks));
  }

  Future<Set<String>> installed() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_installedKey) ?? const []).toSet();
  }

  Future<bool> isInstalled(String pair) async =>
      (await installed()).contains(pair);

  Directory packDir(String pair) => Directory('${_root.path}/$pair');

  final _activeDownloads = <String>{};

  bool isDownloading(String pair) => _activeDownloads.contains(pair);

  /// Downloads [pack] with streaming, resume, bounded parallelism and
  /// progress. Throws [BergamotDownloadCancelled] if [cancelToken] fires;
  /// `.part` files are kept either way for a later resume.
  Future<void> download(
    BergamotPack pack, {
    BergamotProgressCallback? onProgress,
    BergamotCancelToken? cancelToken,
  }) async {
    if (pack.files.isEmpty) {
      throw StateError('Bergamot pack ${pack.id} has no files.');
    }
    if (!_activeDownloads.add(pack.id)) {
      throw StateError('Bergamot pack ${pack.id} is already downloading.');
    }
    try {
      await _download(pack, onProgress: onProgress, cancelToken: cancelToken);
    } finally {
      _activeDownloads.remove(pack.id);
    }
  }

  Future<void> _download(
    BergamotPack pack, {
    BergamotProgressCallback? onProgress,
    BergamotCancelToken? cancelToken,
  }) async {
    final dir = packDir(pack.id);
    await dir.create(recursive: true);
    final names = [for (final f in pack.files) _safeFileName(f.name)];
    if (names.toSet().length != names.length) {
      throw StateError('Bergamot pack ${pack.id} has duplicate file names.');
    }
    final total = pack.totalBytes;
    // Bytes counted per file, seeded from any resumable .part already on
    // disk so progress starts where the last attempt stopped.
    final counted = List<int>.filled(pack.files.length, 0);
    for (var i = 0; i < pack.files.length; i++) {
      final part = File('${dir.path}/${names[i]}.part');
      if (await part.exists()) {
        final len = await part.length();
        final size = pack.files[i].size;
        counted[i] = (size > 0 && len > size) ? 0 : len;
      }
    }

    var lastEmitBytes = -1;
    var lastEmitAt = DateTime.fromMillisecondsSinceEpoch(0);
    void emit({bool force = false}) {
      if (onProgress == null) return;
      final done = counted.fold(0, (a, b) => a + b);
      final now = DateTime.now();
      // Throttle UI churn: at most ~10/s unless a big step landed.
      if (!force &&
          done != total &&
          (done - lastEmitBytes).abs() < 64 * 1024 &&
          now.difference(lastEmitAt) < const Duration(milliseconds: 100)) {
        return;
      }
      lastEmitBytes = done;
      lastEmitAt = now;
      onProgress(
        BergamotDownloadProgress(
          pair: pack.id,
          bytesDone: done,
          totalBytes: total,
        ),
      );
    }

    emit(force: true);

    // Child token: external cancel and first-file-failure both stop the
    // sibling downloads promptly, but the original error is what surfaces.
    final child = BergamotCancelToken();
    void onExternalCancel() => child.cancel();
    cancelToken?._addListener(onExternalCancel);
    Object? firstError;
    StackTrace? firstTrace;
    var next = 0;
    Future<void> worker() async {
      while (firstError == null && !child.isCancelled) {
        final i = next++;
        if (i >= pack.files.length) return;
        try {
          await _downloadFile(
            pack.files[i],
            File('${dir.path}/${names[i]}.part'),
            token: child,
            onCounted: (bytes) {
              counted[i] = bytes;
              emit();
            },
          );
          counted[i] = pack.files[i].size > 0 ? pack.files[i].size : counted[i];
          emit();
        } catch (e, st) {
          firstError ??= e;
          firstTrace ??= st;
          child.cancel();
          return;
        }
      }
    }

    try {
      final workers = maxConcurrentFiles.clamp(1, pack.files.length);
      await Future.wait([for (var w = 0; w < workers; w++) worker()]);
    } finally {
      cancelToken?._removeListener(onExternalCancel);
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const BergamotDownloadCancelled();
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstTrace ?? StackTrace.current);
    }
    cancelToken?.throwIfCancelled();

    // Every file is complete and size-verified in its .part; publish the
    // pack atomically (same-directory renames), pack.json last. Hash is
    // recorded in pack.json; native verifies SHA-256 of every file before
    // streaming it to the engine (TranslateExtension.kt).
    for (var i = 0; i < pack.files.length; i++) {
      await _renameOver(
        File('${dir.path}/${names[i]}.part'),
        File('${dir.path}/${names[i]}'),
      );
    }
    final metaPart = File('${dir.path}/pack.json.part');
    await metaPart.writeAsString(
      jsonEncode({
        'pair': pack.id,
        'version': pack.files.first.version,
        'files': [
          for (var i = 0; i < pack.files.length; i++)
            {
              'name': names[i],
              'type': pack.files[i].fileType,
              'hash': pack.files[i].hash,
              'size': pack.files[i].size,
            },
        ],
      }),
      flush: true,
    );
    await _renameOver(metaPart, File('${dir.path}/pack.json'));
    emit(force: true);

    final prefs = await SharedPreferences.getInstance();
    final set = await installed()
      ..add(pack.id);
    await prefs.setStringList(_installedKey, set.toList()..sort());
  }

  static Future<void> _renameOver(File from, File to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      // Some platforms refuse to rename over an existing file.
      if (await to.exists()) await to.delete();
      await from.rename(to.path);
    }
  }

  /// Streams one file into [part], resuming from its current length.
  /// On any failure the `.part` is left in place for the next attempt
  /// (except an oversize/corrupt one, which is discarded).
  Future<void> _downloadFile(
    BergamotFile file,
    File part, {
    required BergamotCancelToken token,
    required void Function(int countedBytes) onCounted,
  }) async {
    var existing = await part.exists() ? await part.length() : 0;
    if (file.size > 0 && existing == file.size) {
      onCounted(existing); // complete .part from an earlier attempt
      return;
    }
    if (file.size > 0 && existing > file.size) {
      await part.delete(); // cannot be a prefix of this file
      existing = 0;
      onCounted(0);
    }

    // At most one fresh restart (416 / mismatched Content-Range).
    for (var attempt = 0; attempt < 2; attempt++) {
      token.throwIfCancelled();
      final rangeStart = existing > 0 ? existing : null;
      final res = await _stream(Uri.parse(file.url), rangeStart: rangeStart);
      if (token.isCancelled) {
        res.abort?.call();
        throw const BergamotDownloadCancelled();
      }

      final bool append;
      if (res.statusCode == HttpStatus.partialContent) {
        final start = _contentRangeStart(res.headers);
        if (start != null && start != existing) {
          res.abort?.call();
          if (attempt == 0 && existing > 0) {
            await part.delete();
            existing = 0;
            onCounted(0);
            continue;
          }
          throw HttpException(
            'Content-Range start $start != resume offset $existing '
            'for ${file.name}',
          );
        }
        append = existing > 0;
      } else if (res.statusCode == HttpStatus.ok) {
        // Server ignored the Range header: body restarts from byte 0.
        append = false;
        if (existing > 0) onCounted(0);
      } else if (res.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
          existing > 0 &&
          attempt == 0) {
        res.abort?.call();
        await part.delete();
        existing = 0;
        onCounted(0);
        continue;
      } else {
        res.abort?.call();
        throw HttpException('HTTP ${res.statusCode} for ${file.url}');
      }

      var written = append ? existing : 0;
      await _pumpToFile(
        res,
        part,
        append: append,
        token: token,
        onChunk: (chunkBytes) {
          written += chunkBytes;
          final cap = file.size > 0 ? file.size : _maxFileBytes;
          if (written > cap) {
            throw _BergamotOversize(
              file.size > 0
                  ? 'Size mismatch for ${file.name}: more than ${file.size} bytes'
                  : 'Bergamot file too large: ${file.name}',
            );
          }
          onCounted(written);
        },
      ).catchError((Object e) async {
        // An oversize body can never become a valid resume prefix. Other
        // failures (network, cancel) keep the .part for resume.
        if (e is _BergamotOversize && await part.exists()) {
          await part.delete();
        }
        throw e;
      });

      final length = await part.length();
      if (file.size > 0 && length != file.size) {
        // Short read: keep the .part; the next attempt resumes from here.
        throw StateError(
          'Size mismatch for ${file.name}: $length != ${file.size}',
        );
      }
      onCounted(length);
      return;
    }
  }

  static int? _contentRangeStart(Map<String, String> headers) {
    final value = headers[HttpHeaders.contentRangeHeader];
    if (value == null) return null;
    final match = RegExp(r'bytes\s+(\d+)-').firstMatch(value);
    return match == null ? null : int.parse(match.group(1)!);
  }

  /// Writes [res] body to [part] chunk by chunk. Cancellation aborts the
  /// connection and stops promptly even if the stream stalls; whatever was
  /// written is flushed to the `.part` before returning/throwing.
  Future<void> _pumpToFile(
    BergamotStreamResponse res,
    File part, {
    required bool append,
    required BergamotCancelToken token,
    required void Function(int chunkBytes) onChunk,
  }) async {
    final sink = part.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    final done = Completer<void>();
    var sinceFlush = 0;
    late StreamSubscription<List<int>> sub;
    void fail(Object e, [StackTrace? st]) {
      if (!done.isCompleted) done.completeError(e, st);
    }

    void onCancel() {
      res.abort?.call();
      unawaited(sub.cancel());
      fail(const BergamotDownloadCancelled());
    }

    sub = res.body.listen(
      (chunk) {
        if (done.isCompleted) return;
        try {
          token.throwIfCancelled();
          onChunk(chunk.length); // may throw on oversize
        } catch (e, st) {
          res.abort?.call();
          unawaited(sub.cancel());
          fail(e, st);
          return;
        }
        sink.add(chunk);
        sinceFlush += chunk.length;
        if (sinceFlush >= 512 * 1024) {
          sinceFlush = 0;
          sub.pause();
          sink
              .flush()
              .then((_) {
                if (!done.isCompleted) sub.resume();
              })
              .catchError((Object e, StackTrace st) {
                fail(e, st);
              });
        }
      },
      onError: fail,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    token._addListener(onCancel);
    try {
      await done.future;
    } finally {
      token._removeListener(onCancel);
      await sub.cancel();
      // Flush whatever arrived so the .part is a valid resume prefix.
      await sink.flush();
      await sink.close();
    }
  }

  Future<void> delete(String pair) async {
    final dir = packDir(pair);
    if (await dir.exists()) await dir.delete(recursive: true);
    final prefs = await SharedPreferences.getInstance();
    final set = await installed()
      ..remove(pair);
    await prefs.setStringList(_installedKey, set.toList()..sort());
  }
}

/// Translation engine boundary. The real engine is the bundled Bergamot
/// WASM in the oxide_translate extension, reached over the gecko channel
/// (GeckoPageChannel.translatePage); page text stays local.
abstract class BergamotEngine {
  Future<List<String>> translate({
    required List<String> texts,
    required String from,
    required String to,
  });
}
