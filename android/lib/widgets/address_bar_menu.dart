import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/app_language.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_glass.dart';

// Same fixed-dark sheet as the page long-press menu (page_context_sheet.dart),
// so every long-press menu in the browser looks like one family.
const Color _kSheetBorder = Color(0xFF2C2C2E);
const Color _kText = Color(0xFFF2F2F7);
const Color _kTextSecondary = Color(0xFFAEAEB2);

/// Every action the address-bar long-press menu can run (Chrome/Brave parity:
/// long-press the URL bar for Copy / Paste & Go / Share / Edit).
enum AddressAction { copyUrl, copyCleanLink, pasteAndGo, paste, share, editUrl }

/// The actions for one long press, in sheet order.
/// [hasPage] is false on the new-tab page (nothing to copy, share or edit).
/// [extensionPage] hides the website actions (clean link, share), matching
/// the overflow and page long-press menus. Paste actions only appear when
/// the clipboard actually holds text, so the sheet never offers a dead row.
List<AddressAction> addressActionsFor({
  required bool hasPage,
  required bool extensionPage,
  required bool hasClipboard,
}) {
  final out = <AddressAction>[];
  if (hasPage) {
    out.add(AddressAction.copyUrl);
    if (!extensionPage) out.add(AddressAction.copyCleanLink);
  }
  if (hasClipboard) {
    out
      ..add(AddressAction.pasteAndGo)
      ..add(AddressAction.paste);
  }
  if (hasPage) {
    if (!extensionPage) out.add(AddressAction.share);
    out.add(AddressAction.editUrl);
  }
  return out;
}

String addressActionLabel(AddressAction a) => switch (a) {
  AddressAction.copyUrl => 'Copy URL',
  AddressAction.copyCleanLink => 'Copy Clean Link',
  AddressAction.pasteAndGo => 'Paste and Go',
  AddressAction.paste => 'Paste',
  AddressAction.share => 'Share',
  AddressAction.editUrl => 'Edit URL',
};

String _iconFor(AddressAction a) => switch (a) {
  AddressAction.copyUrl || AddressAction.copyCleanLink => 'copy',
  AddressAction.pasteAndGo || AddressAction.paste => 'clipboard',
  AddressAction.share => 'share',
  AddressAction.editUrl => 'edit',
};

/// The address-bar long-press sheet. [onAction] runs after the sheet closes.
Future<void> showAddressBarMenu(
  BuildContext context, {
  required String url,
  required List<AddressAction> actions,
  required void Function(AddressAction action) onAction,
  bool solid = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => OxideGlassSheet(
      overWeb: true,
      solid: solid,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: _kSheetBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                if (url.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Text(
                      url,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 12,
                        color: _kTextSecondary,
                      ),
                    ),
                  ),
                for (final action in actions)
                  InkWell(
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onAction(action);
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          OxideIcon(
                            _iconFor(action),
                            size: 20,
                            color: _kTextSecondary,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Text(
                              addressActionLabel(action).tr,
                              style: const TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 15,
                                color: _kText,
                              ),
                            ),
                          ),
                        ],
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

/// Follow-finger math for dragging the address bar toward the tab grid
/// (down on a top bar, up on a bottom bar). Pure, so it is unit-testable.
abstract final class GridPull {
  /// Pull distance (dp, toward the grid) that commits on release.
  static const double commitDistance = 56;

  /// Distance pulled toward the grid: positive opens, negative is away.
  static double toward(double rawDy, {required bool atBottom}) =>
      atBottom ? -rawDy : rawDy;

  /// Where the pill is drawn for a raw drag of [rawDy]: 1:1 with the finger
  /// up to 72 dp, then rubber-banded, capped so the pill never leaves the
  /// chrome. Dragging away from the grid barely moves it.
  static double visualOffset(double rawDy, {required bool atBottom}) {
    final t = toward(rawDy, atBottom: atBottom);
    final damped = t <= 0
        ? t * 0.2
        : math.min(t, 72.0) + math.min(math.max(t - 72, 0.0) * 0.3, 24.0);
    return atBottom ? -damped : damped;
  }

  /// True once the pull is far enough that release opens the grid.
  static bool pastCommit(double rawDy, {required bool atBottom}) =>
      toward(rawDy, atBottom: atBottom) >= commitDistance;
}

/// A two-finger horizontal swipe: right goes back, left goes forward, the
/// same directions as the edge swipe. Tracked from raw pointer events on the
/// address bar (the page itself belongs to GeckoView, which owns pinch and
/// double-tap zoom there), so it never fights the one-finger tab swipe.
enum HistoryGesture { back, forward }

class TwoFingerSwipeTracker {
  /// Mean travel (dp) of both fingers before the gesture fires.
  static const double commitDistance = 64;

  final Map<int, Offset> _starts = {};
  final Map<int, Offset> _current = {};
  bool _fired = false;
  bool _sawMultiTouch = false;

  /// True while two or more pointers are down.
  bool get active => _current.length >= 2;

  void down(int pointer, Offset position) {
    _starts[pointer] = position;
    _current[pointer] = position;
    if (active) _sawMultiTouch = true;
  }

  /// Returns the gesture once, when both fingers have travelled together
  /// past [commitDistance]. A pinch (fingers moving apart/together, or in
  /// opposite directions) never fires.
  HistoryGesture? move(int pointer, Offset position) {
    if (!_current.containsKey(pointer)) return null;
    _current[pointer] = position;
    if (_fired || !active) return null;
    final deltas = [
      for (final id in _current.keys) _current[id]! - _starts[id]!,
    ];
    // Both fingers must travel the same horizontal way, so a pinch or a
    // one-finger drag with a resting second finger cannot fire.
    if (deltas.any((d) => d.dx.abs() < 24)) return null;
    if (deltas.first.dx.sign != deltas.last.dx.sign) return null;
    final mean = deltas.reduce((a, b) => a + b) / deltas.length.toDouble();
    if (mean.dx.abs() < commitDistance) return null;
    if (mean.dy.abs() > mean.dx.abs() * 0.7) return null;
    _fired = true;
    return mean.dx > 0 ? HistoryGesture.back : HistoryGesture.forward;
  }

  /// Ends one pointer. Returns true when this touch sequence involved two
  /// fingers, so the caller can suppress tap/double-tap handling for it.
  bool up(int pointer) {
    _starts.remove(pointer);
    _current.remove(pointer);
    final multi = _sawMultiTouch;
    if (_current.isEmpty) {
      _fired = false;
      _sawMultiTouch = false;
    }
    return multi;
  }
}
