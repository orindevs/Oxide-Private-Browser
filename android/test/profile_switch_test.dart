// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/download_starter.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/profile_switch_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('oxide/platform');
  const geckoChannel = MethodChannel('org.oxide.browser/gecko');
  final nativeCalls = <MethodCall>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Profiles.debugResetCache();
    nativeCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          nativeCalls.add(call);
          return <String, dynamic>{'ok': true};
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(geckoChannel, (call) async {
          nativeCalls.add(call);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(geckoChannel, null);
  });

  test(
    'session, groups, downloads, shield and settings are namespaced',
    () async {
      final work = await Profiles.create('Work');
      expect(work, isNotNull);

      // Default profile data under the original keys.
      await DataStore.saveSessionTabs([
        {'url': 'https://default.example/', 'title': 'Default', 'active': true},
      ], burnOnExit: false);
      await DataStore.saveTabGroups([
        {'id': 'g1', 'name': 'Default group', 'color': 1, 'saved': []},
      ]);
      await DataStore.saveDownloadLibrary([
        {'fileName': 'a.pdf', 'savedUri': 'content://a'},
      ]);
      await DataStore.saveSiteShieldOff({'default.example'});

      await Profiles.switchTo(work!.id);
      expect((await DataStore.sessionTabs()).tabs, isEmpty);
      expect(await DataStore.tabGroups(), isEmpty);
      expect(await DataStore.downloadLibrary(), isEmpty);
      expect(await DataStore.siteShieldOff(), isEmpty);

      await DataStore.saveSessionTabs([
        {'url': 'https://work.example/', 'title': 'Work', 'active': true},
      ], burnOnExit: false);
      await DataStore.saveSiteShieldOff({'work.example'});

      await Profiles.switchTo(Profiles.defaultId);
      final back = await DataStore.sessionTabs();
      expect(back.tabs.single['url'], 'https://default.example/');
      expect(await DataStore.siteShieldOff(), {'default.example'});
      expect((await DataStore.downloadLibrary()).length, 1);

      // Delete wipes the whole namespace, new keys included.
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.containsKey(
          Profiles.keyFor('session_tabs_v1', profileId: work.id),
        ),
        isTrue,
      );
      expect(await Profiles.delete(work.id), isTrue);
      for (final base in Profiles.namespacedBaseKeys) {
        expect(
          prefs.containsKey(Profiles.keyFor(base, profileId: work.id)),
          isFalse,
          reason: base,
        );
      }
    },
  );

  test('switch swaps tabs/settings and back, private tabs stay', () async {
    final work = await Profiles.create('Work');
    settingsReady.value = false;
    final container = ProviderContainer();
    addTearDown(container.dispose);

    // Let startup loads settle, then give the default profile a tab,
    // a group and a distinctive setting.
    container.read(settingsProvider);
    for (var i = 0; i < 200 && !settingsReady.value; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(settingsReady.value, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final browser = container.read(browserProvider.notifier);
    final settings = container.read(settingsProvider.notifier);
    browser.createTab(kind: TabKind.standard, url: 'https://default.example/');
    final privateId = browser.createTab(kind: TabKind.privateTab);
    browser.createGroup('Default group', 0xFFFF6B2B);
    settings.setShowTopSites(false);
    await settings.flushWrites();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('settings_v1'), contains('"showTopSites":false'));
    await browser.flushForProfileSwitch();

    final switcher = container.read(profileSwitcherProvider);
    expect(await switcher.switchTo(work!.id), isTrue);

    var state = container.read(browserProvider);
    // Work starts with a fresh Home tab; the private tab stayed open.
    expect(state.standardTabs.single.url, 'oxide://newtab');
    expect(state.tabs.any((t) => t.id == privateId), isTrue);
    expect(state.groups, isEmpty);
    // Settings were seeded from the outgoing profile once.
    expect(container.read(settingsProvider).showTopSites, isFalse);
    expect(container.read(activeProfileIdProvider), work.id);

    // Edit Work, then switch back: Default is intact, Work kept its own.
    browser.createTab(kind: TabKind.standard, url: 'https://work.example/');
    settings.setShowTopSites(true);
    await settings.flushWrites();
    expect(await switcher.switchTo(Profiles.defaultId), isTrue);

    state = container.read(browserProvider);
    expect(
      state.standardTabs.map((t) => t.url),
      contains('https://default.example/'),
    );
    expect(
      state.standardTabs.map((t) => t.url),
      isNot(contains('https://work.example/')),
    );
    expect(state.groups.single.name, 'Default group');
    expect(container.read(settingsProvider).showTopSites, isFalse);
    expect(state.tabs.any((t) => t.id == privateId), isTrue);

    expect(await switcher.switchTo(work.id), isTrue);
    state = container.read(browserProvider);
    expect(
      state.standardTabs.map((t) => t.url),
      contains('https://work.example/'),
    );
    expect(container.read(settingsProvider).showTopSites, isTrue);
  });

  test('download jobs belong to their profile only', () async {
    final work = await Profiles.create('Work');
    expect(
      DownloadStarter.jobBelongsToActiveProfile({'profileId': null}),
      isTrue,
    );
    expect(
      DownloadStarter.jobBelongsToActiveProfile({'profileId': work!.id}),
      isFalse,
    );
    await Profiles.switchTo(work.id);
    expect(
      DownloadStarter.jobBelongsToActiveProfile({'profileId': work.id}),
      isTrue,
    );
    expect(
      DownloadStarter.jobBelongsToActiveProfile({'profileId': null}),
      isFalse,
    );
  });

  test('sync payload carries the profile name, older peers ignore it', () {
    final payload = SyncEngine.buildPayload(
      types: {'bookmarks'},
      bookmarks: const [],
      speedDials: const [],
      settings: const {},
      settingsAt: 0,
      tabs: const [],
      now: 1000,
      profile: 'Work',
    );
    expect(jsonDecode(payload)['profile'], 'Work');
    expect(SyncEngine.parse(payload)?.profile, 'Work');
    final legacy = jsonEncode({'v': 1, 'at': 1000, 'types': []});
    expect(SyncEngine.parse(legacy)?.profile, isNull);
  });

  test('startup timeout pin keeps routing on the default profile', () async {
    final work = await Profiles.create('Work');
    await Profiles.switchTo(work!.id);
    Profiles.pinStartupToDefault();
    expect(await Profiles.activeId(), Profiles.defaultId);
    expect(Profiles.cachedActiveId, Profiles.defaultId);
    // A manual switch clears the pin.
    expect(await Profiles.switchTo(work.id), isTrue);
    expect(await Profiles.activeId(), work.id);
  });
}
