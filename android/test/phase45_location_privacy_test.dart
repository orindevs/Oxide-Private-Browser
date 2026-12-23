// 15 Dec 2026: Location & Sensor Privacy, HTTPS pill, Tor Routing Mode, Auto-Clear row.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/location_privacy.dart';
import 'package:oxide_browser/state/settings_provider.dart';

void main() {
  group('defaults', () {
    test('Block All, DoH on, Tor Tabs Only is not the default, motion sensors open', () {
      const s = SettingsState();
      expect(s.locationMode, LocationMode.blockAll);
      expect(s.encryptedDns, isTrue);
      expect(
        s.torActivation,
        TorActivation.torTabsOnly,
      ); // default changed in the Round 3 finishing pass (18 Dec)
      expect(s.blockMotionSensors, isFalse);
      expect(s.mockJitterKm, 0);
      expect(s.mockTimezoneMatch, isTrue);
    });

    test('the three Tor Routing Modes are the only values', () {
      expect(TorActivation.values.map((e) => e.name), [
        'torTabsOnly',
        'allPrivateTabs',
        'alwaysOn',
      ]);
    });
  });

  group('settings file', () {
    test('an old "disabled" Tor value loads as Tor Tabs Only', () {
      final s = settingsStateFromJson({
        'torActivation': 'disabled',
      }, const SettingsState());
      expect(s.torActivation, TorActivation.torTabsOnly);
    });

    test('the other Tor values load unchanged', () {
      expect(
        settingsStateFromJson({
          'torActivation': 'alwaysOn',
        }, const SettingsState()).torActivation,
        TorActivation.alwaysOn,
      );
      expect(
        settingsStateFromJson({
          'torActivation': 'allPrivateTabs',
        }, const SettingsState()).torActivation,
        TorActivation.allPrivateTabs,
      );
    });

    test('location settings survive a save and load', () {
      final chosen = const SettingsState().copyWith(
        locationMode: LocationMode.mock,
        mockPlace: 'tokyo',
        mockLatitude: 35.6762,
        mockLongitude: 139.6503,
        mockTimezone: 'Asia/Tokyo',
        mockJitterKm: 3,
        mockTimezoneMatch: false,
        blockMotionSensors: true,
      );
      final loaded = settingsStateFromJson(
        chosen.toJson(),
        const SettingsState(),
      );
      expect(loaded.locationMode, LocationMode.mock);
      expect(loaded.mockPlace, 'tokyo');
      expect(loaded.mockLatitude, 35.6762);
      expect(loaded.mockLongitude, 139.6503);
      expect(loaded.mockTimezone, 'Asia/Tokyo');
      expect(loaded.mockJitterKm, 3);
      expect(loaded.mockTimezoneMatch, isFalse);
      expect(loaded.blockMotionSensors, isTrue);
    });
  });

  group('provider', () {
    test(
      'mock position is clamped to valid coordinates and jitter to 0-5 km',
      () {
        final c = ProviderContainer();
        addTearDown(c.dispose);
        final n = c.read(settingsProvider.notifier);
        n.setMockLocation(
          place: kMockCustomPlace,
          latitude: 200,
          longitude: -400,
          timezone: 'UTC',
        );
        final s = c.read(settingsProvider);
        expect(s.mockLatitude, 90);
        expect(s.mockLongitude, -180);
        expect(s.mockPlace, kMockCustomPlace);
        n.setMockJitterKm(99);
        expect(c.read(settingsProvider).mockJitterKm, 5);
        n.setMockJitterKm(-2);
        expect(c.read(settingsProvider).mockJitterKm, 0);
      },
    );
  });

  group('validation', () {
    test('coordinates must be numbers inside the valid range', () {
      expect(parseCoordinates('47.3769', '8.5417')?.latitude, 47.3769);
      expect(parseCoordinates(' -33.9 ', '151.2')?.longitude, 151.2);
      expect(parseCoordinates('91', '0'), isNull);
      expect(parseCoordinates('0', '181'), isNull);
      expect(parseCoordinates('abc', '0'), isNull);
      expect(parseCoordinates('NaN', '0'), isNull);
      expect(parseCoordinates('', ''), isNull);
    });

    test('time zones must look like Area/City or UTC', () {
      expect(looksLikeTimezone('Europe/Zurich'), isTrue);
      expect(looksLikeTimezone('America/Argentina/Buenos_Aires'), isTrue);
      expect(looksLikeTimezone('UTC'), isTrue);
      expect(looksLikeTimezone("Europe/Zurich'); alert(1);//"), isFalse);
      expect(looksLikeTimezone('Zurich'), isFalse);
      expect(looksLikeTimezone(''), isFalse);
    });

    test('presets are a bundled offline famous-city catalogue', () {
      expect(kMockLocationPresets.length, greaterThanOrEqualTo(100));
      expect(
        kMockLocationPresets.map((p) => p.id).toSet().length,
        kMockLocationPresets.length,
      );
      for (final p in kMockLocationPresets) {
        expect(p.label, isNotEmpty, reason: p.id);
        expect(p.country, isNotEmpty, reason: p.id);
        expect(
          p.latitude.abs() <= 90 && p.longitude.abs() <= 180,
          isTrue,
          reason: p.id,
        );
        expect(looksLikeTimezone(p.timezone), isTrue, reason: p.id);
      }
      // Ids from the original four-city list stay stable for saved settings.
      expect(presetById('zurich')?.timezone, 'Europe/Zurich');
      expect(presetById('reykjavik')?.label, 'Reykjavik');
      expect(presetById('tokyo')?.label, 'Tokyo');
      expect(presetById('new_york')?.displayLabel, 'New York, United States');
      expect(presetById('dubai')?.timezone, 'Asia/Dubai');
      expect(presetById('nowhere'), isNull);
    });

    test('city search matches city, country, accents and aliases offline', () {
      expect(searchMockLocationPresets('dubai').first.id, 'dubai');
      expect(
        searchMockLocationPresets('United Arab Emirates').map((p) => p.id),
        containsAll(['dubai', 'abu_dhabi']),
      );
      expect(searchMockLocationPresets('sao paulo').first.id, 'sao_paulo');
      expect(searchMockLocationPresets('NYC').first.id, 'new_york');
      expect(searchMockLocationPresets('bangalore').first.id, 'bengaluru');
      expect(searchMockLocationPresets('not-a-real-city'), isEmpty);
      expect(searchMockLocationPresets('').length, kMockLocationPresets.length);
    });

    test('nearest bundled city gives custom coordinates a consistent zone', () {
      expect(nearestMockLocationPreset(25.27, 55.30).id, 'dubai');
      expect(nearestMockLocationPreset(51.50, -0.12).timezone, 'Europe/London');
      expect(nearestMockLocationPreset(-33.87, 151.21).id, 'sydney');
      // Across the antimeridian, Suva is still found.
      expect(nearestMockLocationPreset(-18.14, -178.44).id, 'suva');
    });
  });

  group('page script', () {
    test('block-all with motion off injects nothing', () {
      expect(const LocationPrivacyConfig().scriptFor(), '');
    });

    test(
      'mock mode overrides the geolocation methods and the permission query',
      () {
        final js = const LocationPrivacyConfig(
          mode: LocationMode.mock,
          latitude: 35.6762,
          longitude: 139.6503,
        ).scriptFor();
        expect(js, contains('Navigator.prototype'));
        expect(js, contains('getCurrentPosition'));
        expect(js, contains('watchPosition'));
        expect(js, contains('clearWatch'));
        expect(js, contains("name === 'geolocation'"));
        expect(js, contains('var LAT = 35.6762'));
        expect(js, contains('LON = 139.6503'));
      },
    );

    test('timezone matching is on only when asked for', () {
      const on = LocationPrivacyConfig(
        mode: LocationMode.mock,
        timezone: 'Asia/Tokyo',
        timezoneMatch: true,
      );
      expect(on.scriptFor(), contains('Intl.DateTimeFormat'));
      expect(on.scriptFor(), contains('"Asia/Tokyo"'));
      const off = LocationPrivacyConfig(
        mode: LocationMode.mock,
        timezone: 'Asia/Tokyo',
        timezoneMatch: false,
      );
      expect(off.scriptFor(), isNot(contains('Intl.DateTimeFormat')));
      expect(off.scriptFor(), contains('var TZ = ""'));
    });

    test('an unsafe time zone is never written into the script', () {
      const bad = LocationPrivacyConfig(
        mode: LocationMode.mock,
        timezone: "Europe/Zurich'); alert(1);//",
        timezoneMatch: true,
      );
      final js = bad.scriptFor();
      expect(js, isNot(contains('alert(1)')));
      expect(js, contains('var TZ = ""'));
    });

    test('jitter and coordinates are clamped inside the script', () {
      const c = LocationPrivacyConfig(
        mode: LocationMode.mock,
        latitude: 200,
        longitude: 10,
        jitterKm: 50,
      );
      final js = c.scriptFor();
      expect(js, contains('var LAT = 90.0'));
      expect(js, contains('JITTER_KM = 5.0'));
    });

    test('motion blocking only drops the sensor listeners', () {
      const c = LocationPrivacyConfig(blockMotion: true);
      final js = c.scriptFor();
      expect(js, contains('devicemotion'));
      expect(js, contains('deviceorientation'));
      expect(js, contains('requestPermission'));
      expect(js, isNot(contains('getCurrentPosition')));
    });

    test('config reads the settings', () {
      final c = LocationPrivacyConfig.fromSettings(
        const SettingsState().copyWith(
          locationMode: LocationMode.mock,
          blockMotionSensors: true,
          mockJitterKm: 2,
        ),
      );
      expect(c.spoofsLocation, isTrue);
      expect(c.blockMotion, isTrue);
      expect(c.jitterKm, 2);
    });
  });

  group('wiring', () {
    test('native refuses geolocation unless the mode is Ask Every Time', () {
      final src = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(
        src,
        contains(
          'key == "location" && OxideNativeFlags.locationMode != "askEveryTime"',
        ),
      );
    });

    test('the location mode is sent to native', () {
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(shell, contains("'locationMode': next.locationMode.name"));
      final main = File(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      ).readAsStringSync();
      expect(main, contains('call.argument<String>("locationMode")'));
    });

    test(
      'the mock script runs before the Tor timezone, so Tor UTC still wins',
      () {
        final wm = File('lib/services/webview_manager.dart').readAsStringSync();
        final loc = wm.indexOf('locationPrivacy.scriptFor()');
        final tor = wm.indexOf('AntiFingerprintConfig.torTimezoneScript()');
        expect(loc, greaterThan(0));
        expect(tor, greaterThan(loc));
      },
    );

    test('no code path still uses TorActivation.disabled', () {
      for (final f in [
        'lib/screens/browser_shell.dart',
        'lib/screens/browser_screen.dart',
        'lib/screens/settings_screen.dart',
      ]) {
        expect(
          File(f).readAsStringSync().contains('TorActivation.disabled'),
          isFalse,
          reason: f,
        );
      }
    });

    test('Privacy & Security shows the HTTPS pill, Tor Routing Mode and Auto-Clear', () {
      final src = File('lib/screens/settings_screen.dart').readAsStringSync();
      expect(src, contains('OxideSegmentedPill<HttpsMode>'));
      expect(src, contains("'Tor Routing Mode'"));
      expect(src, contains("'Auto-Clear Data on Exit'"));
      expect(src, contains("'Block Motion & Orientation Sensors'"));
      expect(src, isNot(contains("'Activation Mode'")));
    });
  });
}
