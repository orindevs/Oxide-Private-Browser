// 21 Dec 2026: extensions and Burn round. Install sheet labels, the prompt and list fields, mode-scoped Burn,
// Close All scope, and source pins for the native uBlock install (AMO file, onboarding method, no Tor pause),
// the Step 4 gate, and the icon cache. Device behaviour is NOT covered here: it needs a phone (see the report).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/burn_scope.dart';
import 'package:oxide_browser/widgets/addon_install_sheet.dart';

Future<BrowserNotifier> _notifier() async {
  SharedPreferences.setMockInitialValues({});
  final n = BrowserNotifier();
  await Future<void>.delayed(const Duration(milliseconds: 20));
  return n;
}

void main() {
  group('Install sheet labels (21 Dec 2026)', () {
    test('all-website patterns become one label and never the raw pattern', () {
      for (final pattern in [
        '<all_urls>',
        '*://*/*',
        'http(s)://*/*',
        'https://*/*',
      ]) {
        final s = summarizeAddonPermissions(const [], [pattern]);
        expect(s.permissions, [kAllWebsitesLabel], reason: pattern);
        expect(s.sites, isEmpty, reason: pattern);
      }
    });

    test('known permissions map to plain labels and duplicates collapse', () {
      final s = summarizeAddonPermissions(const [
        'tabs',
        'webRequest',
        'webRequestBlocking',
        'storage',
        'unlimitedStorage',
        'cookies',
        'history',
      ], const []);
      expect(s.permissions, [
        'Access browser tabs',
        'Inspect and block web requests (ads & trackers)',
        'Store extension settings locally',
        'Read and modify website cookies',
        'Access browsing history',
      ]);
    });

    test('clipboard and notifications map to their labels', () {
      final s = summarizeAddonPermissions(const [
        'clipboardRead',
        'clipboardWrite',
        'notifications',
      ], const []);
      expect(s.permissions, [
        'Read or write clipboard',
        'Display notifications',
      ]);
    });

    test('host patterns become deduplicated domain labels, capped with a "more sites" count', () {
      final s = summarizeAddonPermissions(const [], const [
        'https://a.example/*',
        'https://*.a.example/*',
        'https://b.example/*',
        'https://c.example/*',
        'https://d.example/*',
        'https://e.example/*',
      ], maxSites: 3);
      expect(s.sites, [
        'Access data on a.example',
        'Access data on b.example',
        'Access data on c.example',
      ]);
      expect(s.extraSites, 2, reason: 'd and e are counted, not listed');
    });

    test('raw ids never reach the sheet; unknown permissions are kept verbatim with a warning (OX-019)', () {
      final s = summarizeAddonPermissions(
        const ['gdpr@cavi.au.dk', 'mysteryPermission', '<all_urls>'],
        const ['<all_urls>'],
      );
      final all = [...s.permissions, ...s.sites].join(' | ');
      expect(all, isNot(contains('gdpr@cavi.au.dk')));
      expect(all, isNot(contains('<all_urls>')));
      expect(
        all,
        isNot(contains('mysteryPermission')),
        reason: 'unknown entries are not dressed up as known labels',
      );
      expect(s.permissions, [kAllWebsitesLabel]);
      expect(s.sites, isEmpty);
      // OX-019: the unknown permission is surfaced verbatim in `unknown`
      // (the sheet renders it with a warning), never silently dropped.
      expect(s.unknown, ['mysteryPermission']);
    });

    test('scope line: uBlock runs everywhere, others run in Standard only', () {
      expect(
        addonScopeNote(kUblockAddonId),
        'Enabled automatically in Standard, Private, and Tor tabs.',
      );
      expect(
        addonScopeNote('sponsorBlocker@ajay.app'),
        'Runs in Standard tabs only (off in Private & Tor tabs by default).',
      );
    });

    testWidgets(
      'the sheet shows the title, subtitle, buttons, and no raw id or pattern',
      (tester) async {
        const prompt = AddonPrompt(
          promptId: 1,
          id: 'gdpr@cavi.au.dk',
          permissions: ['gdpr@cavi.au.dk', 'tabs'],
          origins: ['<all_urls>'],
          name: 'Consent-O-Matic',
          creator: 'CAVI - Aarhus University',
          version: '1.1.4',
          description: 'Rejects cookie banners.',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: AddonInstallSheet(prompt: prompt)),
          ),
        );
        expect(find.text('Add Consent-O-Matic?'), findsOneWidget);
        expect(
          find.text('by CAVI - Aarhus University · v1.1.4'),
          findsOneWidget,
        );
        expect(find.text('Access your data for all websites'), findsOneWidget);
        expect(find.text('Access browser tabs'), findsOneWidget);
        expect(find.text('Cancel'), findsOneWidget);
        expect(find.text('Add to Oxide'), findsOneWidget);
        expect(find.textContaining('gdpr'), findsNothing);
        expect(find.textContaining('<all_urls>'), findsNothing);
      },
    );

    testWidgets('Cancel returns false and Add to Oxide returns true', (
      tester,
    ) async {
      const prompt = AddonPrompt(
        promptId: 2,
        id: 'x@y',
        permissions: [],
        origins: [],
        name: 'X',
      );
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async =>
                    result = await showAddonInstallSheet(context, prompt),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('addon-sheet-cancel')));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('addon-sheet-add')));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });
  });

  group('Prompt and list fields (21 Dec 2026)', () {
    test(
      'a prompt without a name shows its id, and the icon path is optional',
      () {
        final p = AddonPrompt.fromMap(<dynamic, dynamic>{
          'promptId': 3,
          'id': 'abc@def',
        });
        expect(p.name, 'abc@def');
        expect(p.iconPath, isNull);
        expect(p.creator, '');
      },
    );

    test('a list row carries icon, creator, description, enabled and private access', () {
      final info = AddonInfo.fromMap(<dynamic, dynamic>{
        'id': 'uBlock0@raymondhill.net',
        'name': 'uBlock Origin',
        'creatorName': 'Raymond Hill',
        'description': 'Ad blocker.',
        'enabled': true,
        'allowedInPrivateBrowsing': true,
        'iconPath': '/data/cache/ext_icons/x_1.png',
      });
      expect(info.creatorName, 'Raymond Hill');
      expect(info.allowedInPrivate, isTrue);
      expect(info.iconPath, '/data/cache/ext_icons/x_1.png');
      expect(info.enabled, isTrue);
    });

    test('a blank icon path reads as no icon', () {
      final info = AddonInfo.fromMap(<dynamic, dynamic>{
        'id': 'a@b',
        'name': 'A',
        'iconPath': '  ',
      });
      expect(info.iconPath, isNull);
    });
  });

  group('Mode-scoped Burn (21 Dec 2026)', () {
    test('each active tab kind maps to its own scope and tab kind', () {
      expect(burnScopeFor(TabKind.standard), BurnScope.standard);
      expect(burnScopeFor(TabKind.privateTab), BurnScope.private);
      expect(burnScopeFor(TabKind.onion), BurnScope.tor);
      expect(burnTabKindFor(BurnScope.standard), TabKind.standard);
      expect(burnTabKindFor(BurnScope.private), TabKind.privateTab);
      expect(burnTabKindFor(BurnScope.tor), TabKind.onion);
    });

    test('the toasts are the fixed spec strings', () {
      expect(burnToastFor(BurnScope.private), 'Burned all Private tabs.');
      expect(burnToastFor(BurnScope.tor), 'Burned all Tor tabs & circuit.');
      expect(
        burnToastFor(BurnScope.standard),
        'Burned standard browsing session.',
      );
    });

    test('closing the private scope leaves the Tor (onion) tabs open, and the reverse', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final std = n
          .state
          .standardTabs
          .single
          .id; // a new notifier opens with one standard tab
      final priv = n.createTab(
        kind: TabKind.privateTab,
        url: 'https://priv.example/',
      );
      final onion = n.createTab(
        kind: TabKind.onion,
        url: 'http://onion.example/',
      );

      final closedPrivate = n.closeTabsOfKind(TabKind.privateTab);
      expect(closedPrivate, [priv]);
      expect(n.state.tabs.map((t) => t.id), containsAll([std, onion]));
      expect(n.state.tabs.any((t) => t.id == priv), isFalse);

      final closedOnion = n.closeTabsOfKind(TabKind.onion);
      expect(closedOnion, [onion]);
      expect(n.state.tabs.map((t) => t.id), [
        std,
      ], reason: 'standard tabs are never closed by a private or Tor burn');
    });

    test(
      'closing the standard scope keeps private and Tor tabs in state',
      () async {
        final n = await _notifier();
        addTearDown(n.dispose);
        final std = n.state.standardTabs.single.id;
        final priv = n.createTab(
          kind: TabKind.privateTab,
          url: 'https://priv.example/',
        );
        final onion = n.createTab(
          kind: TabKind.onion,
          url: 'http://onion.example/',
        );
        final closed = n.closeTabsOfKind(TabKind.standard);
        expect(closed, [std]);
        expect(n.state.tabs.map((t) => t.id), containsAll([priv, onion]));
        expect(n.state.tabs.any((t) => t.id == std), isFalse);
        expect(
          n.state.activeStandardTabId,
          isNull,
          reason: 'the closed standard tab was active',
        );
      },
    );

    test('a private burn that empties the private group switches the switcher back to standard', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      n.createTab(kind: TabKind.privateTab, url: 'https://priv.example/');
      n.setTabSwitcherMode(TabKind.privateTab);
      n.closeTabsOfKind(TabKind.privateTab);
      expect(n.state.tabSwitcherMode, TabKind.standard);
    });

    test('the scope for an empty switcher follows the mode', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      expect(burnScopeForState(n.state), BurnScope.standard);
      n.createTab(kind: TabKind.privateTab, url: 'https://priv.example/');
      expect(burnScopeForState(n.state), BurnScope.private);
    });

    test(
      'closeAllTabs(privateOnly: true) closes only privateTab, not onion tabs',
      () async {
        final n = await _notifier();
        addTearDown(n.dispose);
        n.createTab(kind: TabKind.privateTab, url: 'https://priv.example/');
        final onion = n.createTab(
          kind: TabKind.onion,
          url: 'http://onion.example/',
        );
        n.closeAllTabs(privateOnly: true);
        expect(n.state.tabs.any((t) => t.kind == TabKind.privateTab), isFalse);
        expect(
          n.state.tabs.map((t) => t.id),
          contains(onion),
          reason: 'Close All (private) leaves Tor tabs',
        );
      },
    );
  });

  group('Source pins (21 Dec 2026)', () {
    final ublock = File(
      'android/app/src/main/kotlin/org/oxide/browser/UBlockExtension.kt',
    ).readAsStringSync();
    final manager = File(
      'android/app/src/main/kotlin/org/oxide/browser/AddonManager.kt',
    ).readAsStringSync();
    final onboarding = File('lib/screens/onboarding_screen.dart')
        .readAsStringSync();
    final burnShell = File('lib/screens/browser_shell.dart').readAsStringSync();

    test('uBlock installs from its AMO file with the onboarding method, and the bundled XPI is not installed', () {
      expect(
        ublock,
        contains(
          'https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi',
        ),
      );
      expect(ublock, contains('INSTALLATION_METHOD_ONBOARDING'));
      expect(ublock, isNot(contains('resource://android/assets/ublock.xpi')));
      expect(ublock, isNot(contains('INSTALL_URI')));
      expect(ublock, isNot(contains('webExtensionController.ensureBuiltIn(')));
    });

    test('uBlock is never paused for Tor (the 21 Dec 2026 owner choice)', () {
      expect(ublock, isNot(contains('controller.disable(ext, SOURCE_APP)')));
      expect(ublock, contains('controller.enable(ext, SOURCE_APP)'));
    });

    test('uBlock defaults to private access, every other extension to off', () {
      expect(
        manager,
        contains(
          'private fun defaultPrivateChoice(id: String): Boolean = id == UBlockExtension.ID',
        ),
      );
    });

    test('the prompt is auto-approved only for onboarding, and metadata and icons reach the sheet', () {
      expect(
        manager,
        contains('PermissionPromptResponse(true, token.privateAccess, true)'),
      );
      expect(manager, contains('"iconPath" to iconPath'));
      expect(manager, contains('ext_icons'));
      expect(manager, contains('getBitmap(ICON_PX)'));
      expect(manager, contains('oxide-'));
    });

    test(
      'uBlock is default-on in the background, never blocking onboarding',
      () {
        expect(onboarding, isNot(contains('_installUblockInBackground')));
        expect(onboarding, isNot(contains('installUblockFromStore')));
        expect(onboarding, contains('Oxide Shield built in'));
        expect(onboarding, contains('uBlock Origin is on by default'));
        expect(onboarding, isNot(contains('_installSelectedAddons')));
        expect(onboarding, isNot(contains('Install Extensions')));
        expect(onboarding, contains("'Open Home'"));
      },
    );

    test('Burn uses the scoped path, not the full wipe', () {
      expect(burnShell, contains('runBurnScope('));
      expect(burnShell, contains('effectiveScope,'));
      expect(burnShell, contains('BurnProgressSheet'));
      expect(burnShell, contains('burnSummaryFor(effectiveScope'));
    });
  });
}
