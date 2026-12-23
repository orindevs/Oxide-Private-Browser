// Address-bar text for a page URL.
// Extension pages show "<Name> · Settings" and never the moz-extension UUID (oxide_url_mapper.dart).
// GeckoView opens every tab on `about:blank` first. That blank page is not an address: it must never
// be shown, and it must never be joined onto the previous page's host.

import '../services/oxide_url_mapper.dart';

/// True for the empty address and for GeckoView's blank page. Such a URL is never shown.
bool isBlankPageUrl(String url) {
  final u = url.trim();
  return u.isEmpty || u == 'about:blank';
}

/// The host and path the address bar shows for [url].
/// Both parts come from [url] alone, and they replace the old parts as a pair. Nothing is joined to
/// what was shown before. A blank page gives empty parts, so the bar shows its placeholder.
({String host, String path}) urlDisplayParts(String url) {
  if (isBlankPageUrl(url)) return (host: '', path: '');
  if (OxideUrlMapper.isExtensionUrl(url)) {
    return (host: OxideUrlMapper.labelFor(url), path: '');
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) {
    // No host (for example a data: or file: address). Show the address itself, with no path.
    return (host: url, path: '');
  }
  final rawPath = uri.path.isEmpty ? '/' : uri.path;
  final path = uri.hasQuery ? '$rawPath?${uri.query}' : rawPath;
  // The shown host is the real origin: an IPv6 host keeps its brackets, and a
  // non-default port is shown, so example.com:8443 cannot pass for
  // example.com. (This text is also the shield-exception key, so the
  // exception now covers only the origin where it was granted.)
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  const defaultPorts = {
    'http': 80,
    'https': 443,
    'ws': 80,
    'wss': 443,
    'ftp': 21,
  };
  final showPort = uri.hasPort && uri.port != defaultPorts[uri.scheme];
  return (host: showPort ? '$host:${uri.port}' : host, path: path);
}

/// The address-field text for [url]: empty for the blank page, the URL itself otherwise.
String addressFieldTextFor(String url) =>
    isBlankPageUrl(url) ? '' : OxideUrlMapper.toOxide(url);
