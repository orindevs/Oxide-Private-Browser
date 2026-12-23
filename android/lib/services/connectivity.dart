import 'package:flutter/services.dart';

/// Whether the phone currently has a network with internet capability.
/// Reads only Android's network state (ConnectivityManager) through the
/// existing addons channel; it sends nothing and starts no engine. Returns
/// null when the state cannot be read (no native side, channel error), so
/// callers never claim "offline" on a guess: null means unknown, and the
/// load itself is allowed to decide.
Future<bool?> networkOnline() async {
  try {
    return await const MethodChannel('org.oxide.browser/addons')
        .invokeMethod<bool>('networkOnline');
  } catch (_) {
    return null;
  }
}
