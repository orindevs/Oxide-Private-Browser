// 21 Dec 2026: Oxide Tor Home polish. Covers:
//  - the exit IP and country validators (00:00:00, 0.0.0.0, ::, empty and malformed values are never shown);
//  - the obsidian and deep violet palette (no pink or magenta fill or text, the exact tokens);
//  - the one-line route stepper (all five labels share one baseline at a 320dp width);
//  - the source pins for the Tor Home files (no pink hex, no network favicon, no SecureDrop, no fetchMissing).
// Tor is a fake here (no native side). Nothing in this file uses GeckoView.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/services/onion_circuit.dart';
import 'package:oxide_browser/services/tor_countries.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/services/tor_ip.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/theme/tor_home_palette.dart';
import 'package:oxide_browser/widgets/tor_dial_marks.dart';
import 'package:oxide_browser/widgets/tor_home_parts.dart';


/// The shared exit state for tests. It never reads the native side (21 Dec 2026).
class _NoExitState extends TorExitStateNotifier {
  _NoExitState() : super(() async => const TorExit(ok: false, reason: 'tor_not_ready'));
}

class _FakeTor extends TorNotifier {
  _FakeTor(TorStatus status) : super(_NoExitState()) {
    state = status;
  }

  @override
  Future<void> ensureRunning({String? blockedReason}) async {}

  @override
  Future<bool> newCircuit() async => true;
}

String _read(String path) => File(path).readAsStringSync();

