import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../services/tor_exit.dart';

enum TorPhase { off, starting, connected, error }

class TorStatus {
  final TorPhase phase;
  final int bootstrap; // 0.100
  final String? error;
  final int circuitsRotated;

  /// Tor's own stage text while bootstrapping. Empty when unknown.
  final String summary;

  /// A Tor setting (circuit dirtiness) has not been accepted by Tor yet
  ///. Native status payloads carry it as `configPending`.
  final bool configPending;

  /// Bridges changed while Tor was starting/running and only take effect
  /// after a restart. Native payloads carry `restartRequired`;
  /// if no restart happens, Tor stops with `bridge_restart_required`
  /// rather than running without the configured bridges.
  final bool restartRequired;

  const TorStatus({
    this.phase = TorPhase.off,
    this.bootstrap = 0,
    this.error,
    this.circuitsRotated = 0,
    this.summary = '',
    this.configPending = false,
    this.restartRequired = false,
  });

  bool get isActive => phase == TorPhase.connected;
}

final torProvider = StateNotifierProvider<TorNotifier, TorStatus>(
  (ref) => TorNotifier(ref.read(torExitStateProvider.notifier)),
);

/// Reads the exit relay and the whole standard circuit from the local control port.
/// Tests replace it so they never touch the native side. Nothing here sends a request outside Tor.
final torExitLoaderProvider = Provider<Future<TorExit> Function()>(
  (ref) => TorExit.load,
);

/// The one exit of the standard circuit that the Tor Home card and the circuit sheet both show.
/// It is read on the same loader, and New Circuit refreshes it. A read that finishes after a newer read is dropped,
/// so an old circuit can never overwrite a new one. `null` means not read yet or Tor is off.
class TorExitStateNotifier extends StateNotifier<TorExit?> {
  TorExitStateNotifier([Future<TorExit> Function()? loader])
    : _load = loader ?? TorExit.load,
      super(null);

  final Future<TorExit> Function() _load;
  int _seq = 0;

  Future<void> refresh() async {
    final seq = ++_seq;
    final e = await _load();
    if (seq != _seq) return;
    state = e;
  }

  /// Tor turned off: the old exit no longer applies.
  void clear() {
    _seq++;
    state = null;
  }
}

final torExitStateProvider =
    StateNotifierProvider<TorExitStateNotifier, TorExit?>(
      (ref) => TorExitStateNotifier(ref.read(torExitLoaderProvider)),
    );

/// Readable text for a Tor error. Codes come from the native side; full sentences pass through.
String torErrorText(String? code) {
  if (code == null || code.isEmpty) {
    return 'Tor could not start. Onion pages stay blocked.';
  }
  // Full native sentences stay in logs; users get plain text.
  if (code.contains(' ')) {
    // Only Oxide's own curated bridge notice passes through.
    if (code.startsWith('Snowflake is not available') ||
        code.startsWith('obfs4 is not available')) return code;
    return 'Tor could not start. Onion pages stay blocked.';
  }
  return switch (code) {
    'bootstrap_timeout' => 'Tor took too long to connect. Try again.',
    'offline' => 'You are offline. Tor needs an internet connection. Reconnect, then try again.',
    'bridge_config_failed' =>
      'Custom bridges could not be applied, so Tor did not start.',
    'bridge_restart_required' => 'Your bridge settings changed, so Tor stopped instead of running without them. Start Tor again to use the new bridges.',
    'route_not_acknowledged' => 'Tor connected, but onion pages could not be routed through it, so they stay blocked. Try again.',
    'proxy_failed' || 'socks_port_unavailable' => 'Tor could not open its local proxy, so onion pages stay blocked. Try again.',
    'torrc_write_failed' =>
      'Tor settings could not be written, so Tor did not start.',
    'newnym_failed' => 'Tor could not build a new circuit. Try again.',
    'tor_disconnected' ||
    'tor_stopped' ||
    'stopped' => 'Tor stopped unexpectedly.',
    'unavailable' =>
      'Tor is not available in this build. Onion pages stay blocked.',
    _ => 'Tor could not start. Onion pages stay blocked.',
  };
}

