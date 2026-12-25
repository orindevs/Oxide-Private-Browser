import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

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

  /// When the pending wipe falls due. A resume after this time retries
  /// a wipe that could not run while backgrounded.
  static DateTime? _dueAt;

  /// How many timer retries a failed/unreadable wipe gets before it
  /// waits for the next resume instead of spinning in the background.
  static int _retriesLeft = 0;
  static const int _maxRetries = 5;

  static _ResumeObserver? _observer;

  static void _ensureObserver() {
    if (_observer != null) return;
    try {
      _observer = _ResumeObserver();
      WidgetsBinding.instance.addObserver(_observer!);
    } catch (_) {
      // No binding yet (tests): the timer path still applies, and the
      // next copy retries registering.
      _observer = null;
    }
  }

  /// App returned to the foreground: if a wipe is due (or overdue
  /// because the background read was blocked), run it now, while the
  /// clipboard is readable again.
  static void _onResumed() {
    final due = _dueAt;
    if (_secrets.isEmpty || due == null) return;
    if (DateTime.now().isBefore(due)) return;
    _timer?.cancel();
    _timer = null;
    unawaited(_wipeNow(_generation));
  }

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
    _ensureObserver();
    _dueAt = DateTime.now().add(wipeAfter);
    _retriesLeft = _maxRetries;
    _timer?.cancel();
    _timer = Timer(wipeAfter, () => unawaited(_wipeNow(generation)));
  }

  /// Runs the wipe for [generation]. A newer copy (or a cancel) supersedes it:
  /// that copy has its own timer, and this wipe must not clear it early.
  static Future<void> _wipeNow(int generation) {
    return _serialised(() async {
      if (generation != _generation) return;
      _timer = null;
      if (_secrets.isEmpty) {
        _dueAt = null;
        return;
      }
      // The secret is only forgotten once a read proves what the
      // clipboard holds. Android can block background clipboard reads
      // (null data or a platform error) exactly when the user has
      // switched away to paste; dropping the secret then would leave
      // it on the clipboard indefinitely. An unreadable clipboard
      // keeps the pending wipe, retried on a timer and on resume.
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final current = await Clipboard.getData(Clipboard.kTextPlain);
          if (current == null) break; // unreadable: keep pending
          if (current.text != null && _secrets.contains(current.text)) {
            await Clipboard.setData(const ClipboardData(text: ''));
          }
          // Read succeeded: the secret is either wiped above or the
          // user has copied something else over it. Either way it is
          // no longer on the clipboard.
          _secrets.clear();
          _dueAt = null;
          return;
        } catch (_) {
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(seconds: 1));
            // A copy made while retrying is queued behind this wipe;
            // if it superseded this generation, its own timer owns
            // the (now larger) secret set.
            if (generation != _generation) return;
          }
        }
      }
      // Still pending: retry while retries remain, and always on the
      // next resume (see _onResumed). _dueAt stays in the past so a
      // resume wipes immediately.
      if (generation == _generation && _retriesLeft > 0) {
        _retriesLeft--;
        _timer?.cancel();
        _timer = Timer(
          const Duration(seconds: 15),
          () => unawaited(_wipeNow(generation)),
        );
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
    _dueAt = null;
    _retriesLeft = 0;
    _secrets.clear();
  }
}

/// Forwards app-resume events to [ClipboardWiper._onResumed].
class _ResumeObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ClipboardWiper._onResumed();
    }
  }
}
