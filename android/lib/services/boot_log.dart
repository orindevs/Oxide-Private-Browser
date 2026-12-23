// BOOT_DEBUG (temporary): sends boot lines to the native boot log (filesDir/oxide_boot.txt, read in
// BootLogActivity). Remove, or gate on a release flag, with every BOOT_DEBUG call site before release.
// Privacy: messages are scrubbed here (URLs and host-like tokens removed) and again natively (BootLogger.scrub). Callers
// pass event names and values, never page content. Stack frames keep their file names (for example main.dart), so they
// are scrubbed for URLs only.
// Fallback: if the channel is not ready, lines wait in memory (up to [_pendingMax], oldest dropped) and go out on the next
// call. There is no pure-Dart file fallback: the app has no path_provider dependency, so the directory is not known here.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_console.dart';

const MethodChannel _bootChannel = MethodChannel('org.oxide.browser/boot');

/// Lines waiting for the channel. Each line is a {tag, msg} map.
final List<Map<String, String>> _pending = <Map<String, String>>[];
const int _pendingMax = 50;
bool _flushing = false;

/// Removes URLs, bare hosts, IP addresses, paths, queries and email addresses
/// (the shared [redactForLog]), collapses whitespace, and caps the length.
/// The old host-only pattern left the `/path?query` after a host and the part
/// before `@` in an email address. For messages.
String bootScrub(String input, {int max = 300}) {
  final s = redactForLog(input).replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length > max ? '${s.substring(0, max)}...' : s;
}

/// Removes URLs only, so file names in stack frames stay readable. For frames.
String bootScrubFrame(String input, {int max = 200}) {
  final s = redactUrlsForLog(input).replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length > max ? '${s.substring(0, max)}...' : s;
}

/// Writes one boot line. [tag] is a short name such as "main", "tabs" or "dart".
void bootLog(String msg, {String tag = 'dart'}) {
  _pending.add(<String, String>{'tag': tag, 'msg': bootScrub(msg)});
  while (_pending.length > _pendingMax) {
    _pending.removeAt(0);
  }
  _flush();
}

/// Writes an error: the exception class, the scrubbed message, and the top stack frames. Never throws.
void bootLogError(Object error, StackTrace? stack, {String where = 'flutter'}) {
  try {
    bootLog(
      'error $where ${error.runtimeType}: ${bootScrub(error.toString(), max: 240)}',
      tag: 'error',
    );
    final frames = (stack?.toString() ?? '')
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .take(6);
    for (final frame in frames) {
      bootLog('  at ${bootScrubFrame(frame)}', tag: 'error');
    }
  } catch (_) {
    // Logging must never raise a second error.
  }
}

/// Tells native the first frame has been drawn. Native then cancels the 5 s watchdog. Never throws.
void bootFirstFrame() {
  _bootChannel.invokeMethod<bool>('firstFrame').catchError((Object _) => false);
}

/// Lines waiting for the channel (tests only).
@visibleForTesting
int get bootPendingCountForTest => _pending.length;

Future<void> _flush() async {
  if (_flushing) return;
  _flushing = true;
  try {
    while (_pending.isNotEmpty) {
      final line = _pending.first;
      try {
        await _bootChannel.invokeMethod<bool>('log', line);
      } catch (_) {
        // The channel is not ready. Keep the line and retry on the next call.
        break;
      }
      _pending.removeAt(0);
    }
  } finally {
    _flushing = false;
  }
}
