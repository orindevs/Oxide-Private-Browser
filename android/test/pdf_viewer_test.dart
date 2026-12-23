// Inline PDF viewer: file-name gate, error copy, and the screen itself
// against a mocked platform channel (pdfOpen/pdfRenderPage/pdfClose).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/pdf_viewer_screen.dart';

const _channel = MethodChannel('org.oxide.browser/platform');

// 1x1 transparent PNG, standing in for a rendered page's JPEG bytes.
final _pageBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

void _mockNative({Map<String, dynamic>? openReply, List<MethodCall>? calls}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        calls?.add(call);
        return switch (call.method) {
          'pdfOpen' =>
            openReply ??
                {
                  'ok': true,
                  'token': 7,
                  'pageCount': 3,
                  'sizes': [
                    [612, 792],
                    [612, 792],
                    [595, 842],
                  ],
                },
          'pdfRenderPage' => {
            'ok': true,
            'bytes': _pageBytes,
            'width': 1080,
            'height': 1398,
            'page': (call.arguments as Map)['page'],
          },
          'pdfClose' => {'ok': true},
          'downloadOpen' => {'ok': true},
          _ => {'ok': false, 'reason': 'unknown'},
        };
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('isPdfFileName', () {
    test('accepts .pdf in any case', () {
      expect(isPdfFileName('report.pdf'), isTrue);
      expect(isPdfFileName('Report.PDF'), isTrue);
      expect(isPdfFileName('a.b.Pdf'), isTrue);
    });

    test('rejects other files', () {
      expect(isPdfFileName('report.pdfx'), isFalse);
      expect(isPdfFileName('pdf'), isFalse);
      expect(isPdfFileName('report'), isFalse);
      expect(isPdfFileName('report.pdf.txt'), isFalse);
      expect(isPdfFileName(''), isFalse);
    });
  });

  group('pdfErrorText', () {
    test('password PDFs say so plainly', () {
      expect(pdfErrorText('password'), contains('password-protected'));
    });

    test('known reasons map, unknown falls back', () {
      expect(pdfErrorText('not_found'), contains('no longer there'));
      expect(pdfErrorText('too_large'), contains('too large'));
      expect(pdfErrorText('whatever'), contains('could not be opened'));
      expect(pdfErrorText(null), contains('could not be opened'));
    });
  });

  testWidgets('shows pages, page count, and zoom on tap', (tester) async {
    final calls = <MethodCall>[];
    _mockNative(calls: calls);
    await tester.pumpWidget(
      const MaterialApp(
        home: PdfViewerScreen(uri: 'content://docs/1', fileName: 'a.pdf'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('a.pdf'), findsOneWidget);
    expect(find.text('Page 1 of 3'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    expect(calls.where((c) => c.method == 'pdfOpen').single.arguments, {
      'uri': 'content://docs/1',
    });
    final renders = calls.where((c) => c.method == 'pdfRenderPage');
    expect(renders, isNotEmpty);
    expect((renders.first.arguments as Map)['token'], 7);

    // Tapping a page opens the full-screen InteractiveViewer zoom page.
    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('Page 1 of 3'), findsOneWidget);
  });

  testWidgets('password PDF shows the reason and external fallback', (
    tester,
  ) async {
    _mockNative(openReply: {'ok': false, 'reason': 'password'});
    await tester.pumpWidget(
      const MaterialApp(
        home: PdfViewerScreen(uri: 'content://docs/2', fileName: 'locked.pdf'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('password-protected'), findsOneWidget);
    expect(find.text('Open in another app'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  test('downloads screen routes PDFs to the inline viewer', () {
    final source = File('lib/screens/downloads_screen.dart').readAsStringSync();
    expect(source, contains('PdfViewerScreen('));
    expect(source, contains('isPdfFileName(item.fileName)'));
    expect(source, contains('forceExternal'));
  });
}
