import 'dart:async';

import 'package:flutter/services.dart';

/// Clears a copied secret from the clipboard after a delay.
/// The wipe only happens when the clipboard still holds a secret copied here, so
/// something the user copied afterwards is never erased. The timer is static, so
/// it keeps running after the generator sheet is closed.
/// Copies and wipes are serialised on one chain with a generation counter
/// two rapid copies land on the clipboard in call order, only the
/// latest schedules the wipe, and the wipe clears whichever of the copied
/// secrets is still present. Platform errors in the wipe are caught and
/// retried once instead of surfacing as an unhandled async error that leaves
/// the secret behind.
class ClipboardWiper {
  ClipboardWiper._();

  static const Duration delay = Duration(seconds: 30);
  static Timer? _timer;

  /// Every secret copied since the last wipe, so a wipe can still clear an
  /// earlier secret if a later copy failed to land.
  static final Set<String> _secrets = <String>{};

  /// Bumped by every copy and by [cancelPending]; only the latest generation
  /// may schedule a wipe, and a wipe queued for an older one does nothing.
  static int _generation = 0;

  /// Serialises clipboard reads and writes so they cannot interleave.
  static Future<void> _chain = Future<void>.value();

  /// The zone [_chain] was built in. A pending future from a zone that no
  /// longer runs (for example a finished testWidgets fake-async zone) never
  /// completes, so chaining onto it would deadlock every later copy and wipe
  /// (follow-up: the second clipboard test hung for the full timeout
  /// and the generator sheet's copy never landed). Serialisation only has
  /// meaning within one zone, so a new zone starts a fresh chain; the
  /// generation counter still supersedes any wipe queued by the old one.
  static Zone? _chainZone;

  static Future<T> _serialised<T>(Future<T> Function() op) {
    if (!identical(_chainZone, Zone.current)) {
      _chainZone = Zone.current;
      _chain = Future<void>.value();
    }
    final result = _chain.then((_) => op());
    _chain = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Copies [value] and schedules the wipe. A new copy replaces any wipe still waiting.
  static Future<void> copySecret(String value, {Duration wipeAfter = delay}) {
    final generation = ++_generation;
    _timer?.cancel();
    _timer = null;
    return _serialised(() async {
      try {
        await Clipboard.setData(ClipboardData(text: value));
      } catch (_) {
        // The copy may or may not have landed; remember the value so the wipe
        // can clear it if it did, then let the caller see the failure.
        _secrets.add(value);
        if (generation == _generation) _schedule(wipeAfter, generation);
        rethrow;
      }
      _secrets.add(value);
      if (generation != _generation) return;
      _schedule(wipeAfter, generation);
    });
  }

  static void _schedule(Duration wipeAfter, int generation) {
    _timer?.cancel();
    _timer = Timer(wipeAfter, () => unawaited(_wipeNow(generation)));
  }

  /// Runs the wipe for [generation]. A newer copy (or a cancel) supersedes it:
  /// that copy has its own timer, and this wipe must not clear it early.
  static Future<void> _wipeNow(int generation) {
    return _serialised(() async {
      if (generation != _generation) return;
      _timer = null;
      final secrets = Set<String>.of(_secrets);
      _secrets.clear();
      if (secrets.isEmpty) return;
      // One retry: a transient platform error must not leave the secret on
      // the clipboard, and must never become an unhandled async error.
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final current = await Clipboard.getData(Clipboard.kTextPlain);
          if (current?.text != null && secrets.contains(current!.text)) {
            await Clipboard.setData(const ClipboardData(text: ''));
          }
          return;
        } catch (_) {
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(seconds: 1));
            // A copy made while retrying is queued behind this wipe, so the
            // clipboard still holds the pre-copy text; but if that copy
            // superseded this generation, leave the wipe to its timer.
            if (generation != _generation) {
              _secrets.addAll(secrets);
              return;
            }
          }
        }
      }
    });
  }

  /// Test hook: true while a wipe is waiting.
  static bool get isScheduled => _timer != null;

  /// Drops a waiting wipe without touching the clipboard. Used by tests so no timer outlives them.
  static void cancelPending() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _secrets.clear();
  }
}
