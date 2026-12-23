import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/state/browser_provider.dart';

/// Phase 2 rows 2.6 / 2.7: shield counters must come only from real events.
/// Navigation must not invent blocks, telemetry rows, bandwidth, or HTTPS upgrades.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ProviderContainer makeContainer() {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    return c;
  }

  test('per-tab block counter increments only on native blocked events', () {
    final c = makeContainer();
    final n = c.read(browserProvider.notifier);
    final id = c.read(browserProvider).activeStandardTabId!;

    expect(c.read(browserProvider).tabs.firstWhere((t) => t.id == id).blockedCount, 0);
    n.recordTabBlocked(id);
    n.recordTabBlocked(id);
    expect(c.read(browserProvider).tabs.firstWhere((t) => t.id == id).blockedCount, 2);
  });

  test('navigation invents no shield numbers', () {
    final c = makeContainer();
    final n = c.read(browserProvider.notifier);
    final id = c.read(browserProvider).activeStandardTabId!;

    n.navigateTab(id, 'https://example.com');
    final s = c.read(browserProvider);
    final tab = s.tabs.firstWhere((t) => t.id == id);

    expect(tab.blockedCount, 0);
    expect(s.totalTrackersBlocked, 0);
    expect(s.totalAdsBlocked, 0);
    expect(s.totalHttpsUpgraded, 0);
    expect(s.dataSavedMb, 0);
    expect(s.recentBlockedEvents, isEmpty);
  });

  test('native block events feed global totals and the telemetry list', () {
    final c = makeContainer();
    final n = c.read(browserProvider.notifier);

    n.recordBlockedRequest(host: 'tracker.example', reason: 'domain');
    n.recordBlockedRequest(host: 'ads.example', reason: 'pattern');

    final s = c.read(browserProvider);
    expect(s.totalTrackersBlocked, 1);
    expect(s.totalAdsBlocked, 1);
    expect(s.recentBlockedEvents.length, 2);
    expect(s.recentBlockedEvents.first.domain, 'ads.example'); // newest first
    expect(s.dataSavedMb, closeTo(2 * 2048 / 1048576, 1e-9));
  });

  test('HTTPS upgrade counter moves only when the request policy upgrades', () {
    final c = makeContainer();
    final n = c.read(browserProvider.notifier);
    n.recordHttpsUpgrade();
    expect(c.read(browserProvider).totalHttpsUpgraded, 1);
  });
}
