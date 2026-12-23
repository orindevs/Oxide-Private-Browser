import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/import_wizard_screen.dart';

const _bookmarksHtml = '''
<!DOCTYPE NETSCAPE-Bookmark-file-1>
<DL><p>
  <DT><H3>News</H3>
  <DL><p>
    <DT><A HREF="https://example.com/a" ADD_DATE="1700000000">Example A</A>
    <DT><A HREF="https://example.org/b">Example B</A>
  </DL><p>
  <DT><A HREF="https://example.net/c">Example C</A>
  <DT><A HREF="javascript:alert(1)">Bad</A>
</DL><p>
''';

const _passwordsCsv = 'name,url,username,password\n'
    'Example,https://example.com,alice,secret1\n'
    'Other,https://other.example,bob,secret2\n';

void main() {
  testWidgets('bookmark preview counts folders and duplicates, then imports',
      (tester) async {
    List<Map<String, dynamic>>? merged;
    await tester.pumpWidget(
      MaterialApp(
        home: ImportWizardScreen(
          pickFileText: (_) async => _bookmarksHtml,
          existingBookmarks: () async => [
            {'url': 'https://example.org/b', 'title': 'B'},
          ],
          mergeBookmarks: (items) async {
            merged = items;
            return 2;
          },
        ),
      ),
    );
    expect(find.text('Import from another browser'), findsOneWidget);
    expect(find.text('Brave'), findsOneWidget);

    await tester.tap(find.text('Choose bookmarks file'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 bookmarks found'), findsOneWidget);
    expect(find.textContaining('1 folder (News)'), findsOneWidget);
    expect(find.textContaining('1 already in Oxide'), findsOneWidget);
    expect(merged, isNull, reason: 'preview must not apply anything');

    await tester.tap(find.text('Import bookmarks'));
    await tester.pumpAndSettle();
    expect(merged, hasLength(3));
    expect(find.textContaining('Imported 2 new bookmarks'), findsOneWidget);
  });

  testWidgets('password preview then import, with delete-CSV warning',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ImportWizardScreen(
          pickFileText: (_) async => _passwordsCsv,
          importLogins: (rows) async =>
              (added: rows.length, updated: 0, error: null),
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('Choose passwords CSV'),
      200,
    );
    await tester.tap(find.text('Choose passwords CSV'));
    await tester.pumpAndSettle();
    expect(find.text('Import a plain CSV?'), findsOneWidget);
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 logins found'), findsOneWidget);

    await tester.tap(find.text('Import passwords'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Imported 2 new'), findsOneWidget);
    expect(find.textContaining('delete the CSV file'), findsOneWidget);
  });

  testWidgets('history card explains honestly, source switch updates steps',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ImportWizardScreen()),
    );
    await tester.tap(find.text('Firefox'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Export Bookmarks to HTML'),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(find.text('History'), 200);
    expect(
      find.textContaining('Browsers do not export history as a file'),
      findsOneWidget,
    );
  });
}
