import 'dart:async';

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/drm_support.dart';
import '../services/platform_service.dart';
import '../state/private_session.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';

/// Root navigator, so a permission prompt can open from any screen ("Ask first").
final GlobalKey<NavigatorState> oxideNavigatorKey = GlobalKey<NavigatorState>();

typedef _QueuedPrompt = ({
  Map<String, dynamic> event,
  DateTime enqueuedAt,
  DateTime deadline,
});

// Plain label for a native permission key (camera, mic, location,
// notifications, autoplay, drm); unknown keys are shown verbatim.
String _kindLabel(String kind) => switch (kind) {
  'camera' => 'Camera'.tr,
  'mic' => 'Microphone'.tr,
  'location' => 'Location'.tr,
  'notifications' => 'Notifications'.tr,
  'autoplay' => 'Autoplay'.tr,
  'drm' => 'DRM'.tr,
  _ => kind.tr,
};

/// Listens for native permission requests and shows them one at a time.
/// A prompt that is dismissed counts as Block. Native also denies after 60 seconds,
/// so the Dart side expires prompts on the same clock: a queued prompt
/// older than the native deadline is dropped (answered Block if still possible)
/// instead of being shown after native already denied it, the visible dialog
/// auto-dismisses at its deadline, and a malformed event can never wedge the queue.
/// Native events identify the requesting tab (`tabId`, `tabKind`:
/// standard|private|tor|container, `foreground`, `expiresAtMs` epoch ms).
/// The kind is shown in the prompt so a Tor/private/container request cannot
/// be mistaken for a standard-tab one, a prompt past `expiresAtMs` is never
/// shown, and a (no longer expected) background prompt is refused outright.
/// While the private tabs are locked
/// ([privateLockedProvider]) prompts are held in the queue instead of being
/// shown under the lock overlay, a dialog already up is dismissed as Block
/// when the lock engages, and a held prompt that expires before unlock is
/// refused without ever being shown. The lock state is read through the
/// [ProviderScope] above the root navigator, so `main.dart` needs no wiring;
/// the constructor parameters exist as test seams.
class PermissionPromptListener {
  PermissionPromptListener({
    bool Function()? isPrivateLocked,
    Stream<Map<String, dynamic>>? events,
    Future<void> Function(int id, bool allow)? respond,
    DateTime Function()? now,
  }) : _isPrivateLockedOverride = isPrivateLocked,
       _respondOverride = respond,
       _now = now ?? DateTime.now {
    _sub = (events ?? PlatformService.instance.permissionEvents).listen(
      _enqueue,
    );
  }

  /// Native denial deadline. The UI gives up slightly earlier so an Allow tap
  /// is never sent for a request native has already denied.
  static const Duration nativeDeadline = Duration(seconds: 60);
  static const Duration uiDeadline = Duration(seconds: 55);

  /// Safety margin before the native `expiresAtMs` instant: an answer sent
  /// in the last second could race the native denial.
  static const Duration expiryGuard = Duration(seconds: 1);

  /// DRM-only prompt wording, or null for other permissions. When this
  /// phone has no Widevine (`drmAvailable == false` from native) there is
  /// no Allow button — just the plain reason playback cannot work.
  /// Unknown availability (older native) still prompts normally.
  static ({String title, String body, bool canAllow})? drmPrompt({
    required String host,
    required List<String> kinds,
    Object? tabKind,
    Object? drmAvailable,
  }) {
    if (kinds.length != 1 || kinds.single != 'drm') return null;
    if (drmAvailable == false) {
      return (
        title: 'Protected video unavailable'.tr,
        body: drmUnavailableText,
        canAllow: false,
      );
    }
    final lines = <String>[
      '{0} wants to play protected (DRM) video.'.trf([host]),
      drmIdentifierWarning,
      if (tabKind == 'tor' || tabKind == 'private')
        'In a Tor or private tab this identifier could link the video '
                'to this phone, even though the tab itself is private.'
            .tr,
    ];
    return (
      title: 'Allow protected video?'.tr,
      body: lines.join('\n\n'),
      canAllow: true,
    );
  }

