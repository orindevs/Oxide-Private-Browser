// 21 Dec 2026: four Tor fixes. (1) Tor Home bleed and branding. (2) PageSkeleton ends on a finished Tor page.
// (3) torproject.org "Load failed" while .onion loads: DNS, DoH, LNA, watchdog, and the [tor-err] line.
// (4) "Unknown" relay countries (GeoIP) and one shared exit for the Home card and the circuit sheet.
// Source pins check the native side; the widget and state checks run in Dart.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/load_error_text.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('(4) one shared exit for the Home card and the circuit sheet', () {
    test(
      'the shared exit is refreshed after New Circuit, and the last read wins',
      () async {
        var calls = 0;
        final n = TorExitStateNotifier(() async {
          calls++;
          return TorExit(ok: true, ip: '198.51.100.${calls}', country: 'nl');
        });
        await n.refresh();
        expect(n.state?.ip, '198.51.100.1');
        await n.refresh();
        expect(n.state?.ip, '198.51.100.2');
        expect(calls, 2);
      },
    );

    test('a slow older read cannot overwrite a newer exit', () async {
      final gate = Completer<TorExit>();
      var first = true;
      final n = TorExitStateNotifier(() {
        if (first) {
          first = false;
          return gate.future;
        }
        return Future.value(
          const TorExit(ok: true, ip: '203.0.113.9', country: 'de'),
        );
      });
      final old = n.refresh();
      await n.refresh();
      expect(n.state?.ip, '203.0.113.9');
      gate.complete(const TorExit(ok: true, ip: '192.0.2.1', country: 'fr'));
      await old;
      expect(n.state?.ip, '203.0.113.9', reason: 'an older read must not win');
    });

    test('clear forgets the exit when Tor stops', () async {
      final n = TorExitStateNotifier(
        () async => const TorExit(ok: true, ip: '198.51.100.7', country: 'se'),
      );
      await n.refresh();
      n.clear();
      expect(n.state, isNull);
    });

    test(
      'the Home card and the sheet read the shared state, not a private copy',
      () {
        final card = _read('lib/widgets/tor_home_parts.dart');
        expect(
          card,
          contains('TorExit? get _exit => ref.watch(torExitStateProvider);'),
        );
        final sheet = _read('lib/widgets/onion_circuit_sheet.dart');
        expect(
          sheet,
          contains('TorExit? get _route => ref.watch(torExitStateProvider);'),
        );
        expect(sheet, contains('ref.read(torProvider.notifier).newCircuit()'));
        final popover = _read('lib/widgets/shield_popover.dart');
        expect(
          popover,
          contains('final notifier = ref.read(torExitStateProvider.notifier);'),
        );
        expect(popover, contains('await notifier.refresh();'));
      },
    );
  });

  group('(3) Tor load errors', () {
    test('a Tor error caption is a short upper-case code', () {
      expect(torErrorCaption('NET_TIMEOUT'), 'NET_TIMEOUT');
      expect(
        torErrorCaption(' proxy_connection_refused '),
        'PROXY_CONNECTION_REFUSED',
      );
      expect(torErrorCaption('UNKNOWN_HOST'), 'UNKNOWN_HOST');
    });

    test('an empty or unsafe code gives no caption', () {
      expect(torErrorCaption(null), isNull);
      expect(torErrorCaption(''), isNull);
      expect(torErrorCaption('https://example.org/x'), isNull);
      expect(torErrorCaption('A B'), isNull);
    });

    testWidgets('the load error card shows the code caption when given one', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoadErrorCard(
              message: 'Tor could not reach this onion site.',
              url: '',
              code: 'NET_TIMEOUT',
              onRetry: () {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('load-error-code')), findsOneWidget);
      expect(find.text('NET_TIMEOUT'), findsOneWidget);
    });

    testWidgets('the card shows no caption without a code', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoadErrorCard(
              message: 'The page could not be loaded.',
              url: '',
              onRetry: () {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('load-error-code')), findsNothing);
    });

    test('native: the error event carries the code name, and [tor-err] is logged without an address', () {
      final engine = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(
        engine,
        contains('DebugLog.add(\n                        "tor-err",'),
      );
      expect(
        engine,
        contains(
          '"[tor-err] code=\${torErrorCodeName(error.code)} category=\${geckoErrorCategory(error.code)}"',
        ),
      );
      expect(engine, contains('"code" to torErrorCodeName(error.code),'));
      expect(engine, contains('fun torErrorCodeName(code: Int): String'));
      expect(
        engine,
        contains(
          'WebRequestError.ERROR_PROXY_CONNECTION_REFUSED -> "PROXY_CONNECTION_REFUSED"',
        ),
      );
      expect(
        engine,
        contains('WebRequestError.ERROR_NET_TIMEOUT -> "NET_TIMEOUT"'),
      );
      expect(
        engine,
        contains('WebRequestError.ERROR_UNKNOWN_HOST -> "UNKNOWN_HOST"'),
      );
    });

    test('the Tor watchdog is at least 30 seconds (it is 90 s, a notice only, never a failure)', () {
      final tm = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      );
      final m = RegExp(r'const val WATCHDOG_TOR_MS = (\d+)_000L')
          .firstMatch(tm);
      expect(m, isNotNull);
      expect(int.parse(m!.group(1)!), greaterThanOrEqualTo(30));
    });

    test('the Dart error card still uses the readable message for Tor', () {
      expect(
        loadErrorMessage(0, onion: true),
        contains('Tor could not reach this onion site'),
      );
    });
  });

  group('(4) GeoIP and exit country', () {
    test('torrc gets GeoIPFile and GeoIPv6File, and TorProxyManager installs the files', () {
      final builder = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TorrcBuilder.kt',
      );
      expect(builder, contains('GeoIPFile \$geoipPath'));
      expect(builder, contains('GeoIPv6File \$geoip6Path'));
      final proxy = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TorProxyManager.kt',
      );
      expect(proxy, contains('GeoipUtils.overwriteGeoIPFiles(context)'));
      expect(
        proxy,
        contains(
          'TorrcBuilder.build(bridgeLines, geoip?.first, geoip?.second)',
        ),
      );
    });

    test('the GeoIP data comes from tor-android, which the build already depends on', () {
      final gradle = _read('android/app/build.gradle');
      expect(gradle, contains('info.guardianproject:tor-android:0.4.9.18.1'));
    });
  });

  group('(1) Tor Home bleed', () {
    test('the Tor Home root is an opaque ColoredBox on 0xFF0A0810, with the tint above it', () {
      final home = _read('lib/screens/home_screen.dart');
      final start = home.indexOf('Widget _buildTorHome(');
      expect(start, greaterThan(0));
      final body = home.substring(
        start,
        home.indexOf('Widget _buildBottomActionBar', start),
      );
      expect(body, contains("key: const ValueKey('tor-home-root')"));
      expect(body, contains('color: const Color(0xFF0A0810),'));
      // The base colour comes before the tint, so the tint paints above it.
      expect(
        body.indexOf('color: const Color(0xFF0A0810)'),
        lessThan(body.indexOf('RadialGradient(')),
      );
    });
  });

  group('(1)(2) Tor Home cover and skeleton', () {
    test('the skeleton covers from the transition start, and ends once loading stops or progress reaches 0.80', () {
      final screen = _read('lib/screens/browser_screen.dart')
          .replaceAll(RegExp(r'\s+'), ' ');
      // Superseded gate: the skeleton used to be shown only while
      // tab.isLoading && tab.progress < 0.80, which left a window before
      // this navigation's start event where Home faded out over the
      // previous (stale) page. It now covers from the moment the Home
      // transition begins for this tab, whatever the previous page's
      // loading state still says.
      expect(screen, contains('if (homeT != null && homeT.tabId == tab.id)'));
      expect(screen, contains('child: const PageSkeleton()'));
      // The phase-79 end condition is preserved, but only once this
      // navigation has actually started (phase == loading): before its
      // start event, isLoading/progress still describe the previous page
      // and must not dismiss the cover over its stale frame. The safety
      // timer (pinned below) bounds a navigation that never starts.
      expect(
        screen,
        contains(
          'if (t.phase != HomeTransitionPhase.loading) return; '
          'if (!tab.isLoading || tab.progress >= 0.80) '
          '_dismissHomeTransition(t.token);',
        ),
      );
    });

    test('the safety timer is 3500 ms for Tor and 2000 ms for standard and private tabs', () {
      final screen = _read('lib/screens/browser_screen.dart');
      expect(screen, contains('final ms = onion ? 3500 : 2000;'));
    });

    test('the cover ends on the started navigation\'s fcp, stop, or error', () {
      final screen = _read('lib/screens/browser_screen.dart')
          .replaceAll(RegExp(r'\s+'), ' ');
      // Superseded gate: any fcp/stop/error used to end the cover with
      // no nav-number check, so a late event from the previous page
      // could reveal its stale frame. The start event now records this
      // navigation's number (phase awaitingStart -> loading)...
      expect(
        screen,
        contains(
          "case 'start': "
          'ref.read(homeTransitionProvider.notifier).started(e.nav);',
        ),
      );
      // ...and only that navigation's own fcp/stop/error ends the
      // cover. A null nav (start seen without a number) still ends it,
      // preserving the phase-79 fix for a finished Tor page, and the
      // safety timer (pinned above) bounds a missing end event.
      expect(screen, contains("case 'fcp': case 'stop': case 'error':"));
      expect(
        screen,
        contains(
          'if (t.phase == HomeTransitionPhase.loading && '
          '(t.nav == null || e.nav == t.nav)) { '
          '_dismissHomeTransition(t.token); }',
        ),
      );
    });
  });
}
