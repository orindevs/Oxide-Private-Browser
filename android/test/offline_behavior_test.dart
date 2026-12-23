// Offline behaviour: no-connection wording, the offline error card with
// local shortcuts, connectivity checks, and retry that keeps the card
// while still offline.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/connectivity.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/services/load_error_text.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('offline wording', () {
    test('offline copy is clear and names what still works', () {
      final msg = offlineLoadMessage();
      expect(msg, contains('You are offline'));
      expect(msg, contains('Reading List'));
      expect(msg, contains('Downloads'));
      expect(offlineLoadMessage(tor: true), contains('Tor needs'));
    });

    test('the Gecko offline category never blames the site', () {
      expect(geckoErrorMessage('offline'), offlineLoadMessage());
      expect(
        geckoErrorMessage('offline', tor: true),
        offlineLoadMessage(tor: true),
      );
      expect(geckoErrorMessage('network', offline: true), contains('offline'));
      // Online failures keep their existing wording.
      expect(geckoErrorMessage('network'), contains('did not respond'));
      expect(geckoErrorMessage('host'), contains('could not be found'));
      expect(loadErrorMessage(-8, offline: true), offlineLoadMessage());
    });

    test('only network-ish categories get a connectivity check', () {
      expect(loadErrorMayBeOffline('offline'), isTrue);
      expect(loadErrorMayBeOffline('host'), isTrue);
      expect(loadErrorMayBeOffline('network'), isTrue);
      expect(loadErrorMayBeOffline('certificate'), isFalse);
      expect(loadErrorMayBeOffline('scheme'), isFalse);
      expect(loadErrorMayBeOffline('https_only'), isFalse);
      expect(loadErrorMayBeOffline(null), isFalse);
    });
  });

  group('connectivity check', () {
    const channel = MethodChannel('org.oxide.browser/addons');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('reports the native network state', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'networkOnline');
            return false;
          });
      expect(await networkOnline(), isFalse);
    });

    test('unknown state is null, never a guessed offline', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => throw PlatformException(code: 'nope'),
          );
      expect(await networkOnline(), isNull);
    });
  });

  group('offline error card', () {
    testWidgets(
      'says no connection, offers local surfaces, hides the Tor button',
      (tester) async {
        var home = 0, reading = 0, downloads = 0, retried = 0, tor = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LoadErrorCard(
                message: offlineLoadMessage(),
                url: 'https://example.com/',
                offline: true,
                onRetry: () => retried++,
                onOpenHome: () => home++,
                onOpenReadingList: () => reading++,
                onOpenDownloads: () => downloads++,
                onOpenTorTab: () => tor++,
              ),
            ),
          ),
        );
        expect(find.text('No internet connection'), findsOneWidget);
        expect(find.textContaining('You are offline'), findsOneWidget);
        expect(find.text('Available offline'), findsOneWidget);
        // Tor cannot help with no connection.
        expect(find.text('Open in Tor Tab'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('offline-home')));
        await tester.tap(find.byKey(const ValueKey('offline-reading')));
        await tester.tap(find.byKey(const ValueKey('offline-downloads')));
        await tester.tap(find.text('Try again'));
        await tester.pump();
        expect(home, 1);
        expect(reading, 1);
        expect(downloads, 1);
        expect(retried, 1);
        expect(tor, 0);
      },
    );

    testWidgets('online card is unchanged: no offline shortcuts', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoadErrorCard(
              message: 'The site did not respond.',
              url: 'https://example.com/',
              onRetry: () {},
              onOpenHome: () {},
              onOpenReadingList: () {},
              onOpenDownloads: () {},
              onOpenTorTab: () {},
            ),
          ),
        ),
      );
      expect(find.text('No internet connection'), findsNothing);
      expect(find.text('Available offline'), findsNothing);
      expect(find.text('Open in Tor Tab'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('wiring pins', () {
    String read(String p) => File(p).readAsStringSync();

    test('native maps ERROR_OFFLINE to its own category', () {
      final kt = read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(kt, contains('WebRequestError.ERROR_OFFLINE -> "offline"'));
    });

    test('the network check does not create the Gecko runtime', () {
      final kt = read(
        'android/app/src/main/kotlin/org/oxide/browser/AddonBridge.kt',
      );
      expect(kt, contains('val runtime by lazy'));
      expect(kt, contains('"networkOnline" -> result.success(Connectivity.online(appContext))'));
    });

    test('browser screen checks connectivity and guards offline retry', () {
      final dart = read('lib/screens/browser_screen.dart');
      expect(dart, contains('loadErrorMayBeOffline(e.category)'));
      expect(dart, contains('_markOfflineIfNoConnection'));
      expect(dart, contains('Still offline. Reconnect, then try again.'));
      expect(dart, contains('HistoryBookmarksScreen(initialTab: 2)'));
      expect(dart, contains('onOpenDownloads: _openDownloads'));
    });

    test('offline first launch does not burn the filter download', () {
      final dart = read('lib/screens/browser_shell.dart');
      final guard = dart.indexOf('await networkOnline() == false');
      final download = dart.indexOf('downloadFilterLists(items)');
      expect(guard, isNonNegative);
      expect(download, greaterThan(guard));
    });
  });
}