  /// Human label for a native `tabKind`, or null when absent/unknown (the
  /// prompt then simply does not claim a tab kind).
  static String? tabKindLabel(Object? tabKind) => switch (tabKind) {
    'standard' => 'Standard tab',
    'private' => 'Private tab',
    'tor' => 'Tor tab',
    'container' => 'Container tab',
    _ => null,
  };

  /// When this prompt must stop being answerable: 55 s after it arrived
  /// (the UI deadline), or just before native `expiresAtMs`, whichever is
  /// sooner. A bogus far-future expiry cannot extend the UI deadline, and
  /// a past expiry yields a deadline already gone (drop + refuse).
  static DateTime deadlineFor({
    required DateTime enqueuedAt,
    Object? expiresAtMs,
  }) {
    var deadline = enqueuedAt.add(uiDeadline);
    if (expiresAtMs is num && expiresAtMs > 0) {
      final guarded = DateTime.fromMillisecondsSinceEpoch(expiresAtMs.toInt())
          .subtract(expiryGuard);
      if (guarded.isBefore(deadline)) deadline = guarded;
    }
    return deadline;
  }

  final bool Function()? _isPrivateLockedOverride;
  final Future<void> Function(int id, bool allow)? _respondOverride;
  final DateTime Function() _now;

  StreamSubscription<Map<String, dynamic>>? _sub;

  /// Flood bound: at most this many prompts wait at once; the rest are
  /// refused at once instead of queueing minutes of dialogs.
  static const int maxQueued = 5;

  /// Permissions Oxide can describe and grant. Anything else (or an
  /// empty list) is refused, never shown as a plain Allow.
  static const Set<String> knownKinds = {
    'camera',
    'mic',
    'location',
    'notifications',
    'autoplay',
    'drm',
  };

  final List<_QueuedPrompt> _queue = [];

  /// Hosts the user just blocked, so a page cannot re-ask at once.
  final Map<String, DateTime> _blockedAt = {};
  bool _showing = false;
  bool _disposed = false;

