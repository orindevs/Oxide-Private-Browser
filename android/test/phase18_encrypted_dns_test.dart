import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';

void main() {
  test('encrypted DNS is on by default (15 Dec 2026), with Cloudflare as the provider', () {
    const s = SettingsState();
    expect(s.encryptedDns, isTrue);
    expect(s.encryptedDnsProvider, EncryptedDnsProvider.cloudflare);
  });

  test('provider addresses are DNS over HTTPS addresses', () {
    expect(encryptedDnsUrl(EncryptedDnsProvider.cloudflare), 'https://mozilla.cloudflare-dns.com/dns-query');
    expect(encryptedDnsUrl(EncryptedDnsProvider.quad9), 'https://dns.quad9.net/dns-query');
    for (final p in EncryptedDnsProvider.values) {
      if (p == EncryptedDnsProvider.custom) continue;
      expect(encryptedDnsUrl(p).startsWith('https://'), isTrue, reason: '$p');
      expect(encryptedDnsLabel(p), isNotEmpty);
      expect(encryptedDnsNote(p), isNotEmpty);
    }
    expect(encryptedDnsUrl(EncryptedDnsProvider.mullvad), 'https://dns.mullvad.net/dns-query');
    expect(encryptedDnsUrl(EncryptedDnsProvider.adguard), 'https://dns.adguard-dns.com/dns-query');
    expect(encryptedDnsUrl(EncryptedDnsProvider.controlD), 'https://freedns.controld.com/p0');
    expect(encryptedDnsUrl(EncryptedDnsProvider.nextDns), 'https://dns.nextdns.io/dns-query');
    expect(encryptedDnsUrl(EncryptedDnsProvider.google), 'https://dns.google/dns-query');
  });

  test('the choice survives a settings save and load', () {
    const base = SettingsState();
    final chosen = base.copyWith(encryptedDns: true, encryptedDnsProvider: EncryptedDnsProvider.quad9);
    final loaded = settingsStateFromJson(chosen.toJson(), const SettingsState());
    expect(loaded.encryptedDns, isTrue);
    expect(loaded.encryptedDnsProvider, EncryptedDnsProvider.quad9);
  });

  test('a saved "off" stays off, and a file without the key takes the new default', () {
    final saved = settingsStateFromJson({'encryptedDns': false}, const SettingsState());
    expect(saved.encryptedDns, isFalse);
    final missing = settingsStateFromJson({'cleanShareQr': false}, const SettingsState());
    expect(missing.encryptedDns, isTrue);
    expect(missing.encryptedDnsProvider, EncryptedDnsProvider.cloudflare);
  });

  test('custom DoH validation: https only, no credentials/fragment/onion', () {
    expect(validateCustomDnsUrl('https://dns.nextdns.io/abc123'), 'https://dns.nextdns.io/abc123');
    expect(validateCustomDnsUrl(' https://192.168.1.2/dns-query '), 'https://192.168.1.2/dns-query');
    expect(validateCustomDnsUrl('http://dns.example/dns-query'), isNull);
    expect(validateCustomDnsUrl('https://user:pass@dns.example/dns-query'), isNull);
    expect(validateCustomDnsUrl('https://dns.example/dns-query#x'), isNull);
    expect(validateCustomDnsUrl('https://abc.onion/dns-query'), isNull);
    expect(validateCustomDnsUrl('not a url'), isNull);
    expect(validateCustomDnsUrl(''), isNull);
  });

  test('custom provider resolves to the custom address, else Cloudflare', () {
    expect(
      resolvedEncryptedDnsUrl(EncryptedDnsProvider.custom, 'https://dns.nextdns.io/abc123'),
      'https://dns.nextdns.io/abc123',
    );
    expect(
      resolvedEncryptedDnsUrl(EncryptedDnsProvider.custom, 'http://bad.example/'),
      encryptedDnsUrl(EncryptedDnsProvider.cloudflare),
    );
    expect(
      resolvedEncryptedDnsUrl(EncryptedDnsProvider.mullvad, 'https://dns.nextdns.io/abc123'),
      encryptedDnsUrl(EncryptedDnsProvider.mullvad),
    );
  });

  test('custom address survives settings save/load; provider choice too', () {
    final chosen = const SettingsState().copyWith(
      encryptedDnsProvider: EncryptedDnsProvider.custom,
      customDnsUrl: 'https://dns.nextdns.io/abc123',
    );
    final loaded = settingsStateFromJson(chosen.toJson(), const SettingsState());
    expect(loaded.encryptedDnsProvider, EncryptedDnsProvider.custom);
    expect(loaded.customDnsUrl, 'https://dns.nextdns.io/abc123');
  });
}
