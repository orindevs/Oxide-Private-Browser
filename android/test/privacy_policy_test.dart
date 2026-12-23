// 22 Dec 2026: Privacy Policy screen, opened from Settings > About.
// Pins the honest disclosures (Google Translate default-on fresh installs,
// uBlock via Mozilla Add-ons, favicon/weather/HIBP/VirusTotal/SponsorBlock
// third parties, same-Wi-Fi sync, Tor opt-in) and the publisher
// identity so the policy cannot silently drift from the app's behaviour.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/screens/privacy_policy_screen.dart';

void main() {
  group('source', () {
    late String policy;
    late String settings;
    setUpAll(() {
      policy = File('lib/screens/privacy_policy_screen.dart')
          .readAsStringSync();
      settings = File('lib/screens/settings_screen.dart').readAsStringSync();
    });

    test('About row opens the policy and search indexes it', () {
      expect(settings.contains("title: 'Privacy Policy'"), isTrue);
      expect(settings.contains('const PrivacyPolicyScreen()'), isTrue);
      expect(
        settings.contains(
          "_IndexEntry(\n    'About Oxide Browser',\n    'Privacy Policy',",
        ),
        isTrue,
      );
    });

    test('publisher, contact, copyright, effective date', () {
      expect(policy.contains('Orin Developers'), isTrue);
      expect(policy.contains('qashi@orindevelopers.com'), isTrue);
      expect(policy.contains('© 2026 Orin Developers'), isTrue);
      expect(policy.contains('22 December 2026'), isTrue);
      expect(policy.contains('Made in Love with Pineapple 🍍'), isTrue);
    });

    test('honest exceptions are disclosed', () {
      for (final phrase in [
        'No telemetry',
        'No user accounts, and no server sync',
        'No built-in AI',
        'No VPN service and no crypto wallet',
        'same Wi-Fi',
        'Send to Device',
        'Google Translate is on by default on fresh installs',
        'only when you tap Translate',
        'never offered in private or Tor',
        'Bergamot',
        'uBlock Origin is on by default',
        'Mozilla Add-ons (addons.mozilla.org)',
        'Filter lists and built-in modules',
        'easylist.to, GitHub-hosted uBlock Origin/Brave lists',
        'Phishing.Database project',
        'SponsorBlock module is on by default',
        'short hash prefix of the',
        'sponsor.ajay.app',
        'Site icons (favicons)',
        "DuckDuckGo\\'s icon service first",
        "only the site\\'s hostname",
        'never for .onion, local/intranet',
        'Home weather is off unless you add a city',
        "Open-Meteo\\'s",
        'No device location is used for weather',
        'Optional safety checks',
        'first 5 characters of each password',
        'Have I Been Pwned',
        'api.pwnedpasswords.com',
        'VirusTotal download check: off by default',
        'SHA-256 hash — never the file',
        'skipped for Tor downloads',
        'Reader Listen',
        'text-to-speech engine',
        'The microphone is used only by a website you',
        '24-word phrase and encrypted in',
        'Encrypted DNS (DNS-over-HTTPS) is on by default',
        'Cloudflare (mozilla.cloudflare-dns.com)',
        'Network search suggestions are off by default',
        '.onion traffic fails closed',
        'Tor is off unless you turn it on',
        'prewarm',
        'Deleting your data',
        'Children',
        'Changes to this policy',
      ]) {
        expect(policy.contains(phrase), isTrue, reason: phrase);
      }
    });

    test('no voice-search claim (mic is website permission only)', () {
      expect(policy.toLowerCase().contains('voice search'), isFalse);
      expect(policy.toLowerCase().contains('speech recogn'), isFalse);
    });
  });

  group('screen', () {
    testWidgets('renders hero, sections, contact and copyright', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(const MaterialApp(home: PrivacyPolicyScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Privacy Policy'), findsOneWidget);
      expect(
        find.text('Effective 22 December 2026 · Orin Developers'),
        findsOneWidget,
      );
      expect(find.text('Your browsing stays on your device.'), findsOneWidget);
      expect(find.text('The short version'), findsOneWidget);

      // Scroll to the end: contact + copyright must be reachable.
      await tester.scrollUntilVisible(
        find.text('© 2026 Orin Developers'),
        600,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('Made in Love with Pineapple 🍍'), findsOneWidget);
      expect(find.text('qashi@orindevelopers.com'), findsOneWidget);
      expect(find.text('© 2026 Orin Developers'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
