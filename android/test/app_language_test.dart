// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/app_language_app.dart';
import 'package:oxide_browser/services/app_language_dialogs.dart';
import 'package:oxide_browser/services/app_language_extra.dart';
import 'package:oxide_browser/services/app_language_more.dart';
import 'package:oxide_browser/services/app_language_settings.dart';

void main() {
  tearDown(() => AppStrings.current = AppLanguage.english);

  test('five languages translate core strings, Arabic is RTL', () {
    final expected = {
      AppLanguage.spanish: 'Ajustes',
      AppLanguage.arabic: 'الإعدادات',
      AppLanguage.french: 'Paramètres',
      AppLanguage.german: 'Einstellungen',
      AppLanguage.hindi: 'सेटिंग्स',
    };
    expected.forEach((lang, settings) {
      AppStrings.current = lang;
      expect('Settings'.tr, settings);
      expect('Appearance & Themes'.tr, isNot('Appearance & Themes'));
      expect('App language'.tr, isNot('App language'));
    });
    expect(AppLanguage.arabic.isRtl, isTrue);
    expect(AppLanguage.arabic.direction, TextDirection.rtl);
    for (final l in AppLanguage.values.where(
        (l) => l != AppLanguage.arabic && l != AppLanguage.urdu)) {
      expect(l.direction, TextDirection.ltr);
    }
  });

  test('untranslated strings fall back to English, never blank', () {
    AppStrings.current = AppLanguage.arabic;
    expect('Some deep untranslated string'.tr,
        'Some deep untranslated string');
  });

  test('settings dictionary is complete for all five languages', () {
    expect(oxideSettingsStrings.length, greaterThan(1300));
    for (final e in oxideSettingsStrings.entries) {
      expect(e.value.length, 5, reason: e.key);
      for (final v in e.value) {
        expect(v.trim(), isNotEmpty, reason: e.key);
      }
    }
    // Deep settings/dialog strings translate in every language.
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      expect('Clear browsing data'.tr, isNot('Clear browsing data'));
      expect('Add login'.tr, isNot('Add login'));
    }
  });

  test('app-surface dictionary is complete for all five languages', () {
    expect(oxideAppStrings.length, greaterThan(1000));
    for (final e in oxideAppStrings.entries) {
      expect(e.value.length, 5, reason: e.key);
      for (final v in e.value) {
        expect(v.trim(), isNotEmpty, reason: e.key);
      }
    }
    // Non-Settings surfaces translate in every language.
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      expect('Bookmark saved.'.tr, isNot('Bookmark saved.'));
      expect('Archived tabs'.tr, isNot('Archived tabs'));
      expect('Back online. Reloading…'.tr,
          isNot('Back online. Reloading…'));
    }
  });

  test('extra dictionary complete for pt/it/ja/ko/zh', () {
    expect(oxideExtraStrings.length, greaterThan(2400));
    for (final e in oxideExtraStrings.entries) {
      expect(e.value.length, 5, reason: e.key);
      for (final v in e.value) {
        expect(v.trim(), isNotEmpty, reason: e.key);
      }
    }
    final expected = {
      AppLanguage.portuguese: 'Configurações',
      AppLanguage.italian: 'Impostazioni',
      AppLanguage.japanese: '設定',
      AppLanguage.korean: '설정',
      AppLanguage.chinese: '设置',
    };
    expected.forEach((lang, settings) {
      AppStrings.current = lang;
      expect('Settings'.tr, settings);
      expect('Clear browsing data'.tr, isNot('Clear browsing data'));
      expect('Bookmark saved.'.tr, isNot('Bookmark saved.'));
      expect(lang.direction, TextDirection.ltr);
    });
    expect(AppLanguage.values.length, 16);
  });

  test('dialog dictionary complete for all ten languages + templates', () {
    expect(oxideDialogStrings.length, greaterThan(400));
    for (final e in oxideDialogStrings.entries) {
      expect(e.value.length, 10, reason: e.key);
      for (final v in e.value) {
        expect(v.trim(), isNotEmpty, reason: e.key);
      }
      // Placeholders survive translation.
      for (final ph in RegExp(r'\{\d+\}').allMatches(e.key)) {
        for (final v in e.value) {
          expect(v, contains(ph.group(0)), reason: '${e.key} -> $v');
        }
      }
    }
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      expect('Clear "{0}"?'.trf(['Work']), contains('Work'));
      expect('Clear "{0}"?'.trf(['Work']), isNot('Clear "Work"?'));
      expect('Delete {0}?'.trf(['Personal']), contains('Personal'));
    }
  });

  test('more dictionary complete for ru/tr/id/ur/bn incl dialogs', () {
    expect(oxideMoreStrings.length, greaterThan(2800));
    for (final e in oxideMoreStrings.entries) {
      expect(e.value.length, 5, reason: e.key);
      for (final v in e.value) {
        expect(v.trim(), isNotEmpty, reason: e.key);
      }
      for (final ph in RegExp(r'\{\d+\}').allMatches(e.key)) {
        for (final v in e.value) {
          expect(v, contains(ph.group(0)), reason: '${e.key} -> $v');
        }
      }
    }
    final expected = {
      AppLanguage.russian: 'Настройки',
      AppLanguage.turkish: 'Ayarlar',
      AppLanguage.indonesian: 'Pengaturan',
      AppLanguage.urdu: 'ترتیبات',
      AppLanguage.bengali: 'সেটিংস',
    };
    expected.forEach((lang, settings) {
      AppStrings.current = lang;
      expect('Settings'.tr, settings);
      expect('Clear browsing data'.tr, isNot('Clear browsing data'));
      expect('Bookmark saved.'.tr, isNot('Bookmark saved.'));
      expect('Clear "{0}"?'.trf(['Work']), contains('Work'));
      expect('Clear "{0}"?'.trf(['Work']), isNot('Clear "Work"?'));
    });
    expect(AppLanguage.urdu.isRtl, isTrue);
    expect(AppLanguage.urdu.direction, TextDirection.rtl);
    for (final l in [
      AppLanguage.russian,
      AppLanguage.turkish,
      AppLanguage.indonesian,
      AppLanguage.bengali,
    ]) {
      expect(l.direction, TextDirection.ltr);
    }
  });

  test('language persists in settings JSON and defaults to English', () {
    const s = SettingsState(appLanguage: AppLanguage.urdu);
    final back = settingsStateFromJson(s.toJson(), const SettingsState());
    expect(back.appLanguage, AppLanguage.urdu);
    final legacy = settingsStateFromJson({}, const SettingsState());
    expect(legacy.appLanguage, AppLanguage.english);
  });

  test('25 Dec audit strings translate in all 15 languages', () {
    // Strings that previously had no dictionary entry at all (English
    // fallback everywhere), the \u00B7 dock subtitles whose ru..bn keys
    // were spelled with a literal backslash, and the settings-search
    // keywords left orphaned by the Brave Search removal.
    const probes = [
      'Import logins?',
      'Open copied link?',
      'Tor is on. Turn it off to download a language pack.',
      'Weather is not fetched in private or Tor sessions.',
      'Floating \u00B7 Hides on scroll',
      'Edge-to-edge \u00B7 Zero overlap',
      'Drag to rearrange',
      'Shows drag handles on Home sections',
      'Hides paywall overlays on the page. Reader Mode extracts the article already loaded; neither unlocks content the site has not loaded.',
      'STEP {0} OF {1}',
      '{0} app icon',
      'Address bar: bottom',
      'Page text: {0}%',
    ];
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      for (final probe in probes) {
        expect(probe.tr, isNot(probe), reason: '$lang: $probe');
      }
      // Keyword string resolves (French legitimately equals English).
      expect(
        'DuckDuckGo Startpage Qwant Mojeek Ecosia Google Kagi SearXNG Wikipedia suggestions bangs'
            .tr,
        isNot(contains('Brave')),
      );
      expect('STEP {0} OF {1}'.trf([2, 4]), contains('2'));
      expect('STEP {0} OF {1}'.trf([2, 4]), contains('4'));
    }
    // No dangling Brave Search keyword key remains in any dictionary.
    for (final dict in [
      oxideSettingsStrings,
      oxideAppStrings,
      oxideExtraStrings,
      oxideMoreStrings,
      oxideDialogStrings,
    ]) {
      expect(
        dict.keys.where((k) => k.contains('DuckDuckGo Brave')),
        isEmpty,
      );
    }
  });
}
