// Tabs/media/downloads audit fixes (25 Dec 2026): private/Tor data
// must not surface on normal surfaces, and controls must not claim
// success for work they refused.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:oxide_browser/services/spaces.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/split_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

TabModel _tab(String id, {String? spaceId, TabKind kind = TabKind.standard}) =>
    TabModel(
      id: id,
      title: 'Tab $id',
      url: 'https://example.com/$id',
      displayHost: 'example.com',
      kind: kind,
      spaceId: spaceId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Profiles.debugResetCache();
    Spaces.debugReset();
  });

  Future<ProviderContainer> settled() async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(browserProvider);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return container;
  }

  test(
    'bookmarking a private/Tor/new-tab page refuses and flips nothing',
    () async {
      final container = await settled();
      final notifier = container.read(browserProvider.notifier);

      final priv = notifier.createTab(
        kind: TabKind.privateTab,
        url: 'https://example.com/secret',
      );
      expect(notifier.toggleBookmark(priv), isFalse);
      expect(
        container
            .read(browserProvider)
            .tabs
            .firstWhere((t) => t.id == priv)
            .isBookmarked,
        isFalse,
      );

      final onion = notifier.createTab(
        kind: TabKind.onion,
        url: 'https://example.com/secret',
      );
      expect(notifier.toggleBookmark(onion), isFalse);

      final home = notifier.createTab();
      expect(notifier.toggleBookmark(home), isFalse);

      // Nothing was persisted for any of them.
      expect(await DataStore.bookmarks(), isEmpty);

      // A standard web page still bookmarks and unbookmarks.
      final web = notifier.createTab(url: 'https://example.com/page');
      expect(notifier.toggleBookmark(web), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect((await DataStore.bookmarks()).length, 1);
      expect(notifier.toggleBookmark(web), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(await DataStore.bookmarks(), isEmpty);
    },
  );

  test('in-page navigation clears a stale bookmark star', () async {
    final container = await settled();
    final notifier = container.read(browserProvider.notifier);
    final web = notifier.createTab(url: 'https://example.com/one');
    expect(notifier.toggleBookmark(web), isTrue);
    notifier.updateTabFromWebView(
      web,
      url: 'https://other.example/two',
      isLoading: false,
    );
    final tab = container
        .read(browserProvider)
        .tabs
        .firstWhere((t) => t.id == web);
    expect(tab.url, 'https://other.example/two');
    expect(tab.isBookmarked, isFalse);
  });

  test('Now Playing restore refuses an onion address', () async {
    final container = await settled();
    final notifier = container.read(browserProvider.notifier);
    final home = notifier.createTab();
    notifier.restoreParkedMediaTab(
      home,
      'https://abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcd.onion/watch',
      'Secret',
    );
    final tab = container
        .read(browserProvider)
        .tabs
        .firstWhere((t) => t.id == home);
    expect(tab.url, 'oxide://newtab');
  });

  test('split panes never cross Spaces', () {
    final primary = _tab('a', spaceId: 'space-a');
    final same = _tab('b', spaceId: 'space-a');
    final other = _tab('c', spaceId: 'space-b');
    expect(splitCandidates([primary, same, other], primary).map((t) => t.id), [
      'b',
    ]);
    const split = SplitViewState(primaryId: 'a', secondaryId: 'c');
    expect(reconcileSplit(split, [primary, other], 'a'), isNull);
  });

  test('a Tor download source address is never persisted in the library', () {
    const item = DownloadItem(
      fileName: 'file.zip',
      savedUri: 'content://media/external/downloads/7',
      url: 'https://abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcd.onion/file.zip',
      viaTor: true,
      sizeBytes: 10,
      completedAtMs: 1,
    );
    expect(item.toJson()['url'], '');
    // Entries stored before the rule are scrubbed on read, onion or not.
    final back = DownloadItem.fromJson({
      'fileName': 'file.zip',
      'savedUri': 'content://media/external/downloads/7',
      'url': 'https://example.com/file.zip',
      'viaTor': true,
      'sizeBytes': 10,
      'completedAtMs': 1,
    });
    expect(back?.url, '');
    expect(back?.viaTor, isTrue);
    // A standard download keeps its source for Copy Source URL.
    final standard = DownloadItem.fromJson({
      'fileName': 'file.zip',
      'savedUri': 'content://media/external/downloads/8',
      'url': 'https://example.com/file.zip',
      'viaTor': false,
    });
    expect(standard?.url, 'https://example.com/file.zip');
  });

  test('native media/history/popup guards are wired (source check)', () {
    String read(String p) => File(p).readAsStringSync();
    final gecko = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(gecko, contains('!isOnionAddress(currentUrl)'));
    final media = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    // History-only pages leave the queue on tab close, without publish.
    expect(
      media,
      contains('forgetFromHistory(source)\n                return@post'),
    );
    expect(media, contains('page.isOnionAddress(url)'));
    final webview = read('lib/state/webview_provider.dart');
    expect(webview, contains('manager.disposeTab(e.tabId)'));
    final grid = read('lib/screens/tab_grid_screen.dart');
    expect(
      grid,
      contains(
        'browser.visibleStandardTabs\n              .where((t) => t.groupId == group.id)',
      ),
    );
    // Burn clears diagnostic logs on every path.
    expect(read('lib/state/burn_scope.dart'), contains('clearDebugLogs'));
    expect(
      read('android/app/src/main/kotlin/org/oxide/browser/BurnManager.kt'),
      contains('DebugLog.clear()'),
    );
  });
}
