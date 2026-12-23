import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/services/anti_fingerprint.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  const kt = 'android/app/src/main/kotlin/org/oxide/browser';

  group('Tor & DNS leak hardening', () {
    test('route.js: tabless private/unknown requests fail closed while a Tor tab is open (OX-033)', () {
      final route = _read(
        'android/app/src/main/assets/oxide_tor_route/route.js',
      );
      expect(
        route,
        contains(
          // OX-163 strengthened this: direct only when no Tor tab is open AND
          // no Tor re-registration is outstanding after a background restart.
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

    test('TabManager never restores raw SessionState for Kind.TOR', () {
      final tabs = _read('$kt/TabManager.kt');
      expect(
        tabs,
        contains(
          'val saved = if (tab.kind == Kind.TOR) null else tab.savedState',
        ),
      );
    });

    test('FilterDownloader supports Tor SOCKS proxy and blocks loopback/private hosts', () {
      final fd = _read('$kt/FilterDownloader.kt');
      final main = _read('$kt/MainActivity.kt');
      expect(fd, contains('proxy: java.net.Proxy? = null'));
      expect(fd, contains('conn.instanceFollowRedirects = false'));
      expect(fd, contains('host == "localhost"'));
      expect(main, contains('if (viaTor && proxy == null)'));
    });

    test(
      'GeckoEngine blocks AMO store install links and app links from Tor tabs',
      () {
        final engine = _read('$kt/GeckoEngine.kt');
        expect(
          engine,
          contains(
            'onEvent(mapOf("type" to "blocked_scheme", "scheme" to "addon", "tabId" to traceTab',
          ),
        );
        expect(
          engine,
          contains(
            // OX-158: private tabs and any Tor-active state are refused too.
            'if (isTor || privateSession() || TorRouteExtension.isTorActive() || OxideNativeFlags.blockDeepLinks)',
          ),
        );
      },
    );

    test('OnionLocation and CnameResolver re-check Tor/DoH inside worker execution', () {
      final onion = _read('$kt/OnionLocation.kt');
      final cname = _read('$kt/CnameResolver.kt');
      expect(
        onion,
        contains('if (TorRouteExtension.isTorActive()) return@execute'),
      );
      expect(
        cname,
        contains(
          'if (TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns) throw Suppressed()', // OX-158
        ),
      );
    });
  });

  group('Native security & Burn-on-Exit hardening', () {
    test('AppLinks never starts the parsed intent:// URI; it builds a fresh VIEW intent', () {
      final appLinks = _read('$kt/AppLinks.kt');
      expect(
        appLinks,
        contains('val intent = Intent(Intent.ACTION_VIEW, data).apply {'),
      );
      expect(appLinks, contains('addCategory(Intent.CATEGORY_BROWSABLE)'));
      expect(appLinks, isNot(contains('startActivity(parsed)')));
    });

    test(
      'BurnManager.wipeWebData wipes private/Tor contexts and stops Tor',
      () {
        final burn = _read('$kt/BurnManager.kt');
        expect(
          burn,
          contains(
            'fun wipeWebData(context: Context, done: (List<String>) -> Unit = {}) = wipeAllOnExit(context, done)',
          ),
        );
        expect(
          burn,
          contains(
            'TabManager.closeTabs({ it.kind != TabManager.Kind.NORMAL }, listOf(TabManager.PRIVATE_CONTEXT_ID))',
          ),
        );
      },
    );

    test('MainActivity offloads VaultTransfer PBKDF2 off main thread and prevents ExternalLaunch leaks', () {
      final main = _read('$kt/MainActivity.kt');
      final burnSupport = _read('$kt/BurnSupport.kt');
      expect(burnSupport, contains('fun cancelOne()'));
      expect(main, contains('ExternalLaunch.cancelOne()'));
      expect(
        main,
        contains(
          'val out = runCatching { VaultTransfer.encrypt(text, pass) }.getOrNull()',
        ),
      );
      expect(main, contains('val plain = VaultTransfer.decrypt(blob, pass)'));
    });

    test('AddonManager auto-approval needs a live single-use token bound to the exact ID', () {
      final addons = _read('$kt/AddonManager.kt');
      final ublock = _read('$kt/UBlockExtension.kt');
      expect(
        addons,
        contains('consumeAutoApprove(extension.id)?.let { token ->'),
      );
      expect(
        ublock,
        contains(
          'AddonManager.beginAutoApprove(setOf(ID), privateAccess = true)',
        ),
      );
    });

    test('icons.js blocks SSRF to loopback/private IPs and logins.js verifies origin', () {
      final icons = _read('android/app/src/main/assets/oxide_icons/icons.js');
      final logins = _read(
        'android/app/src/main/assets/oxide_logins/logins.js',
      );
      expect(
        icons,
        contains('if (isPrivateHostName(u.hostname)) return null;'),
      );
      expect(logins, contains('msg.origin !== window.location.origin'));
    });
  });

  group('Flutter lifecycle & UI bug fixes', () {
    test('BrowserScreen attaches manager callbacks unconditionally and avoids popped dialog contexts', () {
      final screen = _read('lib/screens/browser_screen.dart');
      expect(screen, contains('void _attachManagerCallbacks()'));
      expect(
        screen,
        contains('Navigator.of(\n          this.context,\n        ).push('),
      );
      expect(
        screen,
        contains(
          'OxidePageRoute<void>(builder: (_) => const SiteSettingsPage())',
        ),
      );
      // Downloads opens via _openDownloads on this screen's own context
      // after the menu pops, never on the popped menu's context.
      expect(
        screen,
        contains(
          'onOpenDownloads: () {\n          Navigator.pop(context);\n          _openDownloads();',
        ),
      );
    });

    test(
      'OnboardingScreen provides a skip fallback (add-ons install later, never blocking)',
      () {
        final onboarding = _read('lib/screens/onboarding_screen.dart');
        expect(onboarding, contains("ValueKey('onboarding-skip')"));
        expect(onboarding, contains('Future<void> _finish('));
        // Plain-language cleanup: no add-on install step to skip any more.
        expect(onboarding, isNot(contains('onboarding-skip-addons')));
      },
    );

    test('PlatformService and BrowserShell handle burnFinished', () {
      final ps = _read('lib/services/platform_service.dart');
      final shell = _read('lib/screens/browser_shell.dart');
      expect(ps, contains("if (call.method == 'burnFinished')"));
      expect(shell, contains('burnFinishedSignal'));
    });
  });

  group('SyncTransport & release signing hardening', () {
    test(
      'SyncTransport uses bounded pool, AAD, replay protection, and key wiping',
      () {
        final sync = _read('$kt/SyncTransport.kt');
        expect(sync, contains('ThreadPoolExecutor(4, 8'));
        expect(sync, isNot(contains('newCachedThreadPool')));
        expect(sync, contains('cipher.updateAAD(SYNC_AAD)'));
        expect(sync, contains('seenNonces'));
        expect(sync, contains('spec.clearPassword()'));
        expect(sync, contains('key.fill(0)'));
      },
    );

    test(
      'build.gradle supports optional keystore.properties for release signing',
      () {
        final gradle = _read('android/app/build.gradle');
        expect(gradle, contains('keystore.properties'));
        expect(gradle, contains('signingConfigs.release'));
      },
    );
  });

  group('Brave-parity feature completions', () {
    test('GeckoPageEvent parses fullscreen and blockedHost events', () {
      final ev = GeckoPageEvent.fromRaw({
        'tabId': 't1',
        'type': 'fullscreen',
        'on': true,
        'blockedHost': 'tracker.example',
      });
      expect(ev.fullscreen, isTrue);
      expect(ev.blockedHost, 'tracker.example');
    });

    test('BrowserScreen routes fullscreen events to immersive mode', () {
      final screen = _read('lib/screens/browser_screen.dart');
      expect(screen, contains("case 'fullscreen':"));
      expect(screen, contains('SystemUiMode.immersiveSticky'));
      expect(screen, contains('final hideChrome = _fullscreen;'));
    });

    test('BrowserNotifier tracks per-tab blocked hosts and clears on close/navigate', () {
      final n = BrowserNotifier();
      final id = n.state.activeStandardTabId!;
      n.recordTabBlocked(id, blockedHost: 'ads.example');
      n.recordTabBlocked(id, blockedHost: 'metrics.example');
      expect(n.blockedHostsForTab(id), ['metrics.example', 'ads.example']);
      n.navigateTab(id, 'https://example.org');
      expect(n.blockedHostsForTab(id), isEmpty);
    });

    test('SitePolicy and ShieldPopover include per-site Autoplay and Pop-ups controls', () {
      expect(kOverrideKeys.contains('popups'), isTrue);
      const s = SettingsState();
      expect(siteAutoplayAllowed(s, 'example.com'), isFalse);
      expect(sitePopupsBlocked(s, 'example.com'), isTrue);
      final withOverrides = s.copyWith(
        siteOverridesJson: siteOverrideSet(
          siteOverrideSet('{}', 'example.com', 'autoplay', 'allow'),
          'example.com',
          'popups',
          'allow',
        ),
      );
      expect(siteAutoplayAllowed(withOverrides, 'example.com'), isTrue);
      expect(sitePopupsBlocked(withOverrides, 'example.com'), isFalse);
      final popover = _read('lib/widgets/shield_popover.dart');
      // Chips are labelled plainly now (no trailing colon in the label).
      expect(popover, contains("'Autoplay',"));
      expect(popover, contains("'Pop-ups',"));
    });

    test('OverflowMenuSheet and BrowserScreen wire in-page password autofill picker', () {
      final menu = _read('lib/widgets/overflow_menu_sheet.dart');
      final screen = _read('lib/screens/browser_screen.dart');
      final wvp = _read('lib/state/webview_provider.dart');
      expect(menu, contains('onFillPassword'));
      expect(menu, contains("'Fill password'"));
      expect(screen, contains('_fillPasswordFromVault'));
      expect(screen, contains('_showLoginPickerSheet'));
      expect(
        wvp,
        contains('manager.onMultipleLogins?.call(tabId, site, matches)'),
      );
    });

    test(
      'DataStore persists standard session tabs only when burnOnExit is false',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        SharedPreferences.setMockInitialValues({'burn_on_exit': false});
        await DataStore.saveSessionTabs([
          {'url': 'https://example.com', 'title': 'Example', 'active': true},
        ], burnOnExit: false);
        final loaded = await DataStore.sessionTabs();
        expect(loaded.burnOnExit, isFalse);
        expect(loaded.tabs.length, 1);
        expect(loaded.tabs.first['url'], 'https://example.com');

        await DataStore.saveSessionTabs([
          {'url': 'https://example.com', 'title': 'Example'},
        ], burnOnExit: true);
        final cleared = await DataStore.sessionTabs();
        expect(cleared.tabs, isEmpty);
      },
    );
  });

  group('Part 1 privacy & Tor hardening', () {
    test('BounceTracking keeps the baseline seed list; bounce clears site storage only, never redirect-hop cookies', () {
      final bounce = _read('$kt/BounceTracking.kt');
      final gecko = _read('$kt/GeckoEngine.kt');
      expect(bounce, contains('"doubleclick.net"'));
      expect(bounce, isNot(contains('"t.co"')));
      expect(bounce, isNot(contains('"l.facebook.com"')));
      expect(bounce, isNot(contains('"go.redirectingat.com"')));
      expect(
        gecko,
        contains('clearDataFromBaseDomain(baseDomain, DOM_STORAGE_FLAG)'),
      );
      expect(gecko, isNot(contains('redirectHops')));
      expect(gecko, isNot(contains('clearHostBounceData')));
    });

    test(
      'CookieBlocking.crossSiteTrackers maps distinctly to reject_trackers',
      () {
        final mgr = _read('lib/services/webview_manager.dart');
        final shield = _read('$kt/ShieldExtension.kt');
        expect(mgr, contains("CookieBlocking.crossSiteTrackers => 'trackers'"));
        expect(shield, contains('"trackers" -> "reject_trackers"'));
        expect(shield, contains('"all" -> "reject_all"'));
      },
    );

    test('AntiFingerprintConfig differentiates Force Proxy Only vs Disable Non-Proxied UDP', () {
      final relay = AntiFingerprintConfig.webRtcScriptFor(
        'Disable Non-Proxied UDP',
      );
      final strict = AntiFingerprintConfig.webRtcScriptFor('Force Proxy Only');
      expect(AntiFingerprintConfig.webRtcScriptFor('Default'), isEmpty);
      expect(relay, isNotEmpty);
      expect(strict, isNotEmpty);
      expect(strict, isNot(equals(relay)));
      expect(strict, contains('turns?:'));
      expect(strict, contains('enumerateDevices'));
    });

    test(
      'Strict DoH (TRR_MODE_ONLY) round-trips in JSON and wires to GeckoEngine',
      () {
        const s = SettingsState();
        expect(s.strictDns, isFalse);
        final enabled = s.copyWith(strictDns: true);
        final roundTrip = settingsStateFromJson(
          enabled.toJson(),
          const SettingsState(),
        );
        expect(roundTrip.strictDns, isTrue);

        final gecko = _read('$kt/GeckoEngine.kt');
        final flags = _read('$kt/NativeFlags.kt');
        final main = _read('$kt/MainActivity.kt');
        expect(flags, contains('var strictDns: Boolean = false'));
        expect(main, contains('call.argument<Boolean>("strictDns")'));
        expect(gecko, contains('TRR_MODE_ONLY'));
      },
    );

    test('CnameResolver looks up only over DoH, and only with encrypted DNS on and Tor off', () {
      final shield = _read('$kt/ShieldExtension.kt');
      final cname = _read('$kt/CnameResolver.kt');
      expect(
        shield,
        contains(
          'if (TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns) return null', // OX-158
        ),
      );
      expect(
        cname,
        contains(
          'if (TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns) throw Suppressed()', // OX-158
        ),
      );
      // DoH is the only path: no plain DNS socket ever leaves the device.
      expect(cname, contains('application/dns-message'));
      expect(cname, isNot(contains('DatagramSocket')));
    });

    test('TorrcBuilder validates IPv4 octets and port range, NavigationPolicy parses IPv6, TorProxyManager does not auto-restart', () {
      final torrc = _read('$kt/TorrcBuilder.kt');
      final nav = _read('$kt/NavigationPolicy.kt');
      final torMgr = _read('$kt/TorProxyManager.kt');
      expect(torrc, contains('isValidBridgeLine'));
      expect(torrc, contains('port !in 1..65535'));
      expect(
        torrc,
        contains('octets.any { (it.toIntOrNull() ?: -1) !in 0..255 }'),
      );
      expect(nav, contains('if (authority.startsWith("["))'));
      expect(torMgr, contains('handleUnexpectedStop'));
      expect(torMgr, isNot(contains('MAX_RECOVERY_ATTEMPTS')));
      expect(torMgr, isNot(contains('recoveryTask')));
    });
  });

  group('Part 2 core browser & UX features', () {
    test('SitePolicy persists desktop UA and bounded text zoom overrides', () {
      expect(kOverrideKeys.contains('desktop'), isTrue);
      expect(kOverrideKeys.contains('zoom'), isTrue);
      final withDesktopZoom = const SettingsState().copyWith(
        siteOverridesJson: siteOverrideSet(
          siteOverrideSet('{}', 'example.org', 'desktop', 'allow'),
          'example.org',
          'zoom',
          '130',
        ),
      );
      expect(siteDesktopOverride(withDesktopZoom, 'example.org'), isTrue);
      expect(siteZoomOverride(withDesktopZoom, 'example.org'), 130);

      // Invalid zoom outside 50..300 is dropped cleanly.
      final parsedBad = SitePolicySnapshot.parseOverrides(
        '{"example.org": {"zoom": "999"}}',
      );
      expect(parsedBad, isEmpty);
    });

    test(
      'ReaderArticle computes word count, reading time, and section headings',
      () {
        final article = ReaderArticle(
          title: 'Privacy Browser Design',
          byline: 'Oxide',
          host: 'example.org',
          blocks: [
            const ReaderBlock('h', 'Introduction'),
            ReaderBlock('p', List.filled(230, 'word').join(' ')),
            const ReaderBlock('h', 'Threat Model'),
            ReaderBlock('p', List.filled(220, 'token').join(' ')),
          ],
        );
        expect(article.wordCount, 456);
        expect(article.readingMinutes, 3);
        expect(article.headings.length, 2);
        expect(article.headings.first.heading, 'Introduction');
        expect(article.headings.last.blockIndex, 2);
      },
    );

    test('Curated extension directory, batch tab selection, autofill bar wired; no PiP menu', () {
      final extScreen = _read('lib/screens/extensions_screen.dart');
      final gridScreen = _read('lib/screens/tab_grid_screen.dart');
      final browser = _read('lib/screens/browser_screen.dart');
      final menu = _read('lib/widgets/overflow_menu_sheet.dart');
      final main = _read('$kt/MainActivity.kt');
      expect(extScreen, contains('ext_dark_reader_64.png'));
      expect(extScreen, contains('ext_consent_o_matic_64.png'));
      expect(gridScreen, contains('_toggleSelectAll'));
      expect(gridScreen, contains('_bookmarkSelected'));
      expect(browser, contains('_buildAutofillBar'));
      // PiP removed entirely: no menu row, no Dart entry, no native handler.
      expect(browser, isNot(contains('_enterPictureInPicture')));
      expect(menu, isNot(contains("'Picture-in-Picture'")));
      expect(main, isNot(contains('"enterPip"')));
    });
  });

  group('PageScript resilience, Onboarding single-shell, and Material ListTile sheets', () {
    test('pagescripts.js registration watchdog keeps the queue moving [source pin]', () {
      for (final p in [
        'android/app/src/main/assets/oxide_pagerules/pagescripts.js',
        'android/app/src/main/assets/oxide_tweaks/pagescripts.js',
      ]) {
        final js = _read(p);
        expect(js, contains('var REGISTER_WATCHDOG_MS = 3000;'));
        expect(js, contains('Promise.race([registration, watchdog])'));
        expect(js, contains('var guard = new Promise('));
        expect(js, contains('var acked = false;'));
      }
      expect(
        _read('tools/pagescripts_watchdog_check.js'),
        contains(r'registers=${h.registers.length}'),
      );
    });

    test(
      'pagescripts.js catches synchronous register errors and always acks',
      () {
        for (final p in [
          'android/app/src/main/assets/oxide_pagerules/pagescripts.js',
          'android/app/src/main/assets/oxide_tweaks/pagescripts.js',
        ]) {
          final js = _read(p);
          expect(js, contains('try {'));
          expect(js, contains('catch (e) {'));
          expect(js, contains('ack(ok);'));
        }
      },
    );

    test(
      'OnboardingScreen checks for OxideApp ancestor before pushReplacement',
      () {
        final ob = _read('lib/screens/onboarding_screen.dart');
        expect(ob, contains('findAncestorWidgetOfExactType<OxideApp>()'));
      },
    );

    test(
      'Home SpeedDial and TabGrid menus wrap ListTile sheets in Material',
      () {
        final home = _read('lib/screens/home_screen.dart');
        final grid = _read('lib/screens/tab_grid_screen.dart');
        // Home sheets go through OxideGlassSheet, which wraps its child in
        // a transparent Material (ListTile ink needs a Material ancestor).
        expect(home, contains('OxideGlassSheet('));
        final glass = _read('lib/widgets/oxide_glass.dart');
        expect(glass, contains('type: MaterialType.transparency'));
        expect(grid, contains('child: Material('));
      },
    );

    testWidgets(
      'settings_kit pickOption and pickEnumOption render ListTiles inside Material cleanly',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      onPressed: () =>
                          pickOption(context, 'Opt', ['A', 'B'], 'A', (_) {}),
                      child: const Text('PickOpt'),
                    ),
                    TextButton(
                      onPressed: () => pickEnumOption<TabKind>(
                        context,
                        'Mode',
                        TabKind.values,
                        TabKind.standard,
                        (v) => v.name,
                        (_) {},
                      ),
                      child: const Text('PickEnum'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('PickOpt'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('B'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('PickEnum'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('privateTab'));
        await tester.pumpAndSettle();
      },
    );
  });

  group('Audit fixes (19 Dec 2026)', () {
    test('[source pin] Tor never restarts itself automatically; a stop clears the proxy and fails waiting starts', () {
      final tor = _read('$kt/TorProxyManager.kt');
      expect(tor, isNot(contains('recoveryTask')));
      expect(tor, isNot(contains('auto_recovery')));
      expect(tor, contains('clearProxy { }'));
      expect(tor, contains('failStart(reason)'));
    });

    test('[source pin] the page-load gate waits for page-script extensions (restored gating)', () {
      final pse = _read('$kt/PageScriptExtension.kt');
      expect(pse, contains('fun gate(action: () -> Unit) {'));
      expect(pse, contains('rules.whenReady(step)'));
      expect(pse, contains('tweaks.whenReady(step)'));
    });

    test(
      '[source pin] CnameResolver uses transaction id 0 over DoH (RFC 8484)',
      () {
        final cname = _read('$kt/CnameResolver.kt');
        expect(cname, contains('buildQuery(0, host)'));
        expect(cname, isNot(contains('SecureRandom')));
      },
    );

    test('[source pin] FilterDownloader refuses private literals and checks every redirect hop', () {
      final fd = _read('$kt/FilterDownloader.kt');
      expect(fd, contains('fun isPrivateHost('));
      expect(
        fd,
        contains(
          'val mapped = bytes.take(10).all { it.toInt() == 0 } && b(10) == 0xFF && b(11) == 0xFF',
        ),
      );
      expect(fd, contains('(b(0) == 100 && b(1) in 64..127)'));
      expect(fd, contains('instanceFollowRedirects = false'));
      expect(fd, contains('MAX_REDIRECTS'));
      expect(fd, contains('Redirect refused: \$it'));
      expect(
        fd,
        isNot(contains('Redirects are not allowed for filter lists.')),
      );
      expect(fd, isNot(contains('startsWith("10.")')));
    });

    test(
      '[source pin] icons.js uses one private-host check for the icon fetch',
      () {
        final js = _read('android/app/src/main/assets/oxide_icons/icons.js');
        expect(js, contains('function isPrivateHostName('));
        expect(js, contains('function isPrivateIpv4('));
        expect(js, contains('function validatedIconUrl('));
        expect(js, contains('if (isPrivateHostName(u.hostname)) return null;'));
        expect(js, isNot(contains('(fe80|fc|fd)')));
      },
    );

    test('[source pin] SyncTransport keeps replay ids for the whole window, not for one round', () {
      final sync = _read('$kt/SyncTransport.kt');
      expect(sync, contains('ConcurrentHashMap<String, Long>()'));
      expect(sync, contains('if (seenNonces.containsKey(ivTag)) return null'));
      expect(
        sync,
        contains(
          'seenNonces.entries.removeIf { now - it.value > REPLAY_WINDOW_MS }',
        ),
      );
      expect(sync, isNot(contains('seenNonces.clear()')));
    });

    test('[source pin] a WEB_SEARCH intent uses the default search engine, not a fixed site', () {
      final main = _read('$kt/MainActivity.kt');
      expect(main, isNot(contains('duckduckgo.com/?q=')));
      expect(main, contains('"takeWebSearch" ->'));
      expect(main, contains('enqueuePending(pendingWebSearches, query)'));
      final shell = _read('lib/screens/browser_shell.dart');
      expect(shell, contains('_stashedWebSearch ??'));
      expect(
        shell,
        contains('await PlatformService.instance.takeWebSearch();'),
      );
      expect(
        shell.indexOf('instance.takeWebSearch()'),
        lessThan(shell.indexOf('instance.takeExternalLink()')),
      );
      expect(
        _read('lib/services/platform_service.dart'),
        contains("_invoke('takeWebSearch')"),
      );
    });

    test('[source pin] a burn-on-exit wipe waits for an external screen and is checked again, never dropped', () {
      final main = _read('$kt/MainActivity.kt');
      expect(main, contains('burn on exit deferred: external screen open'));
      expect(main, contains('main.postDelayed(this, BURN_RECHECK_MS)'));
      expect(main, contains('private val BURN_RECHECK_MS = 5_000L'));
      expect(
        main,
        isNot(contains('burn on exit skipped: external screen open')),
      );
    });

    test(
      '[source pin] site text zoom is applied only to the tab on screen',
      () {
        final screen = _read('lib/screens/browser_screen.dart');
        final guard = screen.indexOf('if (shownTabId != tab.id) return;');
        expect(guard, greaterThan(-1));
        expect(
          screen.indexOf('final zoomOv = host.isEmpty'),
          greaterThan(guard),
        );
      },
    );

    test('[Dart unit] session tabs follow the Burn on Exit default (off) when no value is saved', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final loaded = await DataStore.sessionTabs();
      expect(loaded.burnOnExit, isFalse);
    });
  });
}
