import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/widgets/page_skeleton.dart';
import 'package:oxide_browser/services/onion_circuit.dart';
import 'package:oxide_browser/services/platform_service.dart';

// A minimal PNG header (16x16 IHDR) padded to at least [n] bytes: the
// store now validates declared dimensions, so filler bytes are refused.
Uint8List _png(int n) {
  final bytes = List<int>.filled(n < 24 ? 24 : n, 7);
  bytes.setRange(0, 8, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  bytes.setRange(16, 24, const [0, 0, 0, 16, 0, 0, 0, 16]);
  return Uint8List.fromList(bytes);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FaviconStore.resetForTest();
  });

  test('15.1 keys ignore case and a leading www.', () {
    expect(FaviconStore.keyFor('WWW.Example.com'), 'example.com');
    expect(FaviconStore.keyFor('  news.site '), 'news.site');
  });

  test('15.1 stores and returns an icon per host', () async {
    await FaviconStore.put('www.example.com', _png(10));
    expect(FaviconStore.forHost('example.com'), isNotNull);
    expect(FaviconStore.forHost('other.com'), isNull);
  });

  test('15.1 refuses icons above 16 KB and empty hosts', () async {
    await FaviconStore.put('big.com', _png(FaviconStore.maxBytes + 1));
    await FaviconStore.put('', _png(10));
    expect(FaviconStore.forHost('big.com'), isNull);
  });

  test('15.1 keeps at most 200 hosts, dropping the oldest', () async {
    for (var i = 0; i < FaviconStore.maxEntries + 5; i++) {
      await FaviconStore.put('site$i.test', _png(4));
    }
    expect(FaviconStore.forHost('site0.test'), isNull);
    expect(FaviconStore.forHost('site4.test'), isNull);
    expect(FaviconStore.forHost('site5.test'), isNotNull);
  });

  test('15.1 Clear Browsing Data (clearAll) removes every icon', () async {
    await FaviconStore.put('example.com', _png(10));
    await DataStore.clearAll();
    expect(FaviconStore.forHost('example.com'), isNull);
  });

  test('15.1 icons survive a reload from storage', () async {
    await FaviconStore.put('example.com', _png(12));
    FaviconStore.resetForTest();
    await FaviconStore.load();
    expect(FaviconStore.forHost('example.com')?.length, _png(12).length);
  });

  testWidgets('15.4 skeleton builds and pulses without errors', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PageSkeleton())),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    expect(find.byType(PageSkeleton), findsOneWidget);
  });

  test(
    '15.3 relay country labels: known codes upper case, unknown as Unknown',
    () {
      const known = CircuitRelay(
        position: 1,
        nick: 'a',
        ip: '1.2.3.4',
        country: 'de',
      );
      const unknown = CircuitRelay(
        position: 2,
        nick: 'b',
        ip: '',
        country: '??',
      );
      expect(known.countryLabel, 'DE');
      expect(unknown.countryLabel, 'Unknown');
    },
  );
}
