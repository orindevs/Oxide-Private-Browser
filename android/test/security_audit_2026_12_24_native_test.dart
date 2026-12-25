import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

/// Regression guards for the 2026-12-24 security audit findings fixed in
/// DownloadEngine.kt, GeckoEngine.kt and MainActivity.kt. Source assertions,
/// matching the existing native-test style in this repo.
void main() {
  const kt = 'android/app/src/main/kotlin/org/oxide/browser';
  final download = _read('$kt/DownloadEngine.kt');
  final gecko = _read('$kt/GeckoEngine.kt');
  final main = _read('$kt/MainActivity.kt');

  group('DownloadEngine', () {
    test('bounded concurrent jobs with a queue and a live-job cap', () {
      expect(download, contains('MAX_ACTIVE_JOBS = 3'));
      expect(download, contains('MAX_LIVE_JOBS = 50'));
      expect(download, contains('queuedJobIds.addLast(job.id)'));
      expect(download, contains('promoteQueued(ctx)'));
      expect(download, contains('"too_many_downloads"'));
    });

    test('size/free-space bound at probe and during unknown-size writes', () {
      expect(download, contains('checkStorageFor(ctx, probe.total)'));
      expect(download, contains('STORAGE_RESERVE_BYTES'));
      expect(download, contains('throw IOException("not_enough_storage")'));
      // Periodic in-write check covering the export copy.
      expect(download, contains('free < STORAGE_RESERVE_BYTES + exportCopy'));
    });

    test('redirects are followed manually and every hop is validated', () {
      expect(download, isNot(contains('instanceFollowRedirects = true')));
      expect(download, contains('instanceFollowRedirects = false'));
      expect(download, contains('validateHop(job, current, isRedirect = hops > 0)'));
      expect(download, contains('"private_redirect_blocked"'));
      expect(download, contains('"onion_requires_tor"'));
      expect(download, contains('"tor_active_direct_blocked"'));
      expect(download, contains('MAX_REDIRECTS = 10'));
    });

    test('MediaStore provenance requires a single numeric row', () {
      expect(download, contains('uri.lastPathSegment?.toLongOrNull()'));
      expect(download, contains('cursor.count != 1'));
    });
  });

  group('GeckoEngine', () {
    test('sensitive stored allows do not inherit across contexts', () {
      expect(gecko, contains('SENSITIVE_PERMISSION_KEYS'));
      expect(gecko, contains('storedAllowTrusted'));
      expect(gecko, contains('standardContext'));
      expect(gecko, contains('decide(host, listOf(key), perm.uri ?: "")'));
      expect(gecko, contains('decide(host, wanted, uri)'));
      // Recent approvals are keyed by origin + tab kind, never host alone.
      expect(gecko, contains('"\$origin|\${tabKindLabel()}|\$key"'));
    });

    test('auth prompt does not present the top origin as verified', () {
      expect(gecko, contains('Requested on page: \$page'));
      expect(gecko, contains('The site asking may be different from this page.'));
      expect(gecko, isNot(contains('labelled with the verified origin')));
    });

    test('profile wipe clears every container generation', () {
      expect(gecko, contains('for (generation in 0..current)'));
      expect(gecko, contains('"\$base-g\$generation"'));
    });

    test('window.print requires the shown tab and is rate-limited', () {
      final printDelegate = gecko.substring(
        gecko.indexOf('session.setPrintDelegate'),
        gecko.indexOf('session.setPrintDelegate') + 900,
      );
      expect(printDelegate, contains('if (!isShownTab()) return'));
      expect(printDelegate, contains('PAGE_PRINT_MIN_INTERVAL_MS'));
      // The popup fix must stay: popup sessions are handed back unopened.
      expect(gecko, contains('private val deferSessionOpen: Boolean = false'));
      expect(gecko, contains('if (!deferSessionOpen) session.open'));
    });

    test('top-level data: check canonicalises and blocks SVG/empty types', () {
      expect(gecko, contains('"text/html", "application/xhtml+xml", "image/svg+xml"'));
      expect(gecko, contains('mediaType.isEmpty()'));
      expect(gecko, contains('.replace("%2f", "/")'));
    });
  });

  group('MainActivity', () {
    test('pinned-shortcut extra goes through the external-link policy', () {
      expect(main, contains('enqueuePending(pendingExternalUrls, pinned)'));
      expect(main, isNot(contains('enqueuePending(pendingPinnedUrls, pinned)')));
    });

    test('external VIEW URLs are length-capped before queueing', () {
      expect(main, contains('MAX_EXTERNAL_URL_CHARS = 8192'));
      expect(main, contains('if (url.length > MAX_EXTERNAL_URL_CHARS) return'));
    });

    test('suggestion fetch refuses direct traffic while Tor is active', () {
      final fetch = main.substring(
        main.indexOf('"fetchSuggestions"'),
        main.indexOf('"fetchSuggestions"') + 900,
      );
      expect(fetch, contains('TorRouteExtension.isTorActive()'));
      expect(fetch, contains('"tor_active_direct_blocked"'));
    });

    test('bookmark-import picker requests read only, nothing persistable', () {
      final pick = main.substring(
        main.indexOf('"pickDestination"'),
        main.indexOf('"readTextFromUri"'),
      );
      final openBranch = pick.substring(pick.indexOf('mode == "open"'));
      expect(openBranch, contains('addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)'));
      expect(main, contains('val flags = if (mode == "open") 0'));
    });

    test('text read/write require picker or persisted-grant provenance', () {
      expect(main, contains('check(isGrantedTextUri(uri, write = false))'));
      expect(main, contains('check(isGrantedTextUri(uri, write = true))'));
      expect(main, contains('if (uri.scheme != "content") return false'));
      expect(main, contains('recordPickerGrant(uri, writeAllowed = mode != "open")'));
    });
  });
}
