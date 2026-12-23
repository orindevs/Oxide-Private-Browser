import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/extension_permissions_screen.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/extension_permissions.dart';

AddonInfo addon(
  String name, {
  List<String> permissions = const [],
  List<String> origins = const [],
  bool enabled = true,
}) => AddonInfo(
  id: '$name@example',
  name: name,
  version: '1.0',
  enabled: enabled,
  permissions: permissions,
  origins: origins,
);

void main() {
  group('ExtensionPermissions.group', () {
    test('groups by risk, highest first, sorted by title', () {
      final groups = ExtensionPermissions.group([
        'storage',
        'cookies',
        'tabs',
        'webRequestBlocking',
        'notifications',
      ], const []);
      expect(groups.map((g) => g.risk), [
        PermissionRisk.high,
        PermissionRisk.notable,
        PermissionRisk.ordinary,
      ]);
      expect(
        groups.first.items.map((i) => i.id),
        containsAll(['cookies', 'webRequestBlocking']),
      );
      expect(
        groups.last.items.map((i) => i.id),
        containsAll(['storage', 'notifications']),
      );
    });

    test('all-sites origin is high; single site and wildcard are notable', () {
      final all = ExtensionPermissions.describeOrigin('<all_urls>');
      expect(all.risk, PermissionRisk.high);
      expect(all.title, 'Access all websites');
      expect(
        ExtensionPermissions.describeOrigin('*://*/*').risk,
        PermissionRisk.high,
      );
      final site = ExtensionPermissions.describeOrigin('https://example.com/*');
      expect(site.risk, PermissionRisk.notable);
      expect(site.title, 'Access example.com');
      expect(
        ExtensionPermissions.describeOrigin('*://*.example.com/*').title,
        'Access all example.com sites',
      );
    });

    test('unknown permissions are notable, never ordinary', () {
      final info = ExtensionPermissions.describe('someFuturePermission');
      expect(info.risk, PermissionRisk.notable);
      expect(info.explanation, contains('does not have a plain description'));
    });

    test('duplicates and blanks are dropped; empty holds nothing', () {
      final groups = ExtensionPermissions.group(
        ['tabs', 'tabs', ' ', ''],
        ['https://example.com/*', 'https://example.com/*'],
      );
      expect(groups.single.items, hasLength(2));
      expect(ExtensionPermissions.group(const [], const []), isEmpty);
    });

    test('every known permission has plain language and an icon', () {
      for (final id in [
        'webRequest',
        'history',
        'downloads',
        'storage',
        'activeTab',
      ]) {
        final info = ExtensionPermissions.describe(id);
        expect(info.title, isNot(id), reason: id);
        expect(info.explanation.length, greaterThan(20), reason: id);
        expect(info.iconName, isNotEmpty, reason: id);
      }
    });
  });

  group('review', () {
    test('summary and highest risk', () {
      final review = ExtensionPermissions.reviewFor(
        addon(
          'Blocker',
          permissions: ['webRequestBlocking', 'storage'],
          origins: ['<all_urls>'],
        ),
      );
      expect(review.highest, PermissionRisk.high);
      expect(review.total, 3);
      expect(review.summary, '3 permissions · Needs care');

      final quiet = ExtensionPermissions.reviewFor(addon('Quiet'));
      expect(quiet.isEmpty, isTrue);
      expect(quiet.highest, isNull);
      expect(quiet.summary, 'No special permissions');
    });

    test('reviewAll puts riskiest first, then name', () {
      final reviews = ExtensionPermissions.reviewAll([
        addon('Zeta', permissions: ['storage']),
        addon('Alpha'),
        addon('Blocker', permissions: ['cookies']),
        addon('Tabsy', permissions: ['tabs']),
      ]);
      expect(reviews.map((r) => r.addon.name), [
        'Blocker',
        'Tabsy',
        'Zeta',
        'Alpha',
      ]);
    });

    test('AddonInfo.fromMap parses permissions and origins', () {
      final info = AddonInfo.fromMap({
        'id': 'x@example',
        'name': 'X',
        'version': '2',
        'enabled': true,
        'permissions': ['tabs', 'tabs', 42, ' storage '],
        'origins': ['<all_urls>'],
      });
      expect(info.permissions, ['tabs', 'storage']);
      expect(info.origins, ['<all_urls>']);
      // Older native replies without the keys stay empty, not a crash.
      expect(AddonInfo.fromMap({'id': 'y'}).permissions, isEmpty);
    });
  });

  testWidgets('screen lists extensions with plain-language groups', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ExtensionPermissionsScreen(
          loader: () async => [
            addon(
              'Blocker',
              permissions: ['webRequestBlocking', 'storage'],
              origins: ['<all_urls>'],
            ),
            addon('Quiet'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Extension Permissions'), findsOneWidget);
    expect(find.text('Blocker'), findsOneWidget);
    expect(find.text('NEEDS CARE'), findsOneWidget);
    expect(find.text('Access all websites'), findsOneWidget);
    expect(find.text('Block or change web requests'), findsOneWidget);
    // Below the fold in the test viewport: scroll the list to reveal it.
    await tester.scrollUntilVisible(find.text('Quiet'), 200);
    expect(find.text('Quiet'), findsOneWidget);
    expect(find.text('No special permissions'), findsWidgets);
  });

  testWidgets('screen shows the empty state', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ExtensionPermissionsScreen(loader: () async => const []),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No extensions installed'), findsOneWidget);
  });
}
