// adblock-rust integration: richer filter-list catalog (uBlock Origin core
// + Brave lists), daily auto-update and uBlock stand-down settings.
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/filter_lists.dart';

void main() {
  group('catalog integrity', () {
    test('file names are unique and native-safe', () {
      final files = kBuiltInFilterLists.map((b) => b.file).toList();
      expect(files.toSet().length, files.length);
      final nameRe = RegExp(r'^[a-z0-9_]{1,80}\.txt$');
      for (final f in files) {
        expect(nameRe.hasMatch(f), isTrue, reason: f);
      }
    });

    test('every catalog URL is https and unique', () {
      final urls = kBuiltInFilterLists.map((b) => b.url).toList();
      expect(urls.toSet().length, urls.length);
      for (final u in urls) {
        expect(u.startsWith('https://'), isTrue, reason: u);
      }
    });

    test('regional files do not collide with built-ins', () {
      final builtIn = kBuiltInFilterLists.map((b) => b.file).toSet();
      for (final r in kRegionalFilterLists) {
        expect(builtIn.contains(r.file), isFalse, reason: r.file);
      }
    });
  });

  group('core lists (uBlock Origin + Brave)', () {
    test('uBO core and Brave lists are present with licences', () {
      expect(
        kCoreFilterListIds,
        containsAll([
          'ubo_filters',
          'ubo_privacy',
          'ubo_quick_fixes',
          'ubo_unbreak',
          'brave_unbreak',
          'brave_specific',
          'brave_social',
          'brave_android_specific',
          'brave_firstparty',
        ]),
      );
      for (final id in kCoreFilterListIds) {
        expect(coreFilterListById(id).license, isNotEmpty, reason: id);
      }
      expect(coreFilterListById('ubo_unbreak').license, 'GPL-3.0');
      expect(coreFilterListById('brave_unbreak').license, 'MPL-2.0');
    });

    test('brave-unbreak uses the repo-root file, not the stub', () {
      expect(
        coreFilterListById('brave_unbreak').url,
        'https://raw.githubusercontent.com/brave/adblock-lists/master/brave-unbreak.txt',
      );
    });

    test(
      'ubo_filters covers the !#include files adblock-rust cannot resolve',
      () {
        final files = kCoreFilterLists
            .where((b) => b.id == 'ubo_filters')
            .map((b) => b.file)
            .toSet();
        expect(
          files,
          containsAll([
            'ubo_filters.txt',
            'ubo_filters_general.txt',
            'ubo_filters_2020.txt',
            'ubo_filters_2026.txt',
          ]),
        );
      },
    );

    test('defaults: unbreak and quick-fixes on, whole core set on', () {
      const s = SettingsState();
      expect(coreFilterIds(s), containsAll(['ubo_unbreak', 'ubo_quick_fixes']));
      expect(coreFilterIds(s).toSet(), kDefaultCoreFilterListIds.toSet());
      // The settings-model default string mirrors the catalog defaults.
      expect(
        s.coreFilterLists.split(',').toSet(),
        kDefaultCoreFilterListIds.toSet(),
      );
    });

    test(
      'enabled files and download items include the core set by default',
      () {
        const s = SettingsState();
        final files = enabledFilterFiles(s);
        expect(
          files,
          containsAll([
            'easylist.txt',
            'easyprivacy.txt',
            'ubo_filters.txt',
            'ubo_privacy.txt',
            'ubo_quick_fixes.txt',
            'ubo_unbreak.txt',
            'ubo_badware.txt',
            'brave_unbreak.txt',
            'brave_firstparty.txt',
            'phishing_domains.txt',
          ]),
        );
        // Peter Lowe stays off by default (non-commercial licence).
        expect(files, isNot(contains('peter_lowe.txt')));
        final items = filterDownloadItems(s);
        expect(items.map((i) => i['file']).toSet(), files.toSet());
      },
    );

    test('turning a core list off removes all of its files', () {
      final s = const SettingsState().copyWith(
        coreFilterLists: kDefaultCoreFilterListIds
            .where((id) => id != 'ubo_filters')
            .join(','),
      );
      final files = enabledFilterFiles(s);
      expect(files, isNot(contains('ubo_filters.txt')));
      expect(files, isNot(contains('ubo_filters_general.txt')));
      expect(files, contains('ubo_unbreak.txt'));
    });

    test('unknown core ids are dropped, empty means all off', () {
      expect(
        coreFilterIds(
          const SettingsState().copyWith(coreFilterLists: 'ubo_unbreak,nope'),
        ),
        ['ubo_unbreak'],
      );
      expect(
        coreFilterIds(const SettingsState().copyWith(coreFilterLists: '')),
        isEmpty,
      );
    });
  });

  group('daily update + stand-down settings', () {
    test('defaults are on', () {
      const s = SettingsState();
      expect(s.filterAutoUpdate, isTrue);
      expect(s.shieldStandDownWithUblock, isTrue);
    });

    test('new settings survive a JSON round trip', () {
      final s = const SettingsState().copyWith(
        coreFilterLists: 'ubo_unbreak,brave_unbreak',
        filterAutoUpdate: false,
        shieldStandDownWithUblock: false,
      );
      final restored = settingsStateFromJson(s.toJson(), const SettingsState());
      expect(restored.coreFilterLists, 'ubo_unbreak,brave_unbreak');
      expect(restored.filterAutoUpdate, isFalse);
      expect(restored.shieldStandDownWithUblock, isFalse);
    });

    test('missing keys fall back to defaults (upgrade path)', () {
      final restored = settingsStateFromJson(const {}, const SettingsState());
      expect(restored.filterAutoUpdate, isTrue);
      expect(restored.shieldStandDownWithUblock, isTrue);
      expect(
        coreFilterIds(restored).toSet(),
        kDefaultCoreFilterListIds.toSet(),
      );
    });
  });
}
