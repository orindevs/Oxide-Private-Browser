// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/rdap_whois.dart';
import 'package:oxide_browser/widgets/site_info_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Golden: redesigned site sheet with RDAP section (off, tap to look
/// up). Screenshot before build, per Qasim 25 Dec 2026.
/// Regenerate: flutter test --update-goldens test/site_sheet_golden_test.dart
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('site sheet golden with RDAP off/tap', (tester) async {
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
                  url: 'https://www.example.com/story',
                  displayHost: 'www.example.com',
                ),
                loadCertificate: () async => {
                  'ok': true,
                  'cert': {
                    'issuedTo': 'example.com',
                    'issuedBy': 'Test CA',
                    'validUntil': 1893456000000,
                    'coveredDomains': ['example.com', 'www.example.com'],
                  },
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('DOMAIN REGISTRATION'), findsOneWidget);
    expect(find.text('Look up domain registration'), findsOneWidget);
    // Duplicate Shields toggle removed (lives in Shield popover).
    expect(find.text('Shields on for this site'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    await expectLater(
      find.byType(SiteInfoSheet),
      matchesGoldenFile('goldens/site_sheet_rdap.png'),
    );
  });

  testWidgets('private tab: RDAP unavailable, no lookup button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 3600);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SiteInfoSheet(
              tab: const TabModel(
                id: 't',
                title: 'Example',
                url: 'https://www.example.com/story',
                displayHost: 'www.example.com',
                kind: TabKind.privateTab,
              ),
              loadCertificate: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Look up domain registration'), findsNothing);
    expect(
      find.textContaining('Not available in Private or Tor tabs'),
      findsOneWidget,
    );
  });

  testWidgets('WHOIS lookup result golden', (tester) async {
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
                  url: 'https://www.example.com/story',
                  displayHost: 'www.example.com',
                ),
                loadCertificate: () async => {
                  'ok': true,
                  'cert': {
                    'issuedTo': 'example.com',
                    'issuedBy': 'Test CA',
                    'validUntil': 1893456000000,
                    'coveredDomains': ['example.com', 'www.example.com'],
                  },
                },
                rdapLookupOverride: (_) async => const RdapResult(
                  domain: 'example.com',
                  registrar: 'Example Registrar, Inc.',
                  registered: '1995-08-14',
                  expires: '2030-08-13',
                  updated: '2026-08-14',
                  status: ['clientDeleteProhibited'],
                  nameservers: ['a.iana-servers.net', 'b.iana-servers.net'],
                  dnssec: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Look up domain registration'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Look up once'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Registrar: Example Registrar'), findsOneWidget);
    expect(find.text('Shields on for this site'), findsNothing);
    await expectLater(
      find.byType(SiteInfoSheet),
      matchesGoldenFile('goldens/site_sheet_whois_result.png'),
    );
  });

  testWidgets('certificate details popup golden', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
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
                  url: 'https://www.example.com/story',
                  displayHost: 'www.example.com',
                ),
                loadCertificate: () async => {
                  'ok': true,
                  'cert': {
                    'issuedTo': 'example.com',
                    'subjectDn': 'CN=example.com, O=Example Org',
                    'issuedBy': 'Test CA',
                    'issuerDn': 'CN=Test CA, O=Test Trust Services',
                    'validFrom': 1767225600000,
                    'validUntil': 1893456000000,
                    'serialNumber': '0A:1B:2C:3D',
                    'version': 3,
                    'signatureAlgorithm': 'SHA256withRSA',
                    'publicKey': 'RSA 2048 bit',
                    'sha256Fingerprint': 'AA BB CC DD EE FF',
                    'sha1Fingerprint': '11 22 33 44',
                    'coveredDomains': ['example.com', 'www.example.com'],
                  },
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Certificate details'));
    await tester.pumpAndSettle();
    expect(find.text('SHA-256 fingerprint'), findsOneWidget);
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile('goldens/certificate_details.png'),
    );
  });
}
