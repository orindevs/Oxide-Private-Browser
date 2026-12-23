import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/translate_language.dart';
import 'package:oxide_browser/widgets/translate_offer_bar.dart';

void main() {
  test('Google Translate is on by default; stored choice wins', () {
    // Fresh install (no stored settings): ON (owner decision 21 Dec 2026).
    const s = SettingsState();
    expect(s.googleTranslateEnabled, isTrue);
    expect(s.translateTargetLanguage, isEmpty);
    expect(
      s.copyWith(googleTranslateEnabled: false).googleTranslateEnabled,
      isFalse,
    );
    // Existing installs: a stored value always beats the new default, so
    // an explicit opt-out stays off. (A pre-change stored `false` cannot
    // be told apart from never toggling — the whole settings JSON is
    // persisted on any change — so it is kept off, not force-enabled.)
    expect(
      settingsStateFromJson({
        'googleTranslateEnabled': false,
      }, s).googleTranslateEnabled,
      isFalse,
    );
    expect(
      settingsStateFromJson({
        'googleTranslateEnabled': true,
      }, s).googleTranslateEnabled,
      isTrue,
    );
    // Payload with no stored key (e.g. from before the feature): default.
    expect(settingsStateFromJson({}, s).googleTranslateEnabled, isTrue);
    // Round trip preserves an opt-out.
    final off = s.copyWith(googleTranslateEnabled: false);
    expect(
      settingsStateFromJson(off.toJson(), s).googleTranslateEnabled,
      isFalse,
    );
    expect(
      s.copyWith(translateTargetLanguage: 'ur').translateTargetLanguage,
      'ur',
    );
  });

  test(
    'preferred target: saved choice, then device language, then English',
    () {
      expect(
        preferredTranslateLanguage(
          preferred: 'ur-PK',
          deviceLocales: const ['en-GB', 'ar-AE'],
        ),
        'ur',
      );
      expect(
        preferredTranslateLanguage(
          preferred: '',
          deviceLocales: const ['ar-AE', 'en-GB'],
        ),
        'ar',
      );
      expect(
        preferredTranslateLanguage(preferred: 'und', deviceLocales: const []),
        'en',
      );
      expect(normalizeTranslateLanguage('zh_TW'), 'zh-Hant');
      expect(normalizeTranslateLanguage('fil-PH'), 'tl');
      expect(normalizeTranslateLanguage('no-NO'), 'nb');
      expect(sameTranslateLanguage('es-MX', 'es'), isTrue);
      expect(translateLanguageName('ur'), 'Urdu');
    },
  );

  test('offer bar only for confident foreign standard pages', () {
    bool offer({
      bool enabled = true,
      bool isPrivate = false,
      bool isWebPage = true,
      bool alreadyTranslated = false,
      bool dismissed = false,
      String pageLanguage = 'es',
      String targetLanguage = 'en',
      double confidence = 0.9,
    }) => shouldOfferGoogleTranslation(
      enabled: enabled,
      isPrivate: isPrivate,
      isWebPage: isWebPage,
      alreadyTranslated: alreadyTranslated,
      dismissed: dismissed,
      pageLanguage: pageLanguage,
      targetLanguage: targetLanguage,
      confidence: confidence,
    );
    expect(offer(), isTrue);
    expect(offer(enabled: false), isFalse);
    expect(offer(isPrivate: true), isFalse);
    expect(offer(isWebPage: false), isFalse);
    expect(offer(alreadyTranslated: true), isFalse);
    expect(offer(dismissed: true), isFalse);
    expect(offer(pageLanguage: 'en-US'), isFalse);
    expect(offer(confidence: 0.2), isFalse);
  });

  test('menu is one tap when Google is on; no language selection', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(src, contains('settings.googleTranslateEnabled'));
    expect(src, contains('!(tab.isPrivate as bool)'));
    expect(src, contains('_runGoogleTranslation('));
    expect(src, contains("from: 'auto'"));
    expect(src, contains("engine: 'google'"));
    expect(src, contains('_restoreTranslatedPage(tab as TabModel)'));
    expect(src, contains('TranslateOfferBar('));
    expect(src, contains('detectPageLanguage'));
    expect(src, isNot(contains("'google:auto>")));
  });

  test('privacy copy and preferred-language setting are in Settings', () {
    final src = File('lib/screens/translation_settings_screen.dart')
        .readAsStringSync();
    expect(src, contains('Send page text to Google?'));
    expect(src, contains('which can see it and your IP'));
    expect(src, contains('Never offered in private or Tor'));
    // Default-ON copy: the warning is visible without toggling, and
    // Bergamot is presented as the private choice.
    expect(src, contains('On by default'));
    expect(src, contains('Privacy warning: page'));
    expect(src, contains('private choice'));
    expect(src, isNot(contains('Off by default')));
    expect(src, contains('Translate into'));
    expect(src, contains('Device language'));
    expect(src, contains('setTranslateTargetLanguage'));
  });

  test('local detection plumbing returns language only', () {
    final js = File('android/app/src/main/assets/oxide_translate/background.js')
        .readAsStringSync();
    expect(js, contains('function detectLanguage'));
    expect(js, contains('msg.type === "detect"'));
    expect(js, contains('type: "detected"'));
    expect(js, contains('sampled text never leaves the extension'));
    final native = File(
      'android/app/src/main/kotlin/org/oxide/browser/TranslateExtension.kt',
    ).readAsStringSync();
    expect(native, contains('fun detect('));
    expect(native, contains('"detected"'));
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge, contains('"detectPageLanguage"'));
  });

  test('Bergamot progress indicator still shown while translating', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(src, contains('Translating…'));
    expect(src, contains('LinearProgressIndicator'));
    expect(src, contains('barrierDismissible: false'));
  });

  testWidgets('offer bar translates, dismisses, and shows original', (
    tester,
  ) async {
    var translated = 0;
    var restored = 0;
    var dismissed = 0;
    Widget bar({required bool isTranslated}) => MaterialApp(
      home: Scaffold(
        body: TranslateOfferBar(
          sourceLanguageName: 'Spanish',
          targetLanguageName: 'English',
          translated: isTranslated,
          onTranslate: () => translated++,
          onShowOriginal: () => restored++,
          onDismiss: () => dismissed++,
        ),
      ),
    );
    await tester.pumpWidget(bar(isTranslated: false));
    expect(find.text('Translate this page?'), findsOneWidget);
    expect(find.text('Spanish → English · Google Translate'), findsOneWidget);
    await tester.tap(find.text('Translate'));
    expect(translated, 1);
    await tester.tap(find.byTooltip('Not now'));
    expect(dismissed, 1);
    await tester.pumpWidget(bar(isTranslated: true));
    expect(find.text('Translated from Spanish'), findsOneWidget);
    await tester.tap(find.text('Show original'));
    expect(restored, 1);
  });
}
