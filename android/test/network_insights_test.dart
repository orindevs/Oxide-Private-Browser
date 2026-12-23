import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/network_insights_screen.dart';
import 'package:oxide_browser/services/network_insights.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('redactHost', () {
    test('keeps host only: no path, query, user-info or port', () {
      expect(
        redactHost('https://user:pass@www.Example.com:8443/a/b?x=1#y'),
        'example.com',
      );
      expect(redactHost('news.example.co.uk.'), 'news.example.co.uk');
    });

    test('refuses onion and unusable hosts', () {
      expect(redactHost('https://abc.onion/page'), '');
      expect(redactHost(''), '');
      expect(redactHost('https://exa mple.com/'), '');
    });
  });

  group('TlsWarnings.evaluate', () {
    final now = DateTime(2026, 12, 19);

    test('plain http warns, non-web schemes do not', () {
      final w = TlsWarnings.evaluate(url: 'http://example.com/login');
      expect(w.single.code, 'http');
      expect(w.single.severity, TlsSeverity.warning);
      expect(TlsWarnings.evaluate(url: 'about:blank'), isEmpty);
    });

    test('expired, not-yet-valid and expiring-soon certificates', () {
      Map<String, dynamic> cert(int fromDays, int untilDays) => {
        'validFrom': now.add(Duration(days: fromDays)).millisecondsSinceEpoch,
        'validUntil': now.add(Duration(days: untilDays)).millisecondsSinceEpoch,
        'coveredDomains': ['example.com'],
      };
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: cert(-10, -1),
          now: now,
        ).map((w) => w.code),
        contains('expired'),
      );
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: cert(2, 90),
          now: now,
        ).map((w) => w.code),
        contains('not_yet_valid'),
      );
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: cert(-10, 5),
          now: now,
        ).map((w) => w.code),
        contains('expiring_soon'),
      );
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: cert(-10, 90),
          now: now,
        ),
        isEmpty,
      );
    });

    test('name mismatch honours one-label wildcards', () {
      Map<String, dynamic> cert(List<String> names) => {
        'coveredDomains': names,
      };
      expect(
        TlsWarnings.evaluate(
          url: 'https://www.example.com',
          cert: cert(['*.example.com']),
          now: now,
        ),
        isEmpty,
      );
      for (final url in [
        'https://example.com',
        'https://a.b.example.com',
        'https://other.com',
      ]) {
        expect(
          TlsWarnings.evaluate(
            url: url,
            cert: cert(['*.example.com']),
            now: now,
          ).map((w) => w.code),
          contains('name_mismatch'),
          reason: url,
        );
      }
    });

    test('sslError and mixed content', () {
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: {'sslError': true},
          now: now,
        ).single.severity,
        TlsSeverity.critical,
      );
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: {'mixedActive': true, 'mixedPassive': true},
          now: now,
        ).single.code,
        'mixed_active',
      );
      expect(
        TlsWarnings.evaluate(
          url: 'https://example.com',
          cert: {'mixedPassive': true},
          now: now,
        ).single.code,
        'mixed_passive',
      );
    });

    test('error categories', () {
      expect(TlsWarnings.forErrorCategory('certificate')?.code, 'ssl_error');
      expect(TlsWarnings.forErrorCategory('https_only')?.code, 'https_only');
      expect(TlsWarnings.forErrorCategory('network'), isNull);
      expect(
        TlsWarnings.isCertificateMessage(
          "The site's security certificate could not be verified.",
        ),
        isTrue,
      );
    });
  });

  group('PermissionRevoke.sweep', () {
    final now = DateTime(2026, 12, 19);
    final old = now.subtract(const Duration(days: 100)).millisecondsSinceEpoch;

    test('expired sensitive allows are revoked; blocks and content stay', () {
      final result = PermissionRevoke.sweep(
        overrides: {
          'example.com': {
            'camera': 'allow',
            'mic': 'block',
            'javascript': 'allow',
            'zoom': '120',
          },
          'news.com': {'location': 'allow'},
        },
        stamps: {'example.com|camera': old, 'news.com|location': old},
        periodDays: 90,
        now: now,
      );
      expect(
        result.revoked,
        containsAll(['example.com|camera', 'news.com|location']),
      );
      expect(result.overrides['example.com'], {
        'mic': 'block',
        'javascript': 'allow',
        'zoom': '120',
      });
      expect(result.overrides.containsKey('news.com'), isFalse);
      expect(result.stamps, isEmpty);
    });

    test('first sight stamps instead of revoking; never means never', () {
      final first = PermissionRevoke.sweep(
        overrides: {
          'example.com': {'camera': 'allow'},
        },
        stamps: const {},
        periodDays: 90,
        now: now,
      );
      expect(first.revoked, isEmpty);
      expect(first.stamps['example.com|camera'], now.millisecondsSinceEpoch);

      final never = PermissionRevoke.sweep(
        overrides: {
          'example.com': {'camera': 'allow'},
        },
        stamps: {'example.com|camera': old},
        periodDays: 0,
        now: now,
      );
      expect(never.revoked, isEmpty);
      expect(never.overrides['example.com']?['camera'], 'allow');
    });

    test('stale stamps are dropped and inputs are not mutated', () {
      final overrides = {
        'example.com': {'camera': 'allow'},
      };
      final result = PermissionRevoke.sweep(
        overrides: overrides,
        stamps: {'gone.com|camera': old},
        periodDays: 90,
        now: now,
      );
      expect(result.stamps.keys, ['example.com|camera']);
      expect(overrides['example.com'], {'camera': 'allow'});
    });

    test('daysLeft', () {
      expect(
        PermissionRevoke.daysLeft(firstSeenMs: old, periodDays: 90, now: now),
        0,
      );
      expect(
        PermissionRevoke.daysLeft(
          firstSeenMs: now.millisecondsSinceEpoch,
          periodDays: 30,
          now: now,
        ),
        30,
      );
      expect(
        PermissionRevoke.daysLeft(firstSeenMs: old, periodDays: 0, now: now),
        isNull,
      );
    });
  });

  group('NetworkInsights store', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      NetworkInsights.resetForTest();
    });

    test('log is opt-in; meter counts without hosts while it is off', () async {
      await NetworkInsights.ensureLoaded();
      expect(NetworkInsights.logOn, isFalse);
      NetworkInsights.notePageStart('t1', 'https://example.com/secret?x=1');
      await NetworkInsights.notePageEnd('t1', ok: true);
      await NetworkInsights.noteBlocked(
        blockedHost: 'tracker.example',
        recordHost: true,
      );
      expect(NetworkInsights.entries, isEmpty);
      final today = NetworkInsights.meterFor(DateTime.now());
      expect(today.loads, 1);
      expect(today.blocked, 1);
      expect(today.estimatedSavedBytes, greaterThan(0));
    });

    test('opt-in log keeps host only, groups, and warns on http', () async {
      await NetworkInsights.setLogOn(true);
      NetworkInsights.notePageStart('t1', 'http://www.example.com/a?b=c');
      await NetworkInsights.notePageEnd('t1', ok: true);
      await NetworkInsights.noteBlocked(
        blockedHost: 'tracker.example',
        recordHost: true,
      );
      // A tab that was never started (private/onion/container path)
      // records nothing when it ends.
      await NetworkInsights.notePageEnd('private-tab', ok: true);

      final hosts = NetworkInsights.entries.map((e) => e.host).toSet();
      expect(hosts, {'example.com', 'tracker.example'});
      expect(NetworkInsights.entries.any((e) => e.host.contains('/')), isFalse);
      expect(NetworkInsights.warnings.single.detail, contains('Not encrypted'));
      expect(
        NetworkInsights.groupedByHost(NetworkInsights.entries).keys,
        containsAll(['example.com', 'tracker.example']),
      );
      final today = NetworkInsights.meterFor(DateTime.now());
      expect(today.httpLoads, 1);
      expect(today.tlsWarnings, 1);
    });

    test('blocked host is dropped when recordHost is false', () async {
      await NetworkInsights.setLogOn(true);
      await NetworkInsights.noteBlocked(
        blockedHost: 'tracker.example',
        recordHost: false,
      );
      expect(NetworkInsights.entries, isEmpty);
      expect(NetworkInsights.meterFor(DateTime.now()).blocked, 1);
    });

    test('turning the log off clears stored entries', () async {
      await NetworkInsights.setLogOn(true);
      NetworkInsights.notePageStart('t1', 'https://example.com/');
      await NetworkInsights.notePageEnd('t1', ok: true);
      expect(NetworkInsights.entries, isNotEmpty);
      await NetworkInsights.setLogOn(false);
      expect(NetworkInsights.entries, isEmpty);
    });

    test('revoke sweep writes back only when something expired', () async {
      const json = '{"example.com":{"camera":"allow","mic":"block"}}';
      // First sweep stamps; nothing revoked yet.
      expect(await NetworkInsights.runRevokeSweep(json), isNull);
      expect(NetworkInsights.stamps.keys, ['example.com|camera']);
      // Age the stamp past the default period, then sweep again.
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('network_insights_v1')!;
      final aged = raw.replaceAll(
        RegExp(r'"example\.com\|camera":\d+'),
        '"example.com|camera":0',
      );
      await prefs.setString('network_insights_v1', aged);
      NetworkInsights.resetForTest();
      final next = await NetworkInsights.runRevokeSweep(json);
      expect(next, isNotNull);
      expect(next, contains('"mic":"block"'));
      expect(next, isNot(contains('camera')));
    });
  });

  testWidgets('grouped screen shows meter, log, security and revoke sections', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    NetworkInsights.resetForTest();
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: NetworkInsightsScreen())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Network, security & permissions'), findsOneWidget);
    expect(find.text('DATA METER'), findsOneWidget);
    expect(find.text('Loads today'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Keep a network log on this phone'),
      200,
    );
    expect(find.text('NETWORK LOG'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('SECURITY WARNINGS'), 200);
    expect(find.textContaining('no bypass'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Revoke unused site permissions'),
      200,
    );
    expect(find.text('PERMISSION AUTO-REVOKE'), findsOneWidget);
    expect(find.textContaining('After 90 days'), findsOneWidget);
  });

  testWidgets('certificate error card shows security warning, no Tor bypass', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LoadErrorCard(
          message: "The site's security certificate could not be verified.",
          url: 'https://example.com',
          onRetry: () {},
          onOpenTorTab: () {},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('tls-warning')), findsOneWidget);
    expect(find.textContaining('There is no bypass'), findsOneWidget);
    expect(find.text('Open in Tor Tab'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
  });
}