/// Source with comments removed, so a warning comment that names a banned value does not trip a pin.
String _code(String path) {
  final raw = _read(path);
  return raw
      .split('\n')
      .map((l) => l.replaceFirst(RegExp(r'^\s*//.*$'), ''))
      .join('\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('exit IP validation', () {
    test('a real IPv4 address is kept, trimmed', () {
      expect(cleanTorIp('185.220.101.4'), '185.220.101.4');
      expect(cleanTorIp('  51.15.20.9 '), '51.15.20.9');
    });

    test('the zero time, 0.0.0.0, the unspecified IPv6 address, empty and malformed values are rejected', () {
      expect(cleanTorIp('00:00:00'), isNull, reason: 'the publication time must never be shown as an IP');
      expect(cleanTorIp('0.0.0.0'), isNull);
      expect(cleanTorIp('::'), isNull);
      expect(cleanTorIp(''), isNull);
      expect(cleanTorIp('   '), isNull);
      expect(cleanTorIp('256.1.1.1'), isNull);
      expect(cleanTorIp('1.2.3'), isNull);
      expect(cleanTorIp('not an ip'), isNull);
      expect(cleanTorIp(null), isNull);
      expect(cleanTorIp(42), isNull);
    });

    test('a non-zero IPv6 address is kept', () {
      expect(cleanTorIp('2001:db8::1'), '2001:db8::1');
    });

    test('a country code must be exactly two letters, and is lower-cased; anything else is ??', () {
      expect(cleanCountryCode('DE'), 'de');
      expect(cleanCountryCode(' nl '), 'nl');
      expect(cleanCountryCode(''), '??');
      expect(cleanCountryCode('deu'), '??');
      expect(cleanCountryCode('1a'), '??');
      expect(cleanCountryCode(null), '??');
    });

    test('torCountryName gives the name for a known code and the upper-case code otherwise', () {
      expect(torCountryName('de'), 'Germany');
      expect(torCountryName('DE'), 'Germany');
      expect(torCountryName('zz'), 'ZZ');
    });

    test('TorExit.fromMap drops a zero-time IP and an unknown country instead of showing them', () {
      final e = TorExit.fromMap({
        'ok': true,
        'ip': '00:00:00',
        'country': '??',
        'hops': [
          {'position': 1, 'nick': 'g', 'ip': '0.0.0.0', 'country': 'NL'},
        ],
      });
      expect(e.ip, '');
      expect(e.country, '??');
      expect(e.hops.single.ip, '');
      expect(e.hops.single.country, 'nl');
    });
  });

  group('palette', () {
    test('the exact tokens from the brief', () {
      expect(TorHomePalette.bgBase, const Color(0xFF0A0810));
      expect(TorHomePalette.bgTint, const Color(0xFF170E24));
      expect(TorHomePalette.cardSurface, const Color(0xFF13101B));
      expect(TorHomePalette.cardBorder, const Color(0xFF2A223B));
      expect(TorHomePalette.accent, const Color(0xFF9B6DFF));
      expect(TorHomePalette.accentSoft, const Color(0xFFA78BFA));
      expect(TorHomePalette.textPrimary, const Color(0xFFF4F4F6));
      expect(TorHomePalette.textSecondary, const Color(0xFF8E8A9E));
      expect(TorHomePalette.greenFill, const Color(0xFF11241B));
      expect(TorHomePalette.greenBorder, const Color(0xFF22543D));
      expect(TorHomePalette.greenText, const Color(0xFF4ADE80));
      expect(TorHomePalette.tonalFill, const Color(0xFF1F1733));
      expect(TorHomePalette.tonalBorder, const Color(0xFF3B2D5E));
      expect(TorHomePalette.tonalText, const Color(0xFFD8C8FF));
      expect(TorHomePalette.nodeFill, const Color(0xFF1B1628));
      expect(TorHomePalette.nodeBorder, const Color(0xFF2F2647));
      expect(TorHomePalette.connector, const Color(0xFF2D2442));
      expect(TorHomePalette.tileFill, const Color(0xFF14111D));
      expect(TorHomePalette.tileBorder, const Color(0xFF251F35));
    });

    test('no palette colour is bright pink or magenta', () {
      final colours = [
        TorHomePalette.bgBase, TorHomePalette.bgTint, TorHomePalette.cardSurface, TorHomePalette.cardBorder,
        TorHomePalette.accent, TorHomePalette.accentSoft, TorHomePalette.textPrimary, TorHomePalette.textSecondary,
        TorHomePalette.greenFill, TorHomePalette.greenBorder, TorHomePalette.greenText, TorHomePalette.tonalFill,
        TorHomePalette.tonalBorder, TorHomePalette.tonalText, TorHomePalette.nodeFill, TorHomePalette.nodeBorder,
        TorHomePalette.connector, TorHomePalette.tileFill, TorHomePalette.tileBorder,
      ];
      for (final c in colours) {
        final hsv = HSVColor.fromColor(c);
        final magentaPink = hsv.hue >= 280 && hsv.saturation > 0.4 && hsv.value > 0.8;
        expect(magentaPink, isFalse, reason: 'colour ${c.toARGB32().toRadixString(16)} is pink or magenta');
      }
      expect(colours.contains(const Color(0xFFE68CFF)), isFalse);
      expect(colours.contains(const Color(0xFFD97AFF)), isFalse);
    });
  });

  group('route stepper', () {
    testWidgets('the five route labels sit on one line at 320dp', (tester) async {
      final tor = _FakeTor(const TorStatus(phase: TorPhase.connected, bootstrap: 100));
      final c = ProviderContainer(overrides: [
        torProvider.overrideWith((ref) => tor),
        torExitLoaderProvider.overrideWithValue(() async => const TorExit(
              ok: true,
              ip: '185.220.101.4',
              country: 'de',
              hops: [
                CircuitRelay(position: 1, nick: 'a', ip: '51.15.20.9', country: 'nl'),
                CircuitRelay(position: 2, nick: 'b', ip: '198.51.100.7', country: 'fr'),
                CircuitRelay(position: 3, nick: 'c', ip: '185.220.101.4', country: 'de'),
              ],
            )),
      ]);
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: TorCircuitCard())),
        ),
      ));
      await tester.pump();
      await tester.pump();

      final tops = [for (final l in ['Device', 'Guard', 'Middle', 'Exit', 'Web']) tester.getTopLeft(find.text(l)).dy];
      expect(tops.toSet().length, 1, reason: 'every node label is on the same line: $tops');
      expect(tester.takeException(), isNull);
    });
  });

  group('bundled marks', () {
    testWidgets('each speed dial key renders a bundled vector mark, and an unknown key renders nothing visible', (tester) async {
      for (final key in ['duckduckgo', 'tor', 'proton', 'wikipedia']) {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: TorDialMark(mark: key)))));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: key);
      }
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: TorDialMark(mark: 'nope')))));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    test('the speed dial lists four real addresses with mark keys', () {
      expect(kTorSpeedDial.map((d) => d.mark), ['duckduckgo', 'tor', 'proton', 'wikipedia']);
      expect(kTorSpeedDial.every((d) => d.url.startsWith('https://')), isTrue);
    });
  });

  group('source pins', () {
    test('the Tor Home files contain no banned pink hex, no network favicon, no fetchMissing, and no SecureDrop', () {
      const files = [
        'lib/widgets/tor_home_parts.dart',
        'lib/widgets/tor_dial_marks.dart',
        'lib/theme/tor_home_palette.dart',
      ];
      for (final f in files) {
        final code = _code(f).toUpperCase();
        expect(code.contains('E68CFF'), isFalse, reason: '$f uses the banned pink');
        expect(code.contains('D97AFF'), isFalse, reason: '$f uses the banned magenta');
        expect(code.contains('FETCHMISSING'), isFalse, reason: '$f must not fetch favicons');
        expect(code.contains('SECUREDROP'), isFalse, reason: '$f must not list SecureDrop');
        expect(code.contains('00:00:00'), isFalse, reason: '$f must not write the zero time');
      }
    });

    test('Tor Home copy: the honest lines are present and the old labels are gone', () {
      final code = _code('lib/widgets/tor_home_parts.dart');
      expect(code, contains('Masked via Tor'));
      expect(code, contains('Circuit ready · Awaiting first request'));
      expect(code, contains('New Circuit'));
      expect(code, isNot(contains('Your Masked IP')));
      expect(code, isNot(contains('Rotate Circuit / New Identity')));
    });

    test('the Tor card and the Tor Home use the palette, not the old statusOnion border or glow', () {
      final home = _code('lib/screens/home_screen.dart');
      final start = home.indexOf('Widget _buildBottomActionBar(');
      final end = home.indexOf('Widget _bottomIconButton(');
      expect(start, isNonNegative);
      final bar = home.substring(start, end);
      expect(bar, contains('TorHomePalette.accentSoft'));
      expect(bar.contains('statusOnion.withValues(alpha: 0.28)'), isFalse, reason: 'the onion bar glow is gone');
      expect(bar.contains('BoxShadow(color: OxideColors.statusOnion'), isFalse);
    });
  });
}
