// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:async';
import 'dart:io';

/// Reads a response body with a hard byte cap and a hard deadline.
///
/// The cap is enforced while streaming (not from Content-Length, which a
/// hostile endpoint can lie about) and the deadline covers the whole
/// body, not just idle gaps: a slow-drip response that sends one chunk
/// just inside an idle timeout still ends at [timeout]. Throws
/// [HttpException] when the cap is exceeded and [TimeoutException] at
/// the deadline; the subscription is cancelled either way.
///
/// Callers fetching a fixed first-party endpoint must also set
/// `followRedirects = false` on the request, so a redirect cannot carry
/// the request (or a custom header such as an API key) to another host.
Future<List<int>> readBoundedBody(
  Stream<List<int>> body, {
  required int maxBytes,
  required Duration timeout,
}) {
  final completer = Completer<List<int>>();
  final bytes = <int>[];
  late final StreamSubscription<List<int>> sub;
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.completeError(
        TimeoutException('Response body deadline exceeded', timeout),
      );
    }
    unawaited(sub.cancel());
  });
  sub = body.listen(
    (chunk) {
      if (completer.isCompleted) return;
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        completer.completeError(const HttpException('Response body too large'));
        unawaited(sub.cancel());
      }
    },
    onError: (Object e, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(e, st);
    },
    onDone: () {
      if (!completer.isCompleted) completer.complete(bytes);
    },
    cancelOnError: true,
  );
  return completer.future.whenComplete(timer.cancel);
}