  ProviderContainer? _lockContainer;
  ProviderSubscription<bool>? _lockSub;
  Timer? _heldPurgeTimer;
  void Function()? _dismissCurrent;

  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _heldPurgeTimer?.cancel();
    _lockSub?.close();
    _queue.clear();
    // A dialog left up by a disposed listener would answer into the void;
    // dismiss it as Block instead.
    _dismissCurrent?.call();
    _dismissCurrent = null;
  }

  /// Re-check the queue after the lock state changed. Only needed when a
  /// test seam supplied the constructor's `isPrivateLocked` (the app path
  /// listens to [privateLockedProvider] itself).
  void notifyLockChanged() => _showNext();

  void _enqueue(Map<String, dynamic> event) {
    if (_disposed) return;
    // Validate before queueing: a bad event must not wedge the queue.
    if (event['id'] is! num) return;
    final id = (event['id'] as num).toInt();
    // Background-tab prompts no longer arrive; if one ever does,
    // refuse it rather than asking about a tab the user is not looking at.
    if (event['foreground'] == false) {
      unawaited(_respond(id, false));
      return;
    }
    final enqueuedAt = _now();
    final rawKinds = event['kinds'];
    final kinds = rawKinds is List
        ? rawKinds.map((e) => e.toString()).toList()
        : <String>[];
    // Never ask the user to Allow a permission Oxide cannot name.
    if (kinds.isEmpty || kinds.any((k) => !knownKinds.contains(k))) {
      unawaited(_respond(id, false));
      return;
    }
    final host = '${event['host'] ?? ''}';
    final blockedAt = _blockedAt[host];
    if (blockedAt != null &&
        enqueuedAt.difference(blockedAt) < const Duration(seconds: 30)) {
      unawaited(_respond(id, false));
      return;
    }
    // Coalesce duplicates and cap the queue: excess requests are
    // refused now rather than shown one after another.
    final dupe = _queue.any((q) {
      final qKinds = q.event['kinds'];
      return '${q.event['host'] ?? ''}' == host &&
          '${q.event['tabId'] ?? ''}' == '${event['tabId'] ?? ''}' &&
          qKinds is List &&
          qKinds.map((e) => e.toString()).join(',') == kinds.join(',');
    });
    if (dupe || _queue.length >= maxQueued) {
      unawaited(_respond(id, false));
      return;
    }
    _queue.add((
      event: event,
      enqueuedAt: enqueuedAt,
      deadline: deadlineFor(
        enqueuedAt: enqueuedAt,
        expiresAtMs: event['expiresAtMs'],
      ),
    ));
    _ensureLockSubscription();
    _showNext();
  }

  bool _expired(_QueuedPrompt item) => !item.deadline.isAfter(_now());

  bool _isLocked() {
    final override = _isPrivateLockedOverride;
    if (override != null) return override();
    final context = oxideNavigatorKey.currentContext;
    if (context == null) return false;
    try {
      return ProviderScope.containerOf(
        context,
        listen: false,
      ).read(privateLockedProvider);
    } catch (_) {
      // No ProviderScope above the navigator (test harnesses only; the app
      // always has one). The lock overlay cannot be up either, so showing
      // the prompt is the pre- behaviour.
      return false;
    }
  }

  /// Wake on unlock, and dismiss a visible dialog as Block the moment the
  /// lock engages so it cannot be answered (or read) under the overlay and
  /// does not reappear stale after unlock.
  void _ensureLockSubscription() {
    if (_isPrivateLockedOverride != null || _disposed) return;
    final context = oxideNavigatorKey.currentContext;
    if (context == null) return;
    final ProviderContainer container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } catch (_) {
      return;
    }
    if (identical(container, _lockContainer) && _lockSub != null) return;
    _lockSub?.close();
    _lockContainer = container;
    _lockSub = container.listen<bool>(privateLockedProvider, (prev, next) {
      if (_disposed) return;
      if (next) {
        _dismissCurrent?.call();
      } else {
        _showNext();
      }
    });
  }

  /// While held behind the lock, still refuse prompts at their deadline so
  /// native is answered promptly and nothing stale surfaces after unlock.
  void _scheduleHeldPurge() {
    _heldPurgeTimer?.cancel();
    if (_queue.isEmpty) return;
    var earliest = _queue.first.deadline;
    for (final item in _queue) {
      if (item.deadline.isBefore(earliest)) earliest = item.deadline;
    }
    final wait = earliest.difference(_now());
    _heldPurgeTimer = Timer(wait.isNegative ? Duration.zero : wait, () {
      if (!_disposed) _showNext();
    });
  }

  Future<void> _respond(int id, bool allow) async {
    try {
      final override = _respondOverride;
      if (override != null) {
        await override(id, allow);
      } else {
        // Contract: respondPermission(id, allow); answering an id native
        // has already expired is harmless (denied there by default).
        await PlatformService.instance.respondPermission(id, allow);
      }
    } catch (_) {
      // Native side gone/expired: the request is denied by default there.
    }
  }

  Future<void> _showNext() async {
    if (_showing || _disposed) return;
    _showing = true;
    try {
      while (!_disposed && _queue.isNotEmpty) {
        // Drop stale entries first; they were already denied natively.
        // This runs even while locked, so expired held prompts are refused
        // and never shown after unlock.
        // Deadlines need not be in arrival order (expiresAtMs varies), so
        // purge every expired entry, not just the head.
        final stale = _queue.where(_expired).toList();
        if (stale.isNotEmpty) {
          _queue.removeWhere(_expired);
          for (final item in stale) {
            await _respond((item.event['id'] as num).toInt(), false);
          }
          continue;
        }
        if (_isLocked()) {
          // Hold, do not show under the lock overlay. The lock listener
          // re-enters on unlock; the purge timer refuses at the deadline.
          _ensureLockSubscription();
          _scheduleHeldPurge();
          break;
        }
        final context = oxideNavigatorKey.currentContext;
        if (context == null) {
          // No UI yet: deny so the page is not left waiting.
          final e = _queue.removeAt(0);
          await _respond((e.event['id'] as num).toInt(), false);
          continue;
        }
        final item = _queue.removeAt(0);
        final event = item.event;
        final id = (event['id'] as num).toInt();
        final rawHost = event['host'];
        final host = rawHost is String && rawHost.isNotEmpty
            ? rawHost
            : 'This site'.tr;
        final rawKinds = event['kinds'];
        final kinds = rawKinds is List
            ? rawKinds.map((e) => e.toString()).toList()
            : <String>[];
        final tabLabel = tabKindLabel(event['tabKind']);
        final remaining = item.deadline.difference(_now());
        if (remaining <= Duration.zero) {
          await _respond(id, false);
          continue;
        }
        // Auto-dismiss at the deadline (counts as Block) so queued prompts
        // behind this one still get shown inside their own window.
        if (!context.mounted) {
          await _respond(id, false);
          continue;
        }
        Timer? expiry;
        final allow = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) {
            void dismissAsBlock() {
              if (ctx.mounted && (ModalRoute.of(ctx)?.isCurrent ?? false)) {
                Navigator.of(ctx).pop(false);
              }
            }

            _dismissCurrent = dismissAsBlock;
            expiry ??= Timer(remaining, dismissAsBlock);
            final request = kinds.isEmpty
                ? '{0} wants to use a device permission.'.trf([host])
                : '{0} wants to use: {1}.'.trf([
                    host,
                    kinds.map(_kindLabel).join(', '),
                  ]);
            final drm = drmPrompt(
              host: host,
              kinds: kinds,
              tabKind: event['tabKind'],
              drmAvailable: event['drmAvailable'],
            );
            final body =
                drm?.body ??
                (tabLabel == null
                    ? request
                    : '{0}\n\nRequested from a {1}.'.trf([
                        request,
                        tabLabel.tr,
                      ]));
            return AlertDialog(
              backgroundColor: OxideColors.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: OxideColors.borderSubtle),
              ),
              title: Text(
                drm?.title ?? 'Allow {0}?'.trf([host]),
                style: OxideTypography.screenHeader,
              ),
              content: Text(
                body,
                style: TextStyle(
                  color: OxideColors.textSecondary,
                  fontFamily: OxideTypography.ui,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(
                    (drm != null && !drm.canAllow) ? 'OK'.tr : 'Block'.tr,
                    style: TextStyle(color: OxideColors.textSecondary),
                  ),
                ),
                if (drm?.canAllow ?? true)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(
                      'Allow'.tr,
                      style: TextStyle(
                        color: OxideColors.accentPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            );
          },
        ).whenComplete(() => expiry?.cancel());
        _dismissCurrent = null;
        // If we expired (or the lock engaged) while the dialog was up,
        // Allow is too late: native has denied / the answer was not given
        // in the clear. Only honour an answer inside the window.
        final inTime = !_expired(item) && !_isLocked();
        final granted = inTime && (allow ?? false);
        if (!granted && rawHost is String && rawHost.isNotEmpty) {
          _blockedAt[rawHost] = _now();
        }
        await _respond(id, granted);
      }
    } catch (_) {
      // A bad event/dialog error must never leave _showing stuck.
    } finally {
      _showing = false;
    }
    // Events may have arrived while the loop was unwinding. Held prompts
    // stay held until unlock (lock listener) or expiry (purge timer).
    if (!_disposed && _queue.isNotEmpty && !_isLocked()) _showNext();
  }
}
