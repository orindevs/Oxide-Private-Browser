// Round 3 item 9 [Dart unit, mocked messenger]: one native EventChannel listener feeds every getter.
// Mocked: the native side is a fake messenger. Not a device test.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/gecko_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // EventChannel listen/cancel calls use the standard method codec, so a MethodChannel mock on the same name sees them.
  const channel = MethodChannel('org.oxide.browser/gecko_events');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  int listens = 0;
  int cancels = 0;

  setUp(() async {
    listens = 0;
    cancels = 0;
    await GeckoPageChannel.resetEventHubForTest();
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'listen') {
        listens++;
        // Deliver events through the same binary messenger the app uses.
        await _send(messenger, {'tabId': '', 'type': 'favicon', 'url': 'https://a.example/'});
        await _send(messenger, {'tabId': 't1', 'type': 'url', 'url': 'https://b.example/'});
        await _send(messenger, {'tabId': 't2', 'type': 'url', 'url': 'https://c.example/'});
        await _send(messenger, {'tabId': '', 'type': 'blocked', 'url': 'https://d.example/'});
      } else if (call.method == 'cancel') {
        cancels++;
      }
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await GeckoPageChannel.resetEventHubForTest();
  });

  test('getters share one native listen() across many consumers', () async {
    GeckoPageChannel.installEventHub();
    final a = <GeckoPageEvent>[];
    final b = <GeckoPageEvent>[];
    final sub1 = GeckoPageChannel.eventsFor('t1').listen(a.add);
    final sub2 = GeckoPageChannel.globalEvents.listen(b.add);
    final sub3 = GeckoPageChannel.blockedEvents.listen(b.add);
    final sub4 = GeckoPageChannel.eventsFor('t2').listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(listens, 1, reason: 'one EventChannel listen() for the whole app');
    expect(cancels, 0, reason: 'nothing is cancelled while a consumer is still listening');
    expect(a.map((e) => e.url), ['https://b.example/']);
    expect(b.map((e) => e.type), ['favicon', 'blocked']);

    await sub1.cancel();
    await sub2.cancel();
    await sub3.cancel();
    await sub4.cancel();
  });

  test('a second consumer does not replay or lose events for the first', () async {
    GeckoPageChannel.installEventHub();
    final first = <String>[];
    final sub = GeckoPageChannel.eventsFor('t1').listen((e) => first.add(e.url ?? ''));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final late = <String>[];
    final subLate = GeckoPageChannel.eventsFor('t1').listen((e) => late.add(e.url ?? ''));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(first, ['https://b.example/']);
    expect(late, isEmpty, reason: 'a broadcast stream does not replay past events');
    expect(listens, 1);
    await sub.cancel();
    await subLate.cancel();
  });

  test('a native end-of-stream ends every consumer, and the next read listens again', () async {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'listen') {
        listens++;
        await _send(messenger, {'tabId': 't1', 'type': 'url', 'url': 'https://b.example/'});
        // EventChannel's end-of-stream is a null message on the channel.
        await messenger.handlePlatformMessage('org.oxide.browser/gecko_events', null, (_) {});
      }
      return null;
    });
    final first = await GeckoPageChannel.eventsFor('t1').toList().timeout(const Duration(seconds: 5));
    expect(first.length, 1, reason: 'the stream completes once native ends it');
    expect(listens, 1);

    final second = await GeckoPageChannel.eventsFor('t1').toList().timeout(const Duration(seconds: 5));
    expect(listens, 2, reason: 'a closed hub is not reused; the next read opens a new listener');
    expect(second.length, 1);
  });

  test('installEventHub is idempotent', () async {
    GeckoPageChannel.installEventHub();
    GeckoPageChannel.installEventHub();
    GeckoPageChannel.installEventHub();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(listens, 1);
  });
}

Future<void> _send(BinaryMessenger messenger, Map<String, Object?> event) async {
  final codec = const StandardMethodCodec();
  await messenger.handlePlatformMessage(
    'org.oxide.browser/gecko_events',
    codec.encodeSuccessEnvelope(event),
    (_) {},
  );
}
