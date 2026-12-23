// Test helper for onboarding's silent background uBlock install. Every network and native call it stands in for is MOCKED here:
//  - the add-on channel 'installUblock' and 'install' report success (no real Gecko install runs);
//  - the AMO v5 lookup returns a fixed public file link (no real network).
// A test using this helper checks layout and flow, not that a real extension installed on a device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _addonsChannel = 'org.oxide.browser/addons';

/// Makes the add-on install calls succeed (mocked native side).
void mockAddonInstallsOk() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(const MethodChannel(_addonsChannel), (
    call,
  ) async {
    switch (call.method) {
      case 'installUblock':
      case 'install':
        return <String, Object?>{'ok': true};
      case 'list':
        return <Object?>[];
      default:
        return <String, Object?>{
          'ok': false,
          'available': false,
          'status': 'off',
        };
    }
  });
}

/// Replaces the HTTP client so the AMO lookup returns a public file link (mocked network).
void mockAmoLookupOk() => HttpOverrides.global = _AmoHttpOverrides();

/// Every HTTP request gets a 404 with no socket (mocked offline network). Keeps icon fetches from leaking timers.
void mockNetworkOffline() => HttpOverrides.global = _OfflineHttpOverrides();

class _AmoHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeAmoClient();
}

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FakeAmoClient(status: 404, body: '');
}

const _amoBody =
    '{"current_version":{"file":{"status":"public","url":"https://addons.mozilla.org/firefox/downloads/file/1/test-1.0.xpi"}}}';

class _FakeAmoClient implements HttpClient {
  _FakeAmoClient({this.status = 200, this.body = _amoBody});
  final int status;
  final String body;

  @override
  Duration? connectionTimeout = const Duration(seconds: 15);

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeAmoRequest(status, body);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAmoRequest implements HttpClientRequest {
  _FakeAmoRequest(this.status, this.body);
  final int status;
  final String body;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async => _FakeAmoResponse(status, body);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAmoResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeAmoResponse(this.status, this.body);
  final int status;
  final String body;

  @override
  int get statusCode => status;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