/// Stage text under the Tor progress bar. Tor's own summary wins when it is sent.
/// Otherwise the percentage picks a stage, so the text is never empty.
String torStageText(int percent, String summary) {
  if (summary.trim().isNotEmpty) return summary.trim();
  if (percent >= 100) return 'Connected';
  if (percent >= 90) return 'Building encrypted circuit';
  if (percent >= 80) return 'Finishing handshake';
  if (percent >= 50) return 'Loading relay descriptors';
  if (percent >= 25) return 'Loading network consensus';
  if (percent >= 5) return 'Connecting to a directory server';
  return 'Starting Tor';
}

/// Drives Onion routing from the Dart side.
/// Start, stop and New Circuit are serialised through one queue: a
/// reopen during a stop queues a restart after it, and a close during a start
/// queues the stop after it, so the final native state matches the last
/// intent instead of whichever platform call happened to land last.
class TorNotifier extends StateNotifier<TorStatus> {
  TorNotifier(this._exit) : super(const TorStatus()) {
    _sub = PlatformService.instance.torEvents.listen(_onEvent, onError: (_) {});
  }

  /// The shared exit state: refreshed after New Circuit, cleared on stop.
  final TorExitStateNotifier _exit;

  StreamSubscription<Map<String, dynamic>>? _sub;

  /// Last intent recorded synchronously at call time: true after
  /// [ensureRunning], false after [stop] (or a blocked-bridge refusal).
  /// Native events that contradict it are stale (e.g. a "connected" event
  /// from a start that a later stop has already superseded) and are dropped.
  bool _desiredRunning = false;

  /// Tail of the serialised operation queue. Never completes with an error.
  Future<void> _tail = Future<void>.value();

  /// The queued/running start, so repeated [ensureRunning] calls coalesce
  /// into one native start instead of queueing retries behind a failure.
  Future<void>? _pendingStart;

  /// Bumped whenever intent flips to "stop", so a start queued before the
  /// stop is never coalesced with an [ensureRunning] issued after it.
  int _stopSeq = 0;
  int _pendingStartSeq = -1;

  Future<T> _enqueue<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  void _set(TorStatus next) {
    if (mounted) state = next;
  }

  void _onEvent(Map<String, dynamic> e) {
    if (!mounted) return;
    final phase = switch ('${e['state'] ?? ''}') {
      'starting' => TorPhase.starting,
      'connected' => TorPhase.connected,
      'error' => TorPhase.error,
      'off' => TorPhase.off,
      _ => state.phase,
    };
    // A start/connect event after the last intent became "stop" belongs to
    // the superseded start; believing it would claim Tor runs (and unblock
    // direct icon fetches) while the queued stop is still landing.
    if (!_desiredRunning &&
        (phase == TorPhase.starting || phase == TorPhase.connected)) {
      return;
    }
    // Tor dying while it is wanted is an error, not a clean "off": phase off
    // re-allows direct network activity that must stay blocked (fail closed).
    final effective = (_desiredRunning && phase == TorPhase.off)
        ? TorPhase.error
        : phase;
    state = TorStatus(
      phase: effective,
      bootstrap: (e['bootstrap'] as num?)?.toInt() ?? state.bootstrap,
      error: effective == TorPhase.error
          ? (e['error'] as String? ?? state.error ?? 'tor_stopped')
          : e['error'] as String?,
      circuitsRotated: state.circuitsRotated,
      summary: (e['summary'] as String?) ?? '',
      // Absent keys (older native) keep the last known values
      // instead of silently clearing a pending/restart state.
      configPending: e.containsKey('configPending')
          ? e['configPending'] == true
          : state.configPending,
      restartRequired: e.containsKey('restartRequired')
          ? e['restartRequired'] == true
          : state.restartRequired,
    );
  }

