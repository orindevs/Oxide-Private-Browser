// Phase 35 (15 Dec 2026): Extensions manager model and Ember burn helper.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/widgets/motion_transitions.dart';

void main() {
  group('AddonInfo.fromMap', () {
    test('reads every field the Kotlin list sends', () {
      final info = AddonInfo.fromMap({
        'id': 'uBlock0@raymondhill.net',
        'name': 'uBlock Origin',
        'version': '1.65.0',
        'description': 'Finds and blocks unwanted content.',
        'enabled': true,
        'allowedInPrivate': false,
        'privateChoice': true,
        'optionsUrl': 'moz-extension://abc/dashboard.html',
        'bundled': true,
      });
      expect(info.id, 'uBlock0@raymondhill.net');
      expect(info.name, 'uBlock Origin');
      expect(info.version, '1.65.0');
      expect(info.description, 'Finds and blocks unwanted content.');
      expect(info.enabled, isTrue);
      expect(info.allowedInPrivate, isFalse, reason: 'effective access is master AND choice');
      expect(info.privateChoice, isTrue);
      expect(info.optionsUrl, 'moz-extension://abc/dashboard.html');
      expect(info.bundled, isTrue);
    });

    test('missing fields fall back to safe defaults', () {
      final info = AddonInfo.fromMap(<dynamic, dynamic>{});
      expect(info.id, '');
      expect(info.enabled, isFalse);
      expect(info.allowedInPrivate, isFalse);
      expect(info.privateChoice, isTrue, reason: 'per-extension choice defaults on');
      expect(info.optionsUrl, isNull);
      expect(info.bundled, isFalse);
    });

    test('blank or whitespace optionsUrl becomes null', () {
      expect(AddonInfo.fromMap({'optionsUrl': '   '}).optionsUrl, isNull);
      expect(AddonInfo.fromMap({'optionsUrl': ''}).optionsUrl, isNull);
      expect(AddonInfo.fromMap({'optionsUrl': ' https://x.test/o '}).optionsUrl, 'https://x.test/o');
    });
  });

  group('AddonInfo.removable', () {
    test('bundled uBlock can be switched off but not removed', () {
      const ublock = AddonInfo(id: 'uBlock0@raymondhill.net', name: 'uBlock Origin', version: '1', enabled: true, bundled: true);
      expect(ublock.removable, isFalse);
    });

    test('a user-installed xpi can be removed', () {
      const user = AddonInfo(id: 'someone@example.org', name: 'Some add-on', version: '2.0', enabled: false);
      expect(user.removable, isTrue);
    });
  });

  group('AddonService.explain', () {
    test('known codes give fixed sentences', () {
      expect(AddonService.explain('not_https'), contains('secure (https) link'));
      expect(AddonService.explain('not_store'), contains('addons.mozilla.org'));
      expect(AddonService.explain('unsigned'), contains('signed by Mozilla'));
      expect(AddonService.explain('too_large'), contains('50 MB'));
      expect(AddonService.explain('read_failed'), 'Could not read that file.');
      expect(AddonService.explain('no_answer'), contains('Nothing was changed'));
    });

    test('unknown error with no detail says nothing was changed', () {
      expect(AddonService.explain(null), contains('Nothing was changed'));
      expect(AddonService.explain('install_failed'), contains('Nothing was changed'));
    });

    test('unknown error detail is never shown raw', () {
      final msg = AddonService.explain('weird', detail: 'boom secret');
      expect(msg, contains('Nothing was changed'));
      expect(msg, isNot(contains('boom')));
    });
  });

  group('EmberWipe.playFromKey', () {
    testWidgets('runs onDone at once when the key has no laid-out box', (tester) async {
      final key = GlobalKey();
      var done = 0;
      // The key is never attached to the tree, so there is no render box to start from.
      EmberWipe.playFromKey(key, () => done++);
      expect(done, 1);
    });

    testWidgets('runs onDone at once when the keyed box is unmounted', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(key: key, width: 40, height: 40),
      ));
      await tester.pumpWidget(const SizedBox());
      var done = 0;
      EmberWipe.playFromKey(key, () => done++);
      expect(done, 1);
    });
  });
}
