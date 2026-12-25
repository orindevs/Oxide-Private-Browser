/// Clear offline wording, used when the phone has no internet connection.
/// It names what still works, so the error page is not a dead end.
String offlineLoadMessage({bool tor = false}) => tor
    ? 'You are offline. Tor needs an internet connection, so this page '
          'cannot load yet. Home, your Reading List and Downloads still '
          'work. Reconnect, then try again.'
    : 'You are offline. This page cannot load without an internet '
          'connection. Home, your Reading List and Downloads still work. '
          'Reconnect, then try again.';

/// True for GeckoView error categories that can simply mean "no
/// connection" (offline, DNS, or a network failure). Those get a
/// connectivity check before the card blames the site; certificate,
/// scheme and policy failures never do.
bool loadErrorMayBeOffline(String? category) =>
    category == 'offline' || category == 'host' || category == 'network';

/// Plain-language text for a failed main-frame load. Codes are the old WebView error codes; the GeckoView path maps its categories to the same text.
String loadErrorMessage(
  int code, {
  bool onion = false,
  bool tor = false,
  bool offline = false,
}) {
  // A certificate failure is a TLS warning first, even in a Tor/onion
  // tab: "Tor could not reach this site" would hide that the connection
  // could not be verified and invite a retry instead.
  if (code == -11) {
    return "The site's security certificate could not be verified.";
  }
  if (offline) return offlineLoadMessage(tor: tor || onion);
  if (onion) {
    return 'Tor could not reach this onion site. Check that Tor is connected, then try again.';
  }
  if (tor) {
    return 'Tor could not reach this site. Check that Tor is connected, then try again.';
  }
  switch (code) {
    case -2: // host lookup
      return "The site's address could not be found. Check the spelling or your connection.";
    case -6: // connect
    case -7: // io
    case -8: // timeout
      return 'The site did not respond. Check your connection and try again.';
    case -10: // unsupported scheme
      return "This kind of link can't be opened in the browser.";
    case -11: // SSL handshake
      return "The site's security certificate could not be verified.";
    default:
      return 'The page could not be loaded.';
  }
}

/// True when [url] points at a .onion host.
bool isOnionUrl(String? url) {
  final host = (Uri.tryParse(url ?? '')?.host ?? '').toLowerCase().replaceAll(
    RegExp(r'\.+$'),
    '',
  );
  return host == 'onion' || host.endsWith('.onion');
}

/// Notice for a .onion address that a standard tab cannot reach (the old onion_blocked case).
/// Standard tabs never route .onion through Tor; the user has to open it in an onion tab.
String onionInStandardTabMessage() =>
    'This is a .onion address. Open it in an onion tab to reach it through Tor.';

/// Compact caption for a Tor load failure, for example "NET_TIMEOUT". The native side sends the short
/// code. It carries no address. An unknown or empty code gives null, so no caption is shown.
String? torErrorCaption(String? code) {
  if (code == null) return null;
  final c = code.trim().toUpperCase();
  if (c.isEmpty || !RegExp(r'^[A-Z0-9_]{1,40}$').hasMatch(c)) return null;
  return c;
}
