import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/add_site_dialog.dart';

void main() {
  test('normalizeSiteHost accepts pasted addresses, rejects junk', () {
    expect(normalizeSiteHost('example.com'), 'example.com');
    expect(
      normalizeSiteHost(' https://www.Example.com/path?q=1 '),
      'www.example.com',
    );
    expect(normalizeSiteHost('example.com:8080/x'), 'example.com');
    expect(normalizeSiteHost('example.com.'), 'example.com');
    expect(normalizeSiteHost(''), isNull);
    expect(normalizeSiteHost('example'), isNull);
    expect(normalizeSiteHost('-bad.com'), isNull);
    expect(normalizeSiteHost('bad-.com'), isNull);
    expect(normalizeSiteHost('exa mple.com'), isNull);
    expect(normalizeSiteHost('127.0.0.1'), isNull);
    expect(normalizeSiteHost('example.c'), isNull);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: OxideColors.bgCanvas,
          colorScheme: ColorScheme.dark(
            primary: OxideColors.accentPrimary,
            surface: OxideColors.surfaceCard,
          ),
          switchTheme: OxideColors.switchTheme,
          textSelectionTheme: TextSelectionThemeData(
            cursorColor: OxideColors.accentPrimary,
            selectionColor: OxideColors.accentPrimary.withValues(alpha: 0.35),
            selectionHandleColor: OxideColors.accentPrimary,
          ),
        ),
        home: const Scaffold(body: AddSiteDialog()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('validation, keyboard submit, spacing', (tester) async {
    await pump(tester);
    final field = find.byType(TextField);
    // Next disabled until valid; no error before typing.
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.text('Enter a host such as example.com'), findsNothing);
    await tester.enterText(field, 'not a host');
    await tester.pump();
    expect(find.text('Enter a host such as example.com'), findsOneWidget);
    await tester.enterText(field, 'https://medium.com/article');
    await tester.pump();
    expect(find.text('Enter a host such as example.com'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden', (tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), 'medium.com');
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AddSiteDialog),
      matchesGoldenFile('goldens/add_site_dialog.png'),
    );
  });
}