  /// Starts Tor unless the selected bridge needs a transport this build lacks.
  /// In that case Tor is not started and the error is shown instead, so nothing goes direct.
  Future<void> ensureRunning({String? blockedReason}) {
    if (blockedReason != null) {
      _desiredRunning = false;
      _stopSeq++;
      return _enqueue(() async {
        // A blocked bridge must never leave a Tor started with other bridges
        // running behind the error message.
        if (state.phase == TorPhase.connected ||
            state.phase == TorPhase.starting) {
          await _stopNative();
        }
        _set(
          TorStatus(
            phase: TorPhase.error,
            error: blockedReason,
            circuitsRotated: state.circuitsRotated,
            configPending: state.configPending,
            restartRequired: state.restartRequired,
          ),
        );
      });
    }
    _desiredRunning = true;
    final pending = _pendingStart;
    if (pending != null && _pendingStartSeq == _stopSeq) return pending;
    late final Future<void> start;
    start = _enqueue(() async {
      try {
        if (!_desiredRunning) {
          return; // a stop superseded this start before it ran
        }
        if (state.phase == TorPhase.connected ||
            state.phase == TorPhase.starting) {
          return;
        }
        _set(
          TorStatus(
            phase: TorPhase.starting,
            circuitsRotated: state.circuitsRotated,
            configPending: state.configPending,
            restartRequired: state.restartRequired,
          ),
        );
        Map<String, dynamic> r;
        try {
          r = await PlatformService.instance.startTor();
        } catch (_) {
          r = const {'ok': false, 'reason': 'unavailable'};
        }
        if (r['ok'] != true) {
          _set(
            TorStatus(
              phase: TorPhase.error,
              error: '${r['reason'] ?? r['message'] ?? 'unavailable'}',
              circuitsRotated: state.circuitsRotated,
              configPending: state.configPending,
              restartRequired: state.restartRequired,
            ),
          );
        }
        // On success the native event stream reports bootstrap/connected.
      } finally {
        if (identical(_pendingStart, start)) _pendingStart = null;
      }
    });
    _pendingStart = start;
    _pendingStartSeq = _stopSeq;
    return start;
  }

  Future<bool> newCircuit() {
    // Captured at call time: a burn that closed the last onion tab has
    // already recorded "stop" intent, and stopping kills the circuits, so
    // rotating after that stop is a successful no-op, not a failure.
    final wanted = _desiredRunning;
    return _enqueue(() async {
      // Burn no-op only when Tor is actually off by the time this runs (the
      // queued stop ahead of it has landed). If Tor is still connected the
      // rotation must really happen — never fake success.
      if (!wanted && state.phase == TorPhase.off) return true;
      if (state.phase != TorPhase.connected && state.phase != TorPhase.starting) {
        return false;
      }
      Map<String, dynamic> r;
      try {
        r = await PlatformService.instance.newTorCircuit();
      } catch (_) {
        return false;
      }
      final ok = r['ok'] == true;
      if (ok) {
        _set(
          TorStatus(
            phase: state.phase,
            bootstrap: state.bootstrap,
            circuitsRotated: state.circuitsRotated + 1,
            summary: state.summary,
            configPending: state.configPending,
            restartRequired: state.restartRequired,
          ),
        );
        // The Home card and the circuit sheet share one exit. Reading it again here, after NEWNYM,
        // moves both together.
        await _exit.refresh();
      }
      return ok;
    });
  }

  /// Stops Tor. A native failure is surfaced as [TorPhase.error] instead of
  /// claiming "off" while Tor may still be running.
  Future<void> stop() {
    _desiredRunning = false;
    _stopSeq++;
    return _enqueue(() async {
      if (state.phase == TorPhase.off) {
        _exit.clear();
        return;
      }
      await _stopNative();
    });
  }

  Future<void> _stopNative() async {
    Map<String, dynamic> r;
    try {
      r = await PlatformService.instance.stopTor();
    } catch (_) {
      r = const {'ok': false, 'reason': 'unavailable'};
    }
    if (r['ok'] == true) {
      _exit.clear();
      _set(TorStatus(circuitsRotated: state.circuitsRotated));
    } else {
      // Keep the exit state: Tor may still be running, so it still applies.
      _set(
        TorStatus(
          phase: TorPhase.error,
          error: '${r['reason'] ?? r['message'] ?? 'tor_stopped'}',
          circuitsRotated: state.circuitsRotated,
          configPending: state.configPending,
          restartRequired: state.restartRequired,
        ),
      );
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
