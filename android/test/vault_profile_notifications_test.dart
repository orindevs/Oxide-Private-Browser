import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/services/vault_store.dart';

void main() {
  test('card validation and fill fields', () {
    expect(VaultCard.validNumber('4242 4242 4242 4242'), isTrue);
    expect(VaultCard.validNumber('4242 4242 4242 4241'), isFalse);
    expect(VaultCard.validExpiry('12', '2099'), isTrue);
    expect(VaultCard.validExpiry('13', '2099'), isFalse);
    const c = VaultCard(
      id: '1',
      label: '',
      number: '4242424242424242',
      holder: 'A B',
      expiryMonth: '12',
      expiryYear: '2099',
      cvv: '123',
      updatedAt: 0,
    );
    expect(c.masked, '•••• 4242');
    expect(c.fillFields()['cc-number'], '4242424242424242');
  });

  test('address fill fields', () {
    const a = VaultAddress(
      id: '1',
      label: '',
      name: 'Ada Lovelace',
      street: '1 Main',
      city: 'Dubai',
      region: '',
      postalCode: '00000',
      country: 'AE',
      phone: '',
      email: '',
      updatedAt: 0,
    );
    expect(a.fillFields()['given-name'], 'Ada');
    expect(a.fillFields()['family-name'], 'Lovelace');
    expect(a.fillFields()['address-level2'], 'Dubai');
  });

  test('notifications policy follows setting and override', () {
    const blocked = SettingsState();
    expect(SitePolicySnapshot.fromSettings(blocked)['notifications'], 'block');
    final ask = blocked.copyWith(siteNotifications: 'Ask first');
    expect(SitePolicySnapshot.fromSettings(ask)['notifications'], 'ask');
    expect(SitePolicySnapshot.askable, contains('notifications'));
    final over = ask.copyWith(
      siteOverridesJson: '{"example.com":{"notifications":"allow"}}',
    );
    expect(siteNotificationsChoice(over, 'www.example.com'), 'Allowed');
    expect(siteGuardScript(ask), contains("v('notifications') === 'block'"));
  });

  test('popups default blocked, can allow', () {
    const s = SettingsState();
    expect(sitePopupsBlocked(s, 'example.com'), isTrue);
    expect(
      sitePopupsBlocked(s.copyWith(sitePopupsBlocked: false), 'example.com'),
      isFalse,
    );
  });

  test('native notification delegate and passkey surface wired', () {
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    final notif = File(
      'android/app/src/main/kotlin/org/oxide/browser/WebNotifications.kt',
    ).readAsStringSync();
    final settings = File('lib/screens/settings_screen.dart')
        .readAsStringSync();
    expect(engine, contains('webNotificationDelegate = WebNotifications'));
    expect(notif, contains('notification.privateBrowsing'));
    expect(notif, contains('SitePolicy.value(host, "notifications")'));
    expect(settings, contains("title: 'Passkeys'"));
    expect(
      settings,
      contains('Websites can sign you in with passkeys using Android'),
    );
    // Plain language only: no engine internals in the passkey row.
    expect(settings, isNot(contains('through GeckoView')));
  });
}
