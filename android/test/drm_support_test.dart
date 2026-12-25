// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/drm_support.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/widgets/drm_settings.dart';
import 'package:oxide_browser/widgets/permission_prompt.dart';
import 'package:oxide_browser/widgets/site_info_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// DRM / Widevine honest support: real MediaDrm state in Settings and the
/// site sheet, per-site permission, plain prompt, clear unavailable text.
/// Screenshots: goldens/drm_*.png (copied to your_files for review).
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStrings.current = AppLanguage.english;
  });

  group('DrmSupport model (real values only)', () {
    test('parses the native map, trims, never invents', () {
      final d = DrmSupport.fromMap(const {
        'ok': true,
        'available': true,
        'securityLevel': ' L1 ',
        'version': '16.0.0',
        'hdcpLevel': 'HDCP-2.2',
        'maxHdcpLevel': 'HDCP-2.3',
      });
      expect(d.available, isTrue);
      expect(d.securityLevel, 'L1');
      expect(d.shortStatus, 'Widevine L1 on this phone');
      expect(d.detailLines, [
        'Security level: L1',
        'Widevine version: 16.0.0',
        'Copy protection (HDCP): HDCP-2.3',
      ]);
    });

    test('unavailable / missing fields stay honest', () {
      final d = DrmSupport.fromMap(const {'ok': true, 'available': false});
      expect(d.available, isFalse);
      expect(d.shortStatus, 'Widevine is not available on this phone.');
      expect(d.detailLines, ['Widevine is not available on this phone.']);
      final bare = DrmSupport.fromMap(const {'available': true});
      expect(bare.shortStatus, 'Widevine is available on this phone.');
      expect(bare.detailLines, isEmpty);
      expect(DrmSupport.fromMap(const {}).available, isFalse);
    });

    test('unavailable text is plain and offers the service app', () {
      expect(drmUnavailableText, contains('Widevine is not available'));
      expect(drmUnavailableText, contains("service's own app"));
      expect(drmUnavailableText.toLowerCase(), isNot(contains('netflix')));
    });
  });

  group('per-site DRM permission plumbing', () {
    test('global default Ask first reaches native as ask', () {
      expect(const SettingsState().siteDrm, 'Ask first');
      expect(
        SitePolicySnapshot.fromSettings(const SettingsState())['drm'],
        'ask',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteDrm: 'Blocked'),
        )['drm'],
        'block',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteDrm: 'Allowed'),
        )['drm'],
        'allow',
      );
    });

    test('drm is askable and a per-site override round-trips', () {
      expect(SitePolicySnapshot.askable, contains('drm'));
      final raw = siteOverrideSet('', 'example.com', 'drm', 'allow');
      expect(siteOverrideValue(raw, 'www.example.com', 'drm'), 'allow');
    });

    test('site sheet lists DRM with the other permissions', () {
      expect(SiteInfoRules.permissions.map((p) => p.key), contains('drm'));
    });
  });

  group('DRM prompt wording', () {
    test('available: plain ask + identifier warning, Allow offered', () {
      final p = PermissionPromptListener.drmPrompt(
        host: 'example.com',
        kinds: const ['drm'],
        tabKind: 'standard',
        drmAvailable: true,
      )!;
      expect(p.title, 'Allow protected video?');
      expect(p.body, contains('example.com wants to play protected (DRM)'));
      expect(p.body, contains('device identifier'));
      expect(p.canAllow, isTrue);
    });

    test('Tor/private: extra linking warning', () {
      for (final kind in ['tor', 'private']) {
        final p = PermissionPromptListener.drmPrompt(
          host: 'example.com',
          kinds: const ['drm'],
          tabKind: kind,
          drmAvailable: true,
        )!;
        expect(p.body, contains('could link the video to this phone'));
      }
    });

    test('unavailable: explanation only, no Allow', () {
      final p = PermissionPromptListener.drmPrompt(
        host: 'example.com',
        kinds: const ['drm'],
        drmAvailable: false,
      )!;
      expect(p.title, 'Protected video unavailable');
      expect(p.body, drmUnavailableText);
      expect(p.canAllow, isFalse);
    });

    test('other permissions keep the generic prompt', () {
      expect(
        PermissionPromptListener.drmPrompt(
          host: 'example.com',
          kinds: const ['camera'],
        ),
        isNull,
      );
      expect(
        PermissionPromptListener.drmPrompt(
          host: 'example.com',
          kinds: const ['drm', 'camera'],
          drmAvailable: false,
        ),
        isNull,
      );
    });
  });

  group('native wiring (source checks)', () {
    String read(String p) => File(p).readAsStringSync();
    const kt = 'android/app/src/main/kotlin/org/oxide/browser';

    test('EME prefs pinned, approval required, Widevine visible', () {
      final g = read('$kt/GeckoEngine.kt');
      expect(g, contains('"media.eme.enabled"'));
      expect(g, contains('"media.mediadrm-widevinecdm.visible"'));
      expect(g, contains('"media.eme.require-app-approval"'));
      expect(g, contains('PERMISSION_MEDIA_KEY_SYSTEM_ACCESS -> "drm"'));
      // Stored Allow must not carry into Tor/private: drm is sensitive.
      expect(g, contains('"notifications", "drm"'));
      expect(g, contains('"drmAvailable" to DrmSupport.isAvailable()'));
    });

    test('MediaDrm probe reads no identifier', () {
      final d = read('$kt/DrmSupport.kt');
      expect(d, contains('MediaDrm.isCryptoSchemeSupported'));
      expect(d, contains('edef8ba9-79d6-4ace-a3c8-27dcd51d21ed'));
      expect(d, isNot(contains('DEVICE_UNIQUE_ID')));
      expect(d, isNot(contains('deviceUniqueId')));
      expect(d, isNot(contains('systemId')));
      expect(read('$kt/MainActivity.kt'), contains('"getDrmSupport"'));
    });
  });

  group('new strings translated x15', () {
    const keys = [
      'Widevine is not available on this phone.',
      'Widevine is available on this phone.',
      'Widevine {0} on this phone',
      'Checking Widevine on this phone...',
      'Security level: {0}',
      'Widevine version: {0}',
      'Copy protection (HDCP): {0}',
      'Allow protected video?',
      'Protected video unavailable',
      '{0} wants to play protected (DRM) video.',
    ];
    test('every language resolves, none falls back to English', () {
      for (final lang in AppLanguage.values) {
        if (lang == AppLanguage.english) continue;
        AppStrings.current = lang;
        for (final k in keys) {
          expect(AppStrings.tr(k), isNot(k), reason: '$lang: $k');
        }
      }
      AppStrings.current = AppLanguage.english;
    });
  });

  // ---- Screenshots (goldens) ----
  Future<void> pumpSheet(
    WidgetTester tester,
    DrmSupport support,
    String golden,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    var shown = true;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'GoogleSansFlex'),
          home: Scaffold(
            backgroundColor: const Color(0xFF171310),
            // Harness button hides itself on tap so it cannot ghost
            // through the glass sheet in the screenshot.
            body: StatefulBuilder(
              builder: (context, setState) {
                return Center(
                  child: shown
                      ? ElevatedButton(
                          onPressed: () {
                            setState(() => shown = false);
                            showDrmSheet(
                              context,
                              supportOverride: () async => support,
                            );
                          },
                          child: const Text('open'),
                        )
                      : const SizedBox.shrink(),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$golden'),
    );
  }

  testWidgets('golden: DRM sheet, Widevine L1 on this phone', (tester) async {
    await pumpSheet(
      tester,
      const DrmSupport(
        available: true,
        securityLevel: 'L1',
        version: '16.0.0',
        maxHdcpLevel: 'HDCP-2.3',
      ),
      'drm_sheet_l1.png',
    );
    expect(find.text('Widevine L1 on this phone'), findsOneWidget);
    expect(find.text('Ask first'), findsOneWidget);
    expect(
      find.textContaining('never removes or bypasses DRM'),
      findsOneWidget,
    );
  });

  testWidgets('golden: DRM sheet, Widevine unavailable', (tester) async {
    await pumpSheet(
      tester,
      const DrmSupport(available: false),
      'drm_sheet_unavailable.png',
    );
    expect(
      find.text('Widevine is not available on this phone.'),
      findsOneWidget,
    );
    // Settings has no site: the "this site" error belongs to the prompt.
    expect(find.textContaining('This site needs'), findsNothing);
  });

  testWidgets('golden: site sheet with DRM permission row', (tester) async {
    tester.view.physicalSize = const Size(1080, 3600);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'GoogleSansFlex'),
          home: Scaffold(
            backgroundColor: const Color(0xFF171310),
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SiteInfoSheet(
                tab: const TabModel(
                  id: 't',
                  title: 'Example',
                  url: 'https://www.example.com/watch',
                  displayHost: 'www.example.com',
                ),
                loadCertificate: () async => {
                  'ok': true,
                  'cert': {
                    'issuedTo': 'example.com',
                    'issuedBy': 'Test CA',
                    'validUntil': 1893456000000,
                    'coveredDomains': ['example.com'],
                  },
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Protected content (DRM)'), findsOneWidget);
    await expectLater(
      find.byType(SiteInfoSheet),
      matchesGoldenFile('goldens/drm_site_sheet.png'),
    );
  });

  Future<void> pumpPrompt(
    WidgetTester tester, {
    required bool available,
    required String golden,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final events = StreamController<Map<String, dynamic>>();
    final answers = <bool>[];
    final listener = PermissionPromptListener(
      events: events.stream,
      respond: (id, allow) async => answers.add(allow),
      isPrivateLocked: () => false,
    );
    addTearDown(listener.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorKey: oxideNavigatorKey,
          theme: ThemeData(fontFamily: 'GoogleSansFlex'),
          home: const Scaffold(backgroundColor: Color(0xFF171310)),
        ),
      ),
    );
    events.add({
      'id': 7,
      'host': 'example.com',
      'kinds': ['drm'],
      'tabId': 't',
      'tabKind': 'standard',
      'foreground': true,
      'drmAvailable': available,
    });
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$golden'),
    );
    // Dismiss as Block/OK; native must be answered false either way.
    await tester.tap(find.text(available ? 'Block' : 'OK'));
    await tester.pumpAndSettle();
    expect(answers, [false]);
    await events.close();
  }

  testWidgets('golden: DRM permission prompt', (tester) async {
    await pumpPrompt(tester, available: true, golden: 'drm_prompt.png');
  });

  testWidgets('golden: DRM unavailable prompt, no Allow', (tester) async {
    await pumpPrompt(
      tester,
      available: false,
      golden: 'drm_prompt_unavailable.png',
    );
  });
}
