// Close All Tabs. It covers the current mode only and always asks first.
// Standard, private and Tor (onion) tabs never close each other.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../models/tab_model.dart';
import '../services/thumbnail_store.dart';
import '../state/browser_provider.dart';
import '../state/webview_provider.dart';
import '../widgets/oxide_toast.dart';
import 'predictive_back_dismiss.dart';
import '../theme/oxide_haptics.dart';

/// The copy of the confirmation for one mode. Plural and singular are both handled.
String closeAllTitleFor(TabKind kind) => switch (kind) {
  TabKind.standard => 'Close all tabs?',
  TabKind.privateTab => 'Close all private tabs?',
  TabKind.onion => 'Close all Tor tabs?',
};

/// Asks, then closes every tab of [kind] only — for standard tabs,
/// only the active Space's, so another Space's tabs are never closed
/// unseen. A standard close leaves one fresh standard Home in that Space.
/// Returns true when tabs were closed.
Future<bool> confirmCloseAllTabsOfKind(
  BuildContext context,
  WidgetRef ref,
  TabKind kind,
) async {
  final count = ref.read(browserProvider).visibleTabsForKind(kind).length;
  if (count == 0) {
    OxideToast.show(context, 'No tabs to close in this mode.'.tr);
    return false;
  }
  final ok = await showDialog<bool>(
    context: context,
    // Predictive-back preview: swipe-back shrinks the dialog
    // and commits to Cancel (pop with no result), never to Close all.
    builder: (ctx) => PredictiveBackDismiss(
      sheet: false,
      child: AlertDialog(
        title: Text(closeAllTitleFor(kind).tr),
        content: Text(
          count == 1
              ? 'This closes {0} tab in this mode. It cannot be undone.'.trf([
                  count,
                ])
              : 'This closes {0} tabs in this mode. It cannot be undone.'.trf([
                  count,
                ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () {
              OxideHaptics.heavy();
              Navigator.pop(ctx, true);
            },
            child: Text(
              'Close all'.tr,
              style: TextStyle(color: Color(0xFFE5484D)),
            ),
          ),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return false;
  final closed = ref.read(browserProvider.notifier).closeTabsOfKind(kind);
  final pages = ref.read(webViewManagerProvider);
  for (final id in closed) {
    pages.disposeTab(id);
    ThumbnailStore.remove(id);
  }
  if (kind == TabKind.standard) {
    ref.read(browserProvider.notifier).createTab(kind: TabKind.standard);
  }
  return true;
}
