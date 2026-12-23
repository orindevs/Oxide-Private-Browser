// Round 3, finishing pass: the items left open after the first pass.
// [Dart unit]: pure Dart. [source pin]: text checks on the native and Dart files. [mocked widget]: widget test with
// mocked channels (no GeckoView, no device).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/onboarding_screen.dart';
import 'package:oxide_browser/services/oxide_url_mapper.dart';
import 'package:oxide_browser/widgets/page_context_sheet.dart';

import 'support/onboarding_addon_mock.dart';

String _read(String path) => File(path).readAsStringSync();

String _between(String src, String start, String end) {
  final a = src.indexOf(start);
  expect(a, isNonNegative, reason: 'missing $start');
  final b = src.indexOf(end, a + start.length);
  expect(b, greaterThan(a), reason: 'missing $end after $start');
  return src.substring(a, b);
}

const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  group('Request D: no Share on an add-on page, in the long-press sheet', () {
    test('[Dart unit] a link on an add-on page offers no Share', () {
      final actions = pageActionsFor(
        TabKind.standard,
        hasLink: true,
        hasImage: false,
        extensionPage: true,
      );
      expect(actions, isNot(contains(PageAction.shareLink)));
      expect(actions, contains(PageAction.copyCleanLink));
      expect(actions, contains(PageAction.openNewTab));
    });

    test('[Dart unit] an image on an add-on page offers no Share', () {
      final actions = pageActionsFor(
        TabKind.standard,
        hasLink: false,
        hasImage: true,
        extensionPage: true,
      );
      expect(actions, isNot(contains(PageAction.shareImage)));
      expect(actions, contains(PageAction.openImageNewTab));
    });

    test(
      '[Dart unit] a normal page still offers Share for a link and an image',
      () {
        final link = pageActionsFor(
          TabKind.standard,
          hasLink: true,
          hasImage: true,
        );
        expect(link, contains(PageAction.shareLink));
        expect(link, contains(PageAction.shareImage));
      },
    );

    test('[Dart unit] the add-on test matches the overflow menu rule', () {
      expect(
        OxideUrlMapper.hidesWebsiteActions(
          'moz-extension://abc-123/options.html',
        ),
        isTrue,
      );
      expect(
        OxideUrlMapper.hidesWebsiteActions('https://example.com'),
        isFalse,
      );
    });

    test('[source pin] the screen passes the add-on flag to the sheet', () {
      final screen = _read('lib/screens/browser_screen.dart');
      expect(
        screen,
        contains(
          'extensionPage: OxideUrlMapper.hidesWebsiteActions(widget.tab.url)',
        ),
      );
      expect(
        _read('lib/widgets/page_context_sheet.dart'),
        contains('if (!extensionPage) out.add(PageAction.shareLink);'),
      );
    });
  });

  group(
    'item 10: the file prompt opens a folder picker for a folder input',
    () {
      test('[source pin] a folder input uses the document tree picker', () {
        final prompts = _read('$_kt/PagePrompts.kt');
        final file = _between(prompts, 'fun file(', 'fun onFileResult(');
        expect(file, contains('Intent.ACTION_OPEN_DOCUMENT_TREE'));
        expect(file, contains('FilePrompt.Type.FOLDER'));
        // The old dismiss-for-folders branch is gone: a folder input is answered by the picker.
        expect(
          file,
          isNot(
            contains(
              'if (prompt.type == GeckoSession.PromptDelegate.FilePrompt.Type.FOLDER) {',
            ),
          ),
        );
      });
    },
  );

  group('item 3: burn on task removal', () {
    test(
      '[source pin] a service wipes on task removal and is not foreground',
      () {
        final svc = _read('$_kt/BurnTaskService.kt');
        expect(svc, contains('override fun onTaskRemoved('));
        expect(svc, contains('BurnManager.wipeWebData(applicationContext)'));
        expect(svc, contains('ExternalLaunch.active'));
        expect(svc, contains('BurnManager.burnOnExitEnabled(this)'));
        expect(svc, contains('START_NOT_STICKY'));
        expect(svc, isNot(contains('startForeground(')));
        expect(svc, contains('const val WIPE_LIMIT_MS = 15_000L'));
      },
    );

    test('[source pin] the service is declared in the release manifest and does not stop with the task', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      final block = _between(manifest, 'android:name=".BurnTaskService"', '/>');
      expect(block, contains('android:stopWithTask="false"'));
      expect(block, contains('android:exported="false"'));
    });

    test('[source pin] the activity starts it while burn-on-exit is on, and stops it when off', () {
      final main = _read('$_kt/MainActivity.kt');
      expect(
        main,
        contains(
          'if (BurnManager.burnOnExitEnabled(this)) BurnTaskService.start(applicationContext) else BurnTaskService.stop(applicationContext)',
        ),
      );
    });
  });

  group(
    'item 29: a uBlock install with the wrong ID is removed and not used',
    () {
      test(
        '[source pin] the install checks the ID and uninstalls a mismatch',
        () {
          final src = _read('$_kt/UBlockExtension.kt');
          expect(src, contains('ext.id != ID -> {'));
          expect(
            src,
            contains('runtime.webExtensionController.uninstall(ext)'),
          );
          expect(src, contains('finish(false, "unexpected_id", true)'));
          // The install source is unchanged.
          expect(
            src,
            contains(
              'const val STORE_URL = "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"',
            ),
          );
        },
      );
    },
  );

  group('18 Dec decisions (round 3 finishing pass)', () {
    test('[source pin] Notification Burn is session only: it does not clear the standard web data', () {
      final mgr = _read('$_kt/BurnManager.kt');
      final body = _between(mgr, 'fun burnSession(', 'Wraps [done]');
      expect(body, contains('TabManager.closeTabs('));
      expect(body, contains('TabManager.PRIVATE_CONTEXT_ID'));
      expect(body, contains('(tor ?: TorProxyManager.live)?.stop()'));
      expect(body, isNot(contains('clearSelected(')));
      expect(body, isNot(contains('wipeWebData(')));
      final svc = _read('$_kt/BurnForegroundService.kt');
      expect(
        svc,
        contains(
          'BurnManager.burnSession(applicationContext, TorProxyManager.live)',
        ),
      );
      expect(svc, isNot(contains('BurnManager.burnAll(')));
    });

    test(
      '[Dart unit] the Tor default is onion tabs only, and the label marks it',
      () {
        expect(const SettingsState().torActivation, TorActivation.torTabsOnly);
        final screen = _read('lib/screens/settings_screen.dart');
        // dart format split each case/return across lines; labels unchanged.
        expect(
          screen,
          contains(
            "case TorActivation.torTabsOnly:\n        return 'Tor Tabs Only (Default)';",
          ),
        );
        expect(
          screen,
          contains(
            "case TorActivation.allPrivateTabs:\n        return 'All Private Tabs';",
          ),
        );
      },
    );

    test('[source pin] a tabless private/unknown request fails closed while a Tor tab is open (OX-033)', () {
      final route = _read(
        'android/app/src/main/assets/oxide_tor_route/route.js',
      );
      expect(
        route,
        contains(
          // OX-163: direct only when no Tor tab is registered AND no
          // re-registration is outstanding after a background restart.
          'if ((!torTabIds || torTabIds.size === 0) && !awaitingReregistration) return { type: "direct" };',
        ),
      );
      expect(
        route,
        contains(
          'if (details && details.incognito === false) return { type: "direct" };',
        ),
      );
      expect(route, contains('return FAIL_CLOSED;'));
    });
  });

  group('onboarding step 4 at large text', () {
    const channels = [
      'org.oxide.browser/platform',
      'org.oxide.browser/shield_events',
      'org.oxide.browser/tor_events',
      'org.oxide.browser/permission_events',
      'org.oxide.browser/gecko',
      'org.oxide.browser/gecko_events',
    ];

    Future<void> settle(WidgetTester tester, [int frames = 6]) async {
      for (var i = 0; i < frames; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    testWidgets(
      '[mocked widget] at 1.5x text the step 5 page scrolls, and its action is reachable',
      (tester) async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        for (final name in channels) {
          messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
            if (call.method == 'vaultAvailable') {
              return {'ok': true, 'available': false};
            }
            return <String, Object?>{
              'ok': false,
              'available': false,
              'status': 'off',
            };
          });
        }
        mockAddonInstallsOk();
        mockAmoLookupOk();
        addTearDown(() => HttpOverrides.global = null);
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        await tester.pumpWidget(
          const ProviderScope(
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: OxideApp(),
            ),
          ),
        );
        await settle(tester, 10);
        for (var page = 0; page < 4; page++) {
          final next = find.text(page == 0 ? 'Get Started' : 'Continue');
          if (next.evaluate().isEmpty) break;
          await tester.tap(next);
          await settle(tester, 12);
        }
        expect(find.byType(OnboardingScreen), findsOneWidget);
        expect(find.text('Set as Default Browser'), findsOneWidget);
        // Under large text the page scrolls: the scroll is the designed fallback, and nothing is clipped.
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Set as Default Browser'));
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
