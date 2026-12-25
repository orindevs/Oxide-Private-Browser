import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/app_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_text_scaling.dart';
import 'oxide_glass.dart';
import '../theme/oxide_typography.dart';

/// Bottom toast that matches the prototype's `.toast` element:
/// 16px side insets, 94px from the bottom, 12px radius, #2A2A2E fill, 1px border,
/// 13px text, 1.8 s visible, 0.2 s fade and slide. Replaces Material SnackBars everywhere.
/// An optional action (Q2 decision: undo after closing a tab) shows an accent text button
/// on the right. Action toasts stay for [actionDuration] so there is time to tap them.
class OxideToast {
  OxideToast._();

  static const Duration _visible = Duration(milliseconds: 1800);
  static const Duration actionDuration = Duration(milliseconds: 4000);
  static const Duration _fadeBase = Duration(milliseconds: 200);
  static Duration get _fade => OxideMotion.d(_fadeBase);

  static OverlayEntry? _entry;
  static Timer? _timer;
  static Timer? _fadeTimer;
  static ValueNotifier<bool>? _shown;
  static VoidCallback? _dismiss;

  /// Fully tear down the current toast exactly once — cancel its
  /// timers, remove its entry, dispose its notifier.
  static void _teardownCurrent() {
    _timer?.cancel();
    _timer = null;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _entry?.remove();
    _entry = null;
    _shown?.dispose();
    _shown = null;
    _dismiss = null;
  }

  static void show(
    BuildContext context,
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _teardownCurrent();

    final shown = ValueNotifier<bool>(false);
    _shown = shown;
    late final OverlayEntry entry;
    var hiding = false;

    void hide() {
      if (hiding) return; // Fade/removal runs once only
      hiding = true;
      _timer?.cancel();
      _timer = null;
      if (identical(_shown, shown)) shown.value = false;
      final fadeTimer = Timer(_fade, () {
        // Only tear down if this toast is still the current one; a
        // replacement already disposed this entry/notifier.
        if (identical(_entry, entry)) _teardownCurrent();
      });
      if (identical(_shown, shown)) _fadeTimer = fadeTimer;
    }

    _dismiss = hide;
    entry = OverlayEntry(
      builder: (_) => _ToastView(
        message: message.tr,
        shown: shown,
        actionLabel: actionLabel?.tr,
        onAction: onAction == null
            ? null
            : () {
                onAction();
                hide();
              },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A toast replaced before its first frame must not be shown
      // (its notifier may already be disposed).
      if (identical(_shown, shown)) shown.value = true;
    });

    _timer = Timer(actionLabel == null ? _visible : actionDuration, hide);
  }

  /// Removes the current toast immediately. Used when the screen goes away.
  static void dismiss() => _dismiss?.call();
}

class _ToastView extends StatelessWidget {
  const _ToastView({
    required this.message,
    required this.shown,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final ValueListenable<bool> shown;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 16,
      right: 16,
      bottom: 94,
      child: OxideTextScaling.clamped(
        context,
        ValueListenableBuilder<bool>(
          valueListenable: shown,
          builder: (context, on, child) => IgnorePointer(
            ignoring: !on,
            child: AnimatedOpacity(
              duration: OxideMotion.dIn(context, OxideToast._fadeBase),
              opacity: on ? 1 : 0,
              child: AnimatedSlide(
                duration: OxideMotion.dIn(context, OxideToast._fadeBase),
                offset: on ? Offset.zero : const Offset(0, 0.03),
                child: child,
              ),
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: OxideGlassBox(
              radius: 16,
              overWeb: true,
              padding: EdgeInsetsDirectional.fromSTEB(
                14,
                12,
                onAction == null ? 14 : 6,
                12,
              ),
              child: Row(
                children: [
                  Expanded(
                    // TalkBack announces the toast as it appears; without
                    // a live region it is silent unless focused.
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        message.tr,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: OxideColors.textPrimary,
                          fontSize: 13,
                          fontFamily: OxideTypography.ui,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
                  if (onAction != null && actionLabel != null)
                    TextButton(
                      onPressed: onAction,
                      style: TextButton.styleFrom(
                        foregroundColor: OxideGlass.onGlassAccent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: const Size(48, 44),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      child: Text(
                        actionLabel!,
                        style: const TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
