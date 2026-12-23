// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/anti_fingerprint.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/batch_b_logic.dart';
import 'package:oxide_browser/services/identity_shield.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Identity Shield presets', () {
    test('balanced mocks device details, keeps language and time', () {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setIdentityPreset(IdentityPreset.maximum);
      n.setIdentityPreset(IdentityPreset.balanced);
      final s = c.read(settingsProvider);
      expect(s.identityPreset, 'balanced');
      expect(s.antiFingerprinting, isTrue);
      expect(s.fpDeviceModel, isTrue);
      expect(s.fpScreen, isTrue);
      expect(s.fpBattery, isTrue);
      expect(s.fpHideExtensions, isTrue);
      expect(s.fpLanguage, isFalse);
      expect(s.fpTimezoneUtc, isFalse);
      expect(s.fingerprintStrict, isFalse);
      expect(s.blockMotionSensors, isFalse);
    });

    test('maximum mocks everything, custom leaves switches alone', () {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setIdentityPreset(IdentityPreset.maximum);
      var s = c.read(settingsProvider);
      expect(s.fpLanguage, isTrue);
      expect(s.fpTimezoneUtc, isTrue);
      expect(s.fpMediaDevices, isTrue);
      expect(s.fpSpeechVoices, isTrue);
      expect(s.blockMotionSensors, isTrue);
      n.setIdentityPreset(IdentityPreset.custom);
      s = c.read(settingsProvider);
      expect(s.identityPreset, 'custom');
      expect(s.fpLanguage, isTrue, reason: 'custom keeps the switches');
      n.setFpBattery(false);
      expect(c.read(settingsProvider).identityPreset, 'custom');
    });

    test('changing one switch makes the preset custom', () {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setIdentityPreset(IdentityPreset.balanced);
      n.setFpCanvasNoise(false);
      expect(c.read(settingsProvider).identityPreset, 'custom');
    });

    test('preset never changes the fake-location choice', () {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setLocationMode(LocationMode.mock);
      n.setIdentityPreset(IdentityPreset.maximum);
      expect(c.read(settingsProvider).locationMode, LocationMode.mock);
      n.setIdentityPreset(IdentityPreset.balanced);
      expect(c.read(settingsProvider).locationMode, LocationMode.mock);
    });
  });

  group('device identity', () {
    test('firefox identity hides the model, chrome identity names it', () {
      final device = identityDeviceById('galaxy_s24');
      final firefox = device.firefoxUserAgent(kIdentityGeckoVersion);
      expect(firefox, contains('Android 14'));
      expect(firefox, isNot(contains('SM-S921B')));
      expect(firefox, isNot(contains('Galaxy')));
      final chrome = device.chromeUserAgent(kIdentityChromeVersion);
      expect(chrome, contains('SM-S921B'));
    });

    test('every device preset is internally consistent', () {
      for (final d in kIdentityDevices) {
        expect(d.screenWidth, inInclusiveRange(320, 500), reason: d.id);
        expect(d.screenHeight, greaterThan(d.screenWidth), reason: d.id);
        expect(d.devicePixelRatio, inInclusiveRange(1.5, 4.0), reason: d.id);
        expect(d.cores, greaterThan(0), reason: d.id);
        expect(d.webglRenderer, contains('ANGLE'), reason: d.id);
        expect(d.webglRenderer, isNot(contains('Intel')), reason: d.id);
      }
      expect(kIdentityDevices.length, greaterThanOrEqualTo(8));
    });

    test('languages cover the common choices with english fallback', () {
      expect(kIdentityLanguages.length, greaterThanOrEqualTo(40));
      expect(identityLanguageByCode('ur-PK').languages.first, 'ur-PK');
      expect(identityLanguageByCode('ur-PK').languages, contains('en'));
      expect(identityLanguageByCode('nope').code, 'en-US');
    });
  });

  group('page script', () {
    AntiFingerprintConfig config(SettingsState s) =>
        AntiFingerprintConfig.fromSettings(s);

    test('balanced script mocks phone, screen, battery, extensions', () {
      final script = config(const SettingsState()).scriptFor(onion: false);
      expect(script, contains('Mali-G715'), reason: 'Pixel 8 graphics');
      expect(script, isNot(contains('Intel')));
      expect(
        script,
        isNot(contains('ANGLE (')),
        reason: 'Firefox identity uses bare graphics names',
      );
      expect(script, isNot(contains('Google Inc.')));
      expect(script, contains('delete Navigator.prototype.deviceMemory'));
      expect(script, contains('delete Navigator.prototype.userAgentData'));
      expect(script, contains('delete Navigator.prototype.getBattery'));
      expect(
        script,
        isNot(contains('__oxide')),
        reason: 'no guessable Oxide markers on window',
      );
      expect(script, contains('getBattery'));
      expect(script, contains('moz-extension'));
      expect(script, contains('devicePixelRatio'));
      expect(script, contains('412'));
      expect(script, isNot(contains('navigator, \'language\'')));
      expect(script, isNot(contains('getTimezoneOffset')));
    });

    test('maximum script adds language, voices and device list', () {
      final s = const SettingsState().copyWith(
        identityPreset: 'maximum',
        fpLanguage: true,
        identityLanguage: 'ar-AE',
        fpMediaDevices: true,
        fpSpeechVoices: true,
        fpTimezoneUtc: true,
      );
      final script = config(s).scriptFor(onion: false);
      expect(script, contains('ar-AE'));
      expect(script, contains('enumerateDevices'));
      expect(script, contains('getVoices'));
      expect(script, contains('getTimezoneOffset'));
    });

    test('custom screen wins over the device preset', () {
      final s = const SettingsState().copyWith(
        identityScreenWidth: 360,
        identityScreenHeight: 800,
        identityScreenDpr: 3.0,
      );
      final c = config(s);
      expect(c.resolvedScreenWidth, 360);
      expect(c.resolvedScreenHeight, 800);
      expect(c.resolvedScreenDpr, 3.0);
      expect(c.scriptFor(onion: false), contains('var W = 360, H = 800'));
    });

    test('cookies, network and mouse are never mocked', () {
      final s = const SettingsState().copyWith(
        fpLanguage: true,
        fpMediaDevices: true,
        fpSpeechVoices: true,
        fpTimezoneUtc: true,
      );
      final script = config(s).scriptFor(onion: false);
      expect(script, isNot(contains('cookieEnabled')));
      expect(script, isNot(contains('document.cookie')));
      expect(script, isNot(contains('connection')));
      expect(script, isNot(contains('mousemove')));
      expect(script, isNot(contains('pointermove')));
    });

    test('generated script parses as JavaScript', () async {
      final s = const SettingsState().copyWith(
        fpLanguage: true,
        fpMediaDevices: true,
        fpSpeechVoices: true,
        fpTimezoneUtc: true,
        identityUaStyle: 'chrome',
      );
      final script = config(s).scriptFor(onion: true);
      final file = File(
        '${Directory.systemTemp.path}/oxide_identity_script_test.js',
      );
      await file.writeAsString(script);
      final result = await Process.run('node', ['--check', file.path]);
      if (result.exitCode != 0 && '${result.stderr}'.contains('No such file')) {
        markTestSkipped('node is not available');
        return;
      }
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });

    test('native identity is null when the shield is off', () {
      final off = config(
        const SettingsState().copyWith(antiFingerprinting: false),
      );
      expect(off.userAgentOverride, isNull);
      expect(off.nativeLocales, isNull);
      final on = config(const SettingsState().copyWith(fpLanguage: true));
      expect(on.userAgentOverride, contains('Firefox/'));
      expect(on.nativeLocales, ['en-US', 'en']);
    });
  });

  group('settings storage', () {
    test('identity fields round-trip through JSON', () {
      final s = const SettingsState().copyWith(
        identityPreset: 'maximum',
        identityDeviceId: 'galaxy_a54',
        identityUaStyle: 'chrome',
        identityScreenWidth: 360,
        identityScreenHeight: 780,
        identityScreenDpr: 2.8125,
        identityLanguage: 'ur-PK',
        fpLanguage: true,
      );
      final back = settingsStateFromJson(s.toJson(), const SettingsState());
      expect(back.identityPreset, 'maximum');
      expect(back.identityDeviceId, 'galaxy_a54');
      expect(back.identityUaStyle, 'chrome');
      expect(back.identityScreenWidth, 360);
      expect(back.identityScreenDpr, 2.8125);
      expect(back.identityLanguage, 'ur-PK');
      expect(back.fpLanguage, isTrue);
    });

    test('backup keeps valid identity values, drops invalid ones', () {
      final out = BackupService.sanitiseSettings({
        'identityPreset': 'maximum',
        'identityDeviceId': 'pixel_7',
        'identityLanguage': 'ar-AE',
        'identityScreenWidth': 99999,
        'fpBattery': true,
      });
      expect(out['identityPreset'], 'maximum');
      expect(out['identityDeviceId'], 'pixel_7');
      expect(out['identityLanguage'], 'ar-AE');
      expect(out['identityScreenWidth'], 4000);
      expect(out['fpBattery'], isTrue);
      final bad = BackupService.sanitiseSettings({
        'identityPreset': 'everything',
        'identityDeviceId': 'iphone_99',
        'identityLanguage': 'xx-YY',
      });
      expect(bad, isEmpty);
    });
  });

  group('self-test evaluation', () {
    test('mocked values judge protected, real values exposed', () {
      final device = identityDeviceById('pixel_8');
      final results = evaluateFingerprintProbe(
        {
          'canvasHash': 'abcd1234',
          'canvasHashRepeat': 'abcd1234',
          'webglRenderer': device.firefoxWebglRenderer,
          'webglVendor': device.firefoxWebglVendor,
          'hardwareConcurrency': '8',
          'deviceMemory': '',
          'fonts': 'hidden (non-standard fonts unavailable)',
          'timezone': 'UTC',
          'userAgent': device.firefoxUserAgent(kIdentityGeckoVersion),
          'screen': '412×915 @2.625x',
          'languages': 'en-US, en',
          'battery': '',
          'extensionResources': '0',
          'platform': 'Linux armv8l',
          'plugins': '0',
          'mediaDevices': 'audioinput, videoinput, audiooutput',
          'voices': '1',
        },
        master: true,
        canvas: true,
        webgl: true,
        fonts: true,
        hardware: true,
        timezoneUtc: true,
        deviceModel: true,
        expectedUserAgent: device.firefoxUserAgent(kIdentityGeckoVersion),
        expectedRenderer: device.firefoxWebglRenderer,
        expectedVendor: device.firefoxWebglVendor,
        expectedCores: 8,
        expectedMemoryGb: 8,
        screen: true,
        expectedScreen: '412×915 @2.625x',
        language: true,
        expectedLanguage: 'en-US',
        battery: true,
        hideExtensions: true,
        navigatorDetails: true,
        mediaDevices: true,
        speechVoices: true,
      );
      final judged = results.where((r) => r.verdict != FpVerdict.info);
      expect(judged, isNotEmpty);
      expect(
        judged.every((r) => r.verdict == FpVerdict.protected),
        isTrue,
        reason: judged
            .where((r) => r.verdict != FpVerdict.protected)
            .map((r) => '${r.name}: ${r.value}')
            .join('; '),
      );
    });
  });
}
