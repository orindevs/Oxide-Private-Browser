// Integration regression tests for the cross-batch fix pass (batches A-E).
// Pure-logic seams only: error-code text, permission-prompt expiry/labels,
// vault reset codes, add-on lookup parsing, Tor status/exit fields, and the
// platform bridge's bad-reply rule (OX-173). No device, no network.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/platform_service.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/services/vault_store.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/widgets/permission_prompt.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('torErrorText new codes', () {
    test(
      'bridge restart and route acknowledgement are explained, not generic',
      () {
        expect(
          torErrorText('bridge_restart_required'),
          contains('bridge settings changed'),
        );
        expect(
          torErrorText('route_not_acknowledged'),
          contains('could not be routed'),
        );
        expect(torErrorText('proxy_failed'), contains('local proxy'));
        expect(torErrorText('socks_port_unavailable'), contains('local proxy'));
        expect(
          torErrorText('torrc_write_failed'),
          contains('could not be written'),
        );
        expect(torErrorText('newnym_failed'), contains('new circuit'));
        expect(
          torErrorText('unavailable'),
          contains('not available in this build'),
        );
      },
    );

    test('unknown codes and native sentences stay generic (plain text only)', () {
      expect(torErrorText('something_new'), contains('could not start'));
      expect(torErrorText('Tor exploded politely.'),
          'Tor could not start. Onion pages stay blocked.');
      // Only Oxide's own curated bridge notices pass through.
      expect(torErrorText('Snowflake is not available in this build.'),
          'Snowflake is not available in this build.');
    });
  });

  group('TorStatus / TorExit integration fields', () {
    test('configPending and restartRequired default to false', () {
      const s = TorStatus();
      expect(s.configPending, isFalse);
      expect(s.restartRequired, isFalse);
      const pending = TorStatus(configPending: true, restartRequired: true);
      expect(pending.configPending, isTrue);
      expect(pending.restartRequired, isTrue);
    });

    test(
      'TorExit approximate defaults false and round-trips from the native map',
      () {
        expect(const TorExit(ok: true).approximate, isFalse);
        final approx = TorExit.fromMap({
          'ok': true,
          'approximate': true,
          'hops': const [],
        });
        expect(approx.approximate, isTrue);
        final exact = TorExit.fromMap({'ok': true, 'hops': const []});
        expect(exact.approximate, isFalse);
      },
    );
  });

  group('AddonService.explain new codes', () {
    test('reserved and unexpected ids say what happened and what to do', () {
      expect(
        AddonService.explain('reserved_id'),
        contains('Oxide internal id'),
      );
      expect(
        AddonService.explain('reserved_id_uninstall_failed'),
        contains('Remove it from Extensions'),
      );
      expect(AddonService.explain('unexpected_id'), contains('did not match'));
      expect(
        AddonService.explain('unexpected_id_uninstall_failed'),
        contains('Remove it from Extensions'),
      );
      expect(
        AddonService.explain('private_access_failed'),
        contains('private-tab access'),
      );
      expect(AddonService.explain('list_failed'), contains('could not list'));
      expect(AddonService.explain('store_error'), contains('did not answer'));
      expect(AddonService.explain('bad_url'), contains('not a web address'));
    });
  });

  group('AddonService.fileFromApi guid (OX-029)', () {
    test('the AMO guid is carried alongside the install file url', () {
      final file = AddonService.fileFromApi(
        '{"guid":"uBlock0@raymondhill.net","current_version":{"file":'
        '{"status":"public","url":"https://addons.mozilla.org/firefox/downloads/file/1/x-1.0.xpi"}}}',
      );
      expect(
        file.url,
        'https://addons.mozilla.org/firefox/downloads/file/1/x-1.0.xpi',
      );
      expect(file.guid, 'uBlock0@raymondhill.net');
    });

    test(
      'a non-public file yields no url but keeps the guid; junk yields neither',
      () {
        final held = AddonService.fileFromApi(
          '{"guid":"a@b","current_version":{"file":{"status":"disabled","url":"https://addons.mozilla.org/x.xpi"}}}',
        );
        expect(held.url, isNull);
        expect(held.guid, 'a@b');
        final junk = AddonService.fileFromApi('not json');
        expect(junk.url, isNull);
        expect(junk.guid, isNull);
      },
    );
  });

  group('vault reset codes (OX-215)', () {
    test('a corrupt vault needs the reset path, like an invalidated key', () {
      expect(vaultNeedsReset('corrupt_vault'), isTrue);
      expect(vaultNeedsReset('key_invalidated'), isTrue);
      expect(vaultNeedsReset('locked'), isFalse);
      expect(vaultNeedsReset('auth_error'), isFalse);
      expect(vaultErrorText('corrupt_vault'), contains('Reset the vault'));
    });
  });

  group('permission prompt kind label and expiry (OX-022/OX-095)', () {
    test(
      'tabKindLabel names each kind and claims nothing for unknown values',
      () {
        expect(
          PermissionPromptListener.tabKindLabel('standard'),
          'Standard tab',
        );
        expect(PermissionPromptListener.tabKindLabel('private'), 'Private tab');
        expect(PermissionPromptListener.tabKindLabel('tor'), 'Tor tab');
        expect(
          PermissionPromptListener.tabKindLabel('container'),
          'Container tab',
        );
        expect(PermissionPromptListener.tabKindLabel('weird'), isNull);
        expect(PermissionPromptListener.tabKindLabel(null), isNull);
      },
    );

    test('deadlineFor is the UI deadline unless native expiry is sooner', () {
      final enqueued = DateTime.fromMillisecondsSinceEpoch(1000000);
      expect(
        PermissionPromptListener.deadlineFor(enqueuedAt: enqueued),
        enqueued.add(PermissionPromptListener.uiDeadline),
      );
      // Native expiry 10 s out: deadline is 1 s before it (the guard).
      final soon = enqueued.add(const Duration(seconds: 10));
      expect(
        PermissionPromptListener.deadlineFor(
          enqueuedAt: enqueued,
          expiresAtMs: soon.millisecondsSinceEpoch,
        ),
        soon.subtract(PermissionPromptListener.expiryGuard),
      );
      // A bogus far-future expiry cannot extend the UI deadline.
      expect(
        PermissionPromptListener.deadlineFor(
          enqueuedAt: enqueued,
          expiresAtMs: enqueued
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
        ),
        enqueued.add(PermissionPromptListener.uiDeadline),
      );
      // A past expiry yields a deadline already gone (drop and refuse).
      final past = PermissionPromptListener.deadlineFor(
        enqueuedAt: enqueued,
        expiresAtMs: enqueued
            .subtract(const Duration(seconds: 5))
            .millisecondsSinceEpoch,
      );
      expect(past.isBefore(enqueued), isTrue);
    });
  });

  group('PlatformService bad replies (OX-173)', () {
    const platform = MethodChannel('org.oxide.browser/platform');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(platform, null);
    });

    void mockReply(Object? reply) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(platform, (call) async => reply);
    }

    test('a null reply is a failure, never a fabricated success', () async {
      mockReply(null);
      final r = await PlatformService.instance.downloadAck(7);
      expect(r['ok'], isFalse);
      expect(r['reason'], 'bad_reply');
    });

    test('a map without ok keeps its fields but is not success', () async {
      mockReply({'available': true});
      final r = await PlatformService.instance.vaultAvailable();
      expect(r['available'], isTrue);
      expect(r['ok'], isFalse);
      expect(r['reason'], 'bad_reply');
    });

    test('a proper ok map passes through untouched', () async {
      mockReply({'ok': true, 'id': 7});
      final r = await PlatformService.instance.downloadAck(7);
      expect(r, {'ok': true, 'id': 7});
    });

    test(
      'moveToBackground and logFlutter may legitimately reply null',
      () async {
        mockReply(null);
        expect(
          (await PlatformService.instance.moveToBackground())['ok'],
          isTrue,
        );
        expect(
          (await PlatformService.instance.logFlutter('hello'))['ok'],
          isTrue,
        );
      },
    );
  });
}
