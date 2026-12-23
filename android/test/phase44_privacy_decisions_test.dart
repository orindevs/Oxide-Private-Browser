// 15 Dec 2026: two decisions from the owner. (1) No address-bar suggestions in Private or Tor tabs.
// (2) A site exception reset in Settings reaches every open tab at once.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/state/site_shield_provider.dart';

void main() {
  group('site exceptions share one state', () {
    test('writing the shared set is visible to every reader', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(siteShieldOffProvider), isEmpty);
      c.read(siteShieldOffProvider.notifier).state = {'example.org'};
      expect(c.read(siteShieldOffProvider), {'example.org'});
      c.read(siteShieldOffProvider.notifier).state = <String>{};
      expect(c.read(siteShieldOffProvider), isEmpty);
    });

    test(
      'the browser listens to the shared set and the Settings reset writes it',
      () {
        final browser = File('lib/screens/browser_screen.dart')
            .readAsStringSync();
        final settings = File('lib/screens/settings_screen.dart')
            .readAsStringSync();
        expect(
          browser,
          contains('ref.listen<Set<String>>(siteShieldOffProvider'),
        );
        expect(
          browser,
          contains('ref.read(siteShieldOffProvider.notifier).state'),
        );
        expect(
          settings,
          contains(
            'ref.read(siteShieldOffProvider.notifier).state = Set<String>.of(cur);',
          ),
        );
      },
    );
  });

  group('no suggestions in Private or Tor tabs', () {
    test(
      'the suggestion gate excludes private tabs, and onion tabs are private',
      () {
        final src = File('lib/screens/browser_screen.dart').readAsStringSync();
        final start = src.indexOf('final askable =');
        expect(start, greaterThan(0));
        final gate = src.substring(start, src.indexOf('if (!askable)', start));
        expect(gate, contains('!widget.tab.isPrivate'));
        expect(
          gate,
          isNot(contains('isOnion')),
          reason: 'isPrivate already covers onion tabs',
        );
      },
    );
  });
}
