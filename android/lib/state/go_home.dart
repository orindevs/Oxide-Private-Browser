import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/gecko_engine.dart';
import 'browser_provider.dart';

/// Sends the active tab to Home. The tab state changes first, then the native page of that tab is
/// released, so the old content cannot stay visible under the next address. Every Home action goes through here.
void goHomeActiveTab(WidgetRef ref) {
  final id = ref.read(browserProvider).activeTab?.id;
  ref.read(browserProvider.notifier).goHomeActive();
  if (id != null) unawaited(GeckoPageChannel.goHome(id));
}
