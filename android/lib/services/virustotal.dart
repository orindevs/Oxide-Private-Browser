import 'dart:convert';
import 'dart:io';

import 'bounded_http.dart';

/// VirusTotal hash lookup (opt-in, bring your own API key).
/// Only the SHA-256 hash is sent — the file is never uploaded. Even the
/// hash goes to VirusTotal (Google/Chronicle) with the user's key and IP,
/// so this is off by default and skipped for Tor downloads.
/// Quarantine: when the check is on, the native download engine holds the
/// finished file in app-private staging and runs the hash lookup itself
/// (DownloadEngine.finishOrQuarantine, same thresholds as
/// [vtVerdictFromStats]) before anything is exported to the save folder,
/// so the hold applies even when no Dart screen is open. This Dart lookup
/// remains for a manual re-check of an already-saved file.
enum VtVerdict { clean, suspicious, malicious, unknown, error }

/// What the quarantine does with a verdict. Clean releases to the save
/// folder at once; malicious is blocked and the staged file deleted;
/// unknown, suspicious and a failed check stay held until the user
/// explicitly consents to save the unverified file (or deletes it).
enum VtQuarantineAction { release, holdForConsent, block }

VtQuarantineAction vtQuarantineAction(VtVerdict verdict) => switch (verdict) {
  VtVerdict.clean => VtQuarantineAction.release,
  VtVerdict.malicious => VtQuarantineAction.block,
  VtVerdict.suspicious ||
  VtVerdict.unknown ||
  VtVerdict.error => VtQuarantineAction.holdForConsent,
};

/// Parses the native job's `vtVerdict` snapshot field. Null while the
/// check is still running (`checking`) or when no check applies.
VtVerdict? vtVerdictFromName(Object? name) => switch (name) {
  'clean' => VtVerdict.clean,
  'suspicious' => VtVerdict.suspicious,
  'malicious' => VtVerdict.malicious,
  'unknown' => VtVerdict.unknown,
  'error' => VtVerdict.error,
  _ => null,
};

/// One-line held-in-quarantine explanation for download/playlist cards.
String vtHeldText(VtVerdict verdict, {int malicious = 0, int suspicious = 0}) =>
    switch (verdict) {
      VtVerdict.unknown =>
        'Held back: VirusTotal does not know this file yet. '
            'It is not saved anywhere yet.',
      VtVerdict.suspicious =>
        'Held back: VirusTotal flags this file as suspicious '
            '($malicious malicious, $suspicious suspicious). '
            'It is not saved anywhere yet.',
      VtVerdict.error =>
        'Held back: the VirusTotal check could not be completed, '
            'so this file is unverified. It is not saved anywhere yet.',
      VtVerdict.malicious =>
        'Blocked: VirusTotal flags this file as malicious. It was deleted.',
      VtVerdict.clean => 'VirusTotal: no engine flags this file.',
    };

class VtResult {
  const VtResult(this.verdict, {this.malicious = 0, this.suspicious = 0});
  final VtVerdict verdict;
  final int malicious;
  final int suspicious;

  String get message => switch (verdict) {
    VtVerdict.malicious =>
      'VirusTotal: $malicious engines flag this file as malicious. '
          'Do not open it.',
    VtVerdict.suspicious =>
      'VirusTotal: $suspicious engine(s) find this file suspicious. '
          'Be careful.',
    VtVerdict.clean =>
      'VirusTotal: no engine flags this file. That is not a guarantee '
          'it is safe.',
    VtVerdict.unknown =>
      'VirusTotal does not know this file yet. It has not been checked '
          'by anyone — be careful.',
    VtVerdict.error => 'VirusTotal check failed. The file was not verified.',
  };
}

/// Threshold policy: >=3 malicious = malicious, 1-2 malicious or any
/// suspicious = suspicious, all zero = clean.
VtResult vtVerdictFromStats(Map<String, dynamic> stats) {
  final malicious = (stats['malicious'] as num?)?.toInt() ?? 0;
  final suspicious = (stats['suspicious'] as num?)?.toInt() ?? 0;
  if (malicious >= 3) {
    return VtResult(
      VtVerdict.malicious,
      malicious: malicious,
      suspicious: suspicious,
    );
  }
  if (malicious > 0 || suspicious > 0) {
    return VtResult(
      VtVerdict.suspicious,
      malicious: malicious,
      suspicious: suspicious,
    );
  }
  return const VtResult(VtVerdict.clean);
}

bool isSha256(String s) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s);

/// Whether a download may be checked: opt-in on, key present, never Tor.
bool vtShouldCheck({
  required bool enabled,
  required String apiKey,
  required bool viaTor,
}) => enabled && apiKey.trim().isNotEmpty && !viaTor;

typedef VtFetcher = Future<({int status, String body})> Function(
  Uri uri,
  String apiKey,
);

Future<({int status, String body})> _httpFetch(Uri uri, String apiKey) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(uri);
    // Never follow a redirect with the user's API key attached.
    req.followRedirects = false;
    req.headers.set('x-apikey', apiKey);
    req.headers.set('accept', 'application/json');
    final res = await req.close().timeout(const Duration(seconds: 20));
    final body = utf8.decode(
      await readBoundedBody(
        res,
        maxBytes: 256 * 1024,
        timeout: const Duration(seconds: 20),
      ),
    );
    return (status: res.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

/// Hash lookup only: GET /api/v3/files/{sha256}. 404 = unknown file.
Future<VtResult> vtLookupHash(
  String sha256,
  String apiKey, {
  VtFetcher fetch = _httpFetch,
}) async {
  if (!isSha256(sha256) || apiKey.trim().isEmpty) {
    return const VtResult(VtVerdict.error);
  }
  try {
    final res = await fetch(
      Uri.parse(
        'https://www.virustotal.com/api/v3/files/${sha256.toLowerCase()}',
      ),
      apiKey.trim(),
    );
    if (res.status == 404) return const VtResult(VtVerdict.unknown);
    if (res.status != 200) return const VtResult(VtVerdict.error);
    final decoded = jsonDecode(res.body);
    final stats =
        (((decoded as Map)['data'] as Map?)?['attributes']
                as Map?)?['last_analysis_stats']
            as Map?;
    if (stats == null) return const VtResult(VtVerdict.error);
    return vtVerdictFromStats(Map<String, dynamic>.from(stats));
  } catch (_) {
    return const VtResult(VtVerdict.error);
  }
}
