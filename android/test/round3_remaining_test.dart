// Round 3 items 2, 3, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 17, 19, 20, 28, 29.
// [Dart unit]: pure Dart, no GeckoView, no device. [source pin]: text checks on the native and Dart files.
// Nothing here runs the native code. Device behaviour is listed in AUDIT.md under device checks.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/services/burn_delay.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/services/ublock_state.dart';

String _read(String path) => File(path).readAsStringSync();

String _between(String src, String start, String end) {
  final a = src.indexOf(start);
  expect(a, isNonNegative, reason: 'missing $start');
  final b = src.indexOf(end, a + start.length);
  expect(b, greaterThan(a), reason: 'missing $end after $start');
  return src.substring(a, b);
}

void main() {
  const kt = 'android/app/src/main/kotlin/org/oxide/browser';

  group('item 17a: speed dials from a peer are normalised', () {
    test('[Dart unit] a dial with no id, initial or colour gets all three', () {
      final d = SyncEngine.normaliseSpeedDial({
        'url': 'https://example.org/',
        'title': 'Example',
      });
      expect(d, isNotNull);
      expect(d!['id'], isNotEmpty);
      expect(d['initial'], 'E');
      expect(d['color'], isA<int>());
      expect(d['pinned'], isFalse);
    });

    test('[Dart unit] a dial with a non-web URL is dropped', () {
      expect(
        SyncEngine.normaliseSpeedDial({
          'url': 'javascript:alert(1)',
          'title': 'x',
        }),
        isNull,
      );
      expect(
        SyncEngine.normaliseSpeedDial({'url': 'file:///etc/passwd'}),
        isNull,
      );
    });

    test('[Dart unit] a wrong-typed colour falls back to the default, it does not throw', () {
      final d = SyncEngine.normaliseSpeedDial({
        'url': 'https://a.example/',
        'title': 'A',
        'color': 'red',
        'id': 7,
      });
      expect(d, isNotNull);
      expect(d!['color'], isA<int>());
      expect(d['id'], isA<String>());
    });

    test('[Dart unit] merge applies the normalised dials, not the raw peer entries', () {
      final peer = SyncPeer(
        types: {SyncTypes.speedDial},
        bookmarks: const [],
        speedDials: [
          {'url': 'https://new.example/', 'title': 'New'},
          {'url': 'nope', 'title': 'bad'},
        ],
        settings: null,
        settingsAt: 0,
        tabs: const [],
      );
      final plan = SyncEngine.plan(
        peer: peer,
        localTypes: {SyncTypes.speedDial},
        localBookmarks: const [],
        localSpeedDials: const [],
        localSettingsAt: 0,
      );
      expect(plan.speedDials.length, 1);
      expect(plan.speedDials.single['initial'], 'N');
    });
  });

  group('item 17b: only allowlisted settings are taken from a peer', () {
    test('[Dart unit] the four URL and rule settings and the three policy settings are not on the allowlist', () {
      for (final key in [
        'searxngUrl',
        'customSearchUrl',
        'customFilterUrls',
        'customRules',
        'burnOnExit',
        'webrtcPolicy',
        'encryptedDnsProvider',
      ]) {
        expect(SyncTypes.settingsAllowed.contains(key), isFalse, reason: key);
      }
    });

    test('[Dart unit] a peer payload that carries those keys does not change them on parse', () {
      final payload = SyncEngine.buildPayload(
        types: {SyncTypes.settings},
        bookmarks: const [],
        speedDials: const [],
        settings: {
          'shieldLevel': 'standard',
          'searxngUrl': 'https://evil.example/?q=',
          'customRules': '||tracker.example^',
          'burnOnExit': false,
          'webrtcPolicy': 'off',
          'encryptedDnsProvider': 'other',
          'customFilterUrls': 'https://evil.example/list.txt',
          'customSearchUrl': 'https://evil.example/',
        },
        settingsAt: 5,
        tabs: const [],
        now: 1,
      );
      final peer = SyncEngine.parse(payload);
      expect(peer, isNotNull);
      final s = peer!.settings!;
      expect(s['shieldLevel'], 'standard');
      for (final key in [
        'searxngUrl',
        'customRules',
        'burnOnExit',
        'webrtcPolicy',
        'encryptedDnsProvider',
        'customFilterUrls',
        'customSearchUrl',
      ]) {
        expect(s.containsKey(key), isFalse, reason: key);
      }
    });
  });

  group('item 17c: legacy keys do not overwrite the JSON payload', () {
    test('[source pin] settings load consults the JSON payload before each legacy key', () {
      final src = _read('lib/state/settings_provider.dart');
      final body = _between(
        src,
        '  Future<void> _load({',
        '\n  /// True when the saved JSON payload',
      );
      expect(body, contains("_jsonHas(rawJson, 'defaultEngine')"));
      expect(body, contains("_jsonHas(rawJson, 'burnOnExit')"));
      expect(body, contains("_jsonHas(rawJson, 'shieldLevel')"));
      expect(body, contains("_jsonHas(rawJson, 'hasCompletedOnboarding')"));
      expect(
        body,
        contains('final engineName = jsonSaysEngine ? null : prefs.getString(engineKey);'),
      );
    });
  });

  group('item 29: uBlock state line', () {
    test('[Dart unit] each state has a plain line, and offline says so', () {
      for (final s in UblockState.values) {
        expect(ublockStateLine(s), isNotEmpty);
      }
      expect(ublockStateLine(UblockState.offline), contains('offline'));
      expect(
        ublockStateLine(UblockState.missing),
        contains('On by default'),
      );
      expect(
        ublockStateLine(UblockState.installed),
        isNot(contains('not installed')),
      );
    });

    test('[source pin] the uBlock id is the same one native uses', () {
      expect(kUblockId, 'uBlock0@raymondhill.net');
      final native = _read('$kt/UBlockExtension.kt');
      expect(native, contains('uBlock0@raymondhill.net'));
    });

    test('[source pin] the retry checks the network before it installs, and the install checks list() first', () {
      final dart = _read('lib/services/ublock_state.dart');
      final online = dart.indexOf('await networkOnline()');
      final install = dart.indexOf('installUblockFromStore()');
      expect(online, isNonNegative);
      expect(
        install,
        greaterThan(online),
        reason: 'network is checked before the install',
      );
      final native = _read('$kt/UBlockExtension.kt');
      expect(native, contains('fun installIfMissing'));
      expect(
        native.indexOf('webExtensionController.list()'),
        lessThan(native.indexOf('installFromStore(')),
      );
      expect(_read('$kt/AddonBridge.kt'), contains('"networkOnline"'));
    });

    test(
      '[source pin] the install source is unchanged: AMO, onboarding method',
      () {
        final native = _read('$kt/UBlockExtension.kt');
        expect(native, contains('INSTALLATION_METHOD_ONBOARDING'));
      },
    );

    test('[source pin] Extensions shows the uBlock state; Shield shows its '
        'uBlock group only while uBlock is activated', () {
      expect(
        _read('lib/screens/extensions_screen.dart'),
        contains('ublockStateLine('),
      );
      final settings = _read('lib/screens/settings_screen.dart');
      expect(settings, contains("const GroupLabel('uBlock Origin')"));
      expect(settings, contains('if (!state.isActivated)'));
      expect(settings, contains('_isUblockShieldIndexEntry'));
    });
  });

  group('item 3: burn-on-exit delay', () {
    test('[Dart unit] the three offered delays map to labels and back', () {
      expect(burnDelayChoices, {
        'Immediately': 0,
        '1 minute': 60000,
        '5 minutes': 300000,
      });
      expect(burnDelayLabel(0), 'Immediately');
      expect(burnDelayLabel(300000), '5 minutes');
      expect(
        burnDelayLabel(12345),
        '1 minute',
        reason: 'an unknown value shows the default',
      );
    });

    test('[source pin] native keeps only the three offered delays and defaults to 60 s', () {
      final main = _read('$kt/MainActivity.kt');
      expect(main, contains('listOf(0L, 60_000L, 300_000L)'));
      expect(
        _read('$kt/BurnManager.kt'),
        contains('DEFAULT_BURN_DELAY_MS = 60_000L'),
      );
    });

    test('[source pin] the background wipe is deferred, cancelled on resume, and skipped during an external screen', () {
      final main = _read('$kt/MainActivity.kt');
      final stop = _between(main, '    override fun onStop() {', '\n    }\n');
      expect(
        stop,
        isNot(contains('wipeWebData')),
        reason: 'no synchronous wipe in onStop',
      );
      expect(stop, contains('scheduleBurnOnExit()'));
      final sched = _between(
        main,
        'private fun scheduleBurnOnExit() {',
        '\n    private fun cancelBurnOnExit()',
      );
      expect(sched, contains('ExternalLaunch.active'));
      expect(sched, contains('main.postDelayed(task, delay)'));
      final resume = _between(
        main,
        '    override fun onResume() {',
        '\n    }\n',
      );
      expect(resume, contains('cancelBurnOnExit()'));
    });

    test('[source pin] the Settings screen offers the delay only while burn-on-exit is on', () {
      final src = _read('lib/screens/settings_screen.dart');
      expect(src, contains("title: 'Clear After'"));
      expect(src, contains('if (s.burnOnExit) ...['));
    });
  });

  group(
    'item 2: OnionLocation is skipped for PRIVATE and whenever Tor runs',
    () {
      test('[source pin] the check runs only for a non-private session with Tor off, and sends the origin only', () {
        final src = _read('$kt/GeckoEngine.kt');
        // OX-158: unified Tor-active check; Tor tabs excluded as well.
        expect(
          src,
          contains(
            '!isTor && !privateSession() && !TorRouteExtension.isTorActive()',
          ),
        );
        expect(src, contains('fun originOf('));
      });
    },
  );

  group('item 4 and 5: storage clears report success only after the call', () {
    test('[source pin] TabManager closes contexts through closeTabs and wipes each one', () {
      final src = _read('$kt/TabManager.kt');
      expect(src, contains('fun closeTabs('));
      expect(src, contains('wipeContext('));
      expect(src, contains('PRIVATE_CONTEXT_ID'));
    });

    test('[source pin] the container and context clears are not reported as an unfinished callback', () {
      final engine = _read('$kt/GeckoEngine.kt');
      expect(
        engine,
        contains('rt.storageController.clearDataForSessionContext(id)'),
      );
      expect(
        engine,
        isNot(contains('clearDataForSessionContext(id).accept')),
        reason: 'GeckoView 162 returns void here',
      );
      final tabs = _read('$kt/TabManager.kt');
      expect(
        tabs,
        isNot(contains('clearDataForSessionContext(contextId).accept')),
      );
    });

    test('[source pin] burnAll reports after every clear and stops Tor after the clears', () {
      final src = _read('$kt/BurnManager.kt');
      final body = _between(src, '    fun burnAll(', '\n    /**\n     * Wraps');
      expect(
        body.indexOf('clearSelected('),
        lessThan(body.indexOf('(tor ?: TorProxyManager.live)?.stop()')),
      );
    });
  });

  group('item 6: the notification Burn closes PRIVATE and TOR tabs, then stops the service', () {
    test('[source pin] the ACTION_BURN path calls burnSession with the live Tor manager and stops the service', () {
      final src = _read('$kt/BurnForegroundService.kt');
      expect(
        src,
        contains(
          'BurnManager.burnSession(applicationContext, TorProxyManager.live)',
        ),
      );
      expect(
        src,
        isNot(
          contains(
            'BurnManager.burnAll(applicationContext, TorProxyManager.live)',
          ),
        ),
      );
      expect(src, contains('stopSelf()'));
      expect(src, contains('START_NOT_STICKY'));
    });

    test('[source pin] a null intent (system restart) stops the service and is not sticky', () {
      final src = _read('$kt/BurnForegroundService.kt');
      final head = _between(
        src,
        'override fun onStartCommand(',
        'when (intent.action)',
      );
      expect(head, contains('if (intent == null)'));
      expect(head, contains('stopSelf()'));
    });
  });

  group('item 7: printing uses a unique file that is removed', () {
    test('[source pin] the print file is unique, removed at the end and at startup', () {
      final src = _read('$kt/GeckoPrint.kt');
      expect(src, contains('cleanStale('));
      expect(src, contains('onFinish'));
      expect(
        _read('$kt/MainActivity.kt'),
        contains('GeckoPrint.cleanStale(applicationContext)'),
      );
    });
  });

  group('item 10: page prompts are native dialogs that always complete', () {
    test('[source pin] every prompt type has a delegate method and the dialog uses the current Activity', () {
      final engine = _read('$kt/GeckoEngine.kt');
      for (final m in [
        'onAlertPrompt',
        'onButtonPrompt',
        'onTextPrompt',
        'onChoicePrompt',
        'onAuthPrompt',
        'onColorPrompt',
        'onDateTimePrompt',
        'onFilePrompt',
        'onBeforeUnloadPrompt',
        'onRepostConfirmPrompt',
        'onPopupPrompt',
      ]) {
        expect(engine, contains('override fun $m('), reason: m);
      }
      final prompts = _read('$kt/PagePrompts.kt');
      expect(prompts, contains('ActivityHolder.current()'));
      expect(prompts, contains('setOnDismissListener'));
      expect(prompts, contains('class Once'));
    });

    test(
      '[source pin] auth is answered without saving for PRIVATE and TOR',
      () {
        final engine = _read('$kt/GeckoEngine.kt');
        expect(engine, contains('memoryOnly = privateSession() || isolated()'));
      },
    );

    test(
      '[source pin] popups follow the site policy and are denied when blocked',
      () {
        final engine = _read('$kt/GeckoEngine.kt');
        expect(
          engine,
          contains(
            'SitePolicy.value(Uri.parse(currentUrl).host ?: "", "popups") == "block"',
          ),
        );
        expect(
          _read('lib/services/site_policy.dart'),
          contains("'popups': s.sitePopupsBlocked ? 'block' : 'allow'"),
        );
      },
    );
    test('[source pin] the file prompt completes on every path: pick, cancel, folder, no Activity, launch failure, Activity gone', () {
      final prompts = _read('$kt/PagePrompts.kt');
      final file = _between(prompts, 'fun file(', 'fun onFileResult(');
      // Folder prompts, a missing Activity and a failed launch dismiss the prompt.
      expect(file, contains('FilePrompt.Type.FOLDER'));
      expect(file, contains('done.complete(prompt.dismiss())'));
      expect(
        file,
        contains('takePendingFile()?.done?.complete(prompt.dismiss())'),
      );
      // The picker is an external screen, so burn-on-exit waits for it.
      expect(file, contains('ExternalLaunch.begin()'));
      expect(file, contains('startActivityForResult(intent, REQUEST_FILE)'));
      final result = _between(
        prompts,
        'fun onFileResult(',
        'fun cancelPendingFile(',
      );
      // A cancelled picker or an empty result dismisses; a pick confirms with the URIs.
      expect(
        result,
        contains('pending.done.complete(pending.prompt.dismiss())'),
      );
      expect(
        result,
        contains('pending.prompt.confirm(context, uris.toTypedArray())'),
      );
      // The Activity finishing answers a picker that is still open.
      // OX-107: activity finish cancels dialogs and the picker via cancelAll().
      expect(_read('$kt/MainActivity.kt'), contains('PagePrompts.cancelAll()'));
      expect(prompts, contains('fun cancelAll()'));
      expect(prompts, contains('cancelPendingFile()'));
      expect(
        _read('$kt/MainActivity.kt'),
        contains(
          'PagePrompts.onFileResult(applicationContext, resultCode, data)',
        ),
      );
    });
  });

  group('item 11: Android permission requests are answered', () {
    test('[source pin] onAndroidPermissionsRequest checks site policy, then asks, then grants or rejects', () {
      final src = _read('$kt/GeckoEngine.kt');
      final body = _between(
        src,
        'override fun onAndroidPermissionsRequest(',
        '\n            override fun onMediaPermissionRequest(',
      );
      expect(
        body.indexOf('SitePolicy.value(host, it)'),
        lessThan(body.indexOf('RuntimePermissions.ensure(')),
      );
      expect(body, contains('callback.grant()'));
      expect(body, contains('callback.reject()'));
    });
  });

  group('item 12: main-thread heartbeat', () {
    test(
      '[source pin] 500 ms period, 1.5 s stall, stage and pending count only',
      () {
        final src = _read('$kt/MainHeartbeat.kt');
        expect(src, contains('PERIOD_MS = 500L'));
        expect(src, contains('STALL_MS = 1500L'));
        expect(src, contains(r'"stall $gap ms'));
        expect(src, contains('pendingExt='));
        expect(
          src,
          isNot(contains('url')),
          reason: 'no address in the stall line',
        );
      },
    );

    test('[source pin] the heartbeat runs only in the foreground', () {
      final main = _read('$kt/MainActivity.kt');
      expect(main, contains('MainHeartbeat.start()'));
      expect(main, contains('MainHeartbeat.stop()'));
    });
  });

  group('item 13: shield snapshot and options', () {
    test('[source pin] rules are an immutable snapshot published through a volatile field', () {
      final src = _read('$kt/ShieldFilterEngine.kt');
      expect(src, contains('@Volatile\n    private var snapshot'));
      expect(src, contains('private class Snapshot('));
      expect(src, contains('loadBundledAsync('));
      expect(src, contains('oxide-shield-load'));
    });

    test('[source pin] third-party options are supported, and other options are skipped and counted', () {
      final src = _read('$kt/ShieldFilterEngine.kt');
      expect(src, contains('"third-party" -> sawThird = true'));
      expect(src, contains('"~third-party" -> sawFirst = true'));
      expect(src, contains('else -> supported = false'));
      expect(src, contains('skipped++'));
    });
  });

  group('item 14: TorProxyManager start completes every caller', () {
    test('[source pin] the start callbacks are a list, all completed, and a failed start tears down', () {
      final src = _read('$kt/TorProxyManager.kt');
      expect(src, contains('pendingResults'));
      expect(src, contains('fun failStart('));
      expect(src, contains('fun teardown('));
    });
  });

  group('item 15: flushPendingLoad clears its waiter on dispose', () {
    test('[source pin] dispose clears the pending URL and the waiter for this view', () {
      final src = _read('$kt/GeckoEngine.kt');
      expect(src, contains('TorRouteExtension.cancelWhenReady('));
      expect(src, contains('pendingUrl = null'));
    });
  });

  group('item 17d: sync transport is guarded and self-detects', () {
    test('[source pin] NSD calls are guarded and the pool-rejected socket is closed', () {
      final src = _read('$kt/SyncTransport.kt');
      expect(src, contains('RejectedExecutionException'));
      expect(src, contains('runCatching { s.close() }'));
      expect(src, contains('setAttribute("id", runId)'));
      expect(src, contains('if (id == runId) return'));
      expect(src, contains('// NSD refused the resolve'));
    });
  });

  group('item 17e: peer authentication status is reported', () {
    test('[source pin] the reply carries peersRejected and discovery, and Dart reads them', () {
      final src = _read('$kt/SyncTransport.kt');
      expect(src, contains('"peersRejected" to rejected.get()'));
      expect(src, contains('"discovery" to'));
      final dart = _read('lib/services/sync_service.dart');
      expect(dart, contains("res['peersRejected']"));
      expect(dart, contains("res['discovery']"));
      expect(
        _read('lib/screens/settings_screen.dart'),
        contains('not on this sync chain'),
      );
    });
  });

  group('item 19: thumbnails', () {
    test('[source pin] a result is kept only for the tab it was taken for, and an address change drops captures', () {
      final store = _read('lib/services/thumbnail_store.dart');
      expect(store, contains("if (r['tabId'] != tab.id) return;"));
      expect(store, contains('static void noteAddress('));
      expect(
        _read('lib/state/browser_provider.dart'),
        contains(
          'ThumbnailStore.noteAddress(\n      tabId,\n      url,\n    )',
        ),
      );
    });

    test(
      '[source pin] native snapshot names the requested tab in its reply',
      () {
        final src = _read('$kt/GeckoPageBridge.kt');
        expect(src, contains('"tabId" to tabId'));
        expect(src, contains('"no_view"'));
      },
    );

    test('[source pin] Private and Tor tabs are never captured, and a removed tab is never re-added', () {
      final store = _read('lib/services/thumbnail_store.dart');
      expect(store, contains('if (tab.kind.isPrivate) return'));
      expect(store, contains('identical(_tokens[tab.id], token)'));
    });
  });

  group('item 20: downloads', () {
    test('[source pin] staging is swept at startup, and a cancelled job creates no staging file', () {
      final src = _read('$kt/DownloadEngine.kt');
      expect(src, contains('fun sweepStaging('));
      expect(
        _read('$kt/MainActivity.kt'),
        contains('DownloadEngine.sweepStaging(applicationContext)'),
      );
      final run = _between(
        src,
        '    private fun run(ctx: Context, job: Job) {',
        '\n        if (job.segments.isEmpty())',
      );
      expect(run, contains('if (job.cancelled.get()) return'));
      expect(src, contains('if (job.cancelled.get()) job.staging?.delete()'));
    });

    test('[source pin] a blob: or data: address is refused as an unsupported scheme', () {
      final src = _read('$kt/MainActivity.kt');
      expect(
        src,
        contains(
          'if (!url.startsWith("https://") && !url.startsWith("http://")) {',
        ),
      );
      expect(src, contains('"reason" to "unsupported_scheme"'));
      expect(
        _read('lib/services/download_starter.dart'),
        contains("'unsupported_scheme'"),
      );
    });
  });

  group('item 28: boot log is a debug tool', () {
    test('[source pin] the boot log is gated behind BuildConfig.DEBUG', () {
      expect(
        _read('$kt/BootLogger.kt'),
        contains('val enabled: Boolean = BuildConfig.DEBUG'),
      );
      expect(_read('$kt/BootLogger.kt'), contains('if (!enabled) return'));
    });

    test('[source pin] the release manifest has no boot log activity', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, isNot(contains('android:name=".BootLogActivity"')));
    });

    test(
      '[source pin] the debug manifest declares the viewer, not exported',
      () {
        final debug = _read('android/app/src/debug/AndroidManifest.xml');
        final act = _between(debug, 'android:name=".BootLogActivity"', '/>');
        expect(act, contains('android:exported="false"'));
        expect(act, isNot(contains('android:exported="true"')));
      },
    );

    test(
      '[source pin] the boot log shortcut is only in the debug resources',
      () {
        expect(
          _read('android/app/src/main/res/xml/shortcuts.xml'),
          isNot(contains('boot_logs')),
        );
        expect(
          _read('android/app/src/debug/res/xml/shortcuts.xml'),
          contains('android:shortcutId="boot_logs"'),
        );
      },
    );

    test('[source pin] the startup watchdog recovers in every build, no viewer hijack', () {
      // Second-launch black screen (20 Dec): the watchdog was debug-only
      // and opened the boot log viewer, but delivered builds are
      // debug-signed, so on the owner's phone it never recovered the
      // dead surface. It now runs always and restarts / shows a native
      // recovery screen instead of opening the viewer.
      final main = _read('$kt/MainActivity.kt');
      expect(main, contains('private fun bootWatchdogStart()'));
      expect(
        main,
        isNot(
          contains('if (!BootLogger.enabled || bootFirstFrameReady) return'),
        ),
      );
      expect(main, contains('showStartupRecoveryScreen()'));
      expect(
        main,
        isNot(
          contains(
            'if (BootLogger.enabled) startActivity(Intent(this, BootLogActivity::class.java))',
          ),
        ),
      );
    });
  });
}
