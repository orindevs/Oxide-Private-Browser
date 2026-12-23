import '../models/download_item.dart';
import '../models/settings_model.dart';
import 'data_store.dart';
import 'platform_service.dart';
import 'profiles.dart';
import 'virustotal.dart';

/// Starts a download the same way for the download form and for links on web pages.
/// When "Ask where to save each file" is on, Android's save picker opens first.
class DownloadStarter {
  DownloadStarter._();

  /// True when a native job belongs to the active profile. Untagged
  /// jobs are the default profile's.
  static bool jobBelongsToActiveProfile(Map<String, dynamic> job) {
    final owner = job['profileId'];
    final active = Profiles.cachedActiveId ?? Profiles.defaultId;
    if (owner == null || owner == '' || owner == Profiles.defaultId) {
      return active == Profiles.defaultId;
    }
    return owner == active;
  }

  static Future<void> _rememberLive(
    LiveEntry entry, {
    String? profileId,
  }) async {
    // The read-modify-write runs under DataStore's per-key lock, so
    // concurrent starts (and the downloads screen) cannot lose entries.
    // A failed save must not report a started download as failed.
    try {
      await DataStore.updateDownloadLive((items) {
        final live = items
            .map(LiveEntry.fromJson)
            .whereType<LiveEntry>()
            .toList();
        items
          ..clear()
          ..addAll(addLive(live, entry).map((e) => e.toJson()));
        return true;
      }, profileId: profileId);
    } catch (_) {}
  }

  /// [viaTor] is true for a download that starts in a Tor tab. It goes through the Tor SOCKS proxy,
  /// or it is refused. It never falls back to a direct connection.
  /// Returns the message to show. Check [started] for success. On success
  /// [jobId] is the native job and [fileName] the sanitised name, so a
  /// caller (the media playlist) can follow this exact download to its
  /// saved file.
  static Future<({bool started, String message, int? jobId, String fileName})>
  start({
    required SettingsState settings,
    required String url,
    String? fileName,
    bool viaTor = false,
  }) async {
    final profileId = Profiles.cachedActiveId;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty ||
        uri.host.contains(' ')) {
      return (
        started: false,
        message: 'Enter a full http(s) link.',
        jobId: null,
        fileName: '',
      );
    }
    if (viaTor && !settings.downloadViaTor) {
      return (
        started: false,
        message: 'Tor tab downloads are off. Turn on Route Tor Tab Downloads Through Tor Proxy in Download Settings.',
        jobId: null,
        fileName: '',
      );
    }
    final name = (fileName == null || fileName.trim().isEmpty)
        ? _nameFromUrl(uri)
        : sanitizeDownloadFileName(fileName);

    String? destUri;
    var destIsTree = false;
    if (settings.askWhereToSave) {
      final pick = await PlatformService.instance.pickDestination(
        'create',
        suggestedName: name,
      );
      if (pick['ok'] != true) {
        return (
          started: false,
          message: pick['reason'] == 'cancelled'
              ? 'Download cancelled.'
              : 'Could not choose a destination.',
          jobId: null,
          fileName: name,
        );
      }
      destUri = pick['uri'] as String?;
    } else if (settings.downloadLocation.startsWith('content://')) {
      destUri = settings.downloadLocation;
      destIsTree = true;
    }

    final res = await PlatformService.instance.downloadEnqueue(
      url: url,
      fileName: name,
      wifiOnly: settings.wifiOnlyLargeDownloads,
      stripExif: settings.stripExif,
      parallel: settings.parallelDownloader,
      destUri: destUri,
      destIsTree: destIsTree,
      viaTor: viaTor,
      // VirusTotal quarantine: only when opted in with a key, never Tor.
      // Native holds the finished file in staging until the verdict.
      profileId: profileId,
      vtApiKey:
          vtShouldCheck(
            enabled: settings.virusTotalEnabled,
            apiKey: settings.virusTotalApiKey,
            viaTor: viaTor,
          )
          ? settings.virusTotalApiKey.trim()
          : null,
    );
    if (res['ok'] == true) {
      // Remember it, so a restart before it finishes shows it as Interrupted (not lost).
      await _rememberLive(
        LiveEntry(url: url, fileName: name, viaTor: viaTor),
        profileId: profileId,
      );
      return (
        started: true,
        message: 'Download started.',
        jobId: (res['id'] as num?)?.toInt(),
        fileName: name,
      );
    }
    return (
      started: false,
      message: _reasonText(res['reason'] as String?),
      jobId: null,
      fileName: name,
    );
  }

  static String _reasonText(String? reason) => switch (reason) {
    'tor_not_connected' =>
      'Tor is not connected. The download was not started.',
    'unsupported_scheme' => 'Enter a full http(s) link.',
    // Known native codes get plain language; an unknown code is kept
    // visible for diagnosis, as before.
    _
        when reason != null &&
            downloadErrorText(reason) != 'the download stopped' =>
      'Could not start: ${downloadErrorText(reason)}.',
    _ => 'Could not start the download. Try again.',
  };

  static String _nameFromUrl(Uri uri) {
    // pathSegments are already percent-decoded once; decoding again would turn a crafted
    // %252e%252e%252f into ./ so the segment is only sanitised, never re-decoded.
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    return segs.isEmpty ? 'download' : sanitizeDownloadFileName(segs.last);
  }
}
