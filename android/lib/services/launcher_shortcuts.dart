import '../models/tab_model.dart';

/// Long-press shortcuts on the app icon. Native code maps `oxide://<name>` to these names.
enum LauncherShortcut { newPrivateTab, newOnionTab, search, burn }

LauncherShortcut? parseLauncherShortcut(String? name) => switch (name) {
  'new-private-tab' => LauncherShortcut.newPrivateTab,
  'new-onion-tab' => LauncherShortcut.newOnionTab,
  'search' => LauncherShortcut.search,
  'burn' => LauncherShortcut.burn,
  _ => null,
};

/// Custom Tabs open the page in the phone's own browser, which does not use Oxide's Tor
/// route or private-tab protections. So they are offered only for standard tabs and web addresses,
/// and never for onion addresses. Only offered as an explicit user action, never automatically.
bool customTabAllowed(TabKind kind, String url) {
  if (kind != TabKind.standard) return false;
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
  return host != 'onion' && !host.endsWith('.onion');
}
