import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/widgets/site_info_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host(Widget child) => ProviderScope(
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a secure site shows the connection, certificate and permissions', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_host(SiteInfoSheet(
      tab: const TabModel(id: 't', title: 'x', url: 'https://www.example.com/', displayHost: 'www.example.com'),
      loadCertificate: () async => {
        'ok': true,
        'cert': {'issuedTo': 'example.com', 'issuedBy': 'Test CA', 'coveredDomains': ['example.com']},
      },
      shieldsOn: true,
      onToggleShields: (_) {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('example.com'), findsOneWidget);
    expect(find.text('Your connection to this site is encrypted.'), findsOneWidget);
    expect(find.text('Issued by: Test CA'), findsOneWidget);
    expect(find.text('Covers: example.com'), findsOneWidget);
    expect(find.text('Mixed content: not checked yet for this page.'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Always blocked'), findsOneWidget);
    expect(find.text('Shields on for this site'), findsOneWidget);
  });

  testWidgets('an HTTP site says it is not secure and has no certificate', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_host(SiteInfoSheet(
      tab: const TabModel(id: 't', title: 'x', url: 'http://plain.example/', displayHost: 'plain.example'),
      loadCertificate: null,
      shieldsOn: false,
      onToggleShields: (_) {},
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not secure. Anyone on the same network'), findsOneWidget);
    expect(find.text('Not secure (HTTP): there is no certificate.'), findsOneWidget);
    expect(find.text('Reset permissions for this site'), findsOneWidget);
  });
}
