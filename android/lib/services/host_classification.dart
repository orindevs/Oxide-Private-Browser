/// Host classification shared by the favicon, engine-icon and OpenSearch fetchers and by the
/// site-permission lookup in site_policy.dart (which re-exports this file, so existing
/// imports keep working).
/// Normalisation is lower-case plus stripping trailing dots and IPv6 brackets. Internationalised
/// names must already be punycode (`xn--…`), as [Uri.host] produces; raw non-ASCII is refused by
/// [isNonPublicHost] rather than guessed at.
/// This is a name check only: a public name that resolves to a private address (DNS rebinding,
/// `*.nip.io`-style names) is not detected. That needs resolver-level pinning in native code.
String normalizeSiteHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  return h;
}

/// Suffixes that are never a public website: onion services, mDNS/intranet naming, and the
/// RFC 2606/6761 reserved names. A host under one of these must never be sent to a third-party
/// service or fetched on a page's say-so.
const _nonPublicSuffixes = <String>{
  'onion',
  'local',
  'localdomain',
  'lan',
  'home',
  'internal',
  'intranet',
  'corp',
  'arpa', // home.arpa and the reverse-DNS trees
  'invalid',
  'test',
  'example',
  'localhost',
  'alt',
};

/// Well-known multi-label public suffixes (a conservative subset of the Public Suffix List,
/// including common private suffixes where each tenant is a different site). No PSL package is
/// in pubspec, so this list is the boundary until one is adopted; unknown multi-label suffixes
/// fall back to "last two labels are the registrable domain", which can still over-share under
/// an unlisted suffix such as `example.co.xx`.
const kKnownPublicSuffixes = <String>{
  'ac.uk',
  'co.uk',
  'gov.uk',
  'ltd.uk',
  'me.uk',
  'net.uk',
  'nhs.uk',
  'org.uk',
  'plc.uk',
  'police.uk',
  'sch.uk',
  'asn.au',
  'com.au',
  'edu.au',
  'gov.au',
  'id.au',
  'net.au',
  'org.au',
  'ac.nz',
  'co.nz',
  'govt.nz',
  'net.nz',
  'org.nz',
  'school.nz',
  'ac.jp',
  'co.jp',
  'go.jp',
  'ne.jp',
  'or.jp',
  'co.kr',
  'go.kr',
  'ne.kr',
  'or.kr',
  'co.in',
  'firm.in',
  'gen.in',
  'ind.in',
  'net.in',
  'org.in',
  'com.ar',
  'com.bd',
  'com.br',
  'com.cn',
  'com.co',
  'com.eg',
  'com.hk',
  'com.kw',
  'com.mx',
  'com.ng',
  'com.np',
  'com.pe',
  'com.pk',
  'com.pl',
  'com.qa',
  'com.sa',
  'com.sg',
  'com.tr',
  'com.tw',
  'com.ve',
  'com.ae',
  'com.lk',
  'co.il',
  'co.ke',
  'co.th',
  'co.za',
  'org.za',
  'github.io',
  'gitlab.io',
  'netlify.app',
  'vercel.app',
  'herokuapp.com',
  'appspot.com',
  'firebaseapp.com',
  'web.app',
  'pages.dev',
  'workers.dev',
  'blogspot.com',
  'wordpress.com',
  'tumblr.com',
  'azurewebsites.net',
  'cloudfront.net',
  's3.amazonaws.com',
};

final _hostLabel = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$');
final _ipLikeLabel = RegExp(r'^(0x[0-9a-f]+|[0-9]+)$');

/// True when [host] is not a public website name: empty or single-label (`localhost`, `nas`,
/// a bare TLD), an IP literal in any spelling (dotted, single-integer, hex or IPv6), a name
/// under a reserved/intranet suffix, or not a well-formed ASCII domain name at all.
bool isNonPublicHost(String host) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty || h.length > 253) return true;
  if (h.contains(':')) return true; // IPv6 literal
  final labels = h.split('.');
  if (labels.length < 2) return true;
  for (final label in labels) {
    if (label.isEmpty || label.length > 63 || !_hostLabel.hasMatch(label)) {
      return true;
    }
  }
  // 192.168.1.1, 127.1, 2130706433-style and 0x7f000001-style spellings are all IP literals.
  if (labels.every(_ipLikeLabel.hasMatch)) return true;
  final tld = labels.last;
  if (tld.length < 2 || _ipLikeLabel.hasMatch(tld)) return true;
  for (var i = 0; i < labels.length; i++) {
    if (_nonPublicSuffixes.contains(labels.sublist(i).join('.'))) return true;
  }
  return false;
}

/// Number of trailing labels of [labels] that form a public suffix: a known multi-label
/// suffix when one matches, otherwise just the TLD.
int publicSuffixLabelCount(List<String> labels) {
  for (var n = labels.length; n >= 2; n--) {
    if (kKnownPublicSuffixes.contains(
      labels.sublist(labels.length - n).join('.'),
    )) {
      return n;
    }
  }
  return 1;
}

/// True when [host] is itself a public suffix or a bare TLD (`co.uk`, `github.io`, `com`),
/// so no single tenant may speak for everything under it.
bool isPublicSuffixHost(String host) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return false;
  final labels = h.split('.');
  return labels.length <= publicSuffixLabelCount(labels);
}

/// The registrable domain of [host]: the public suffix plus one label (`news.example.co.uk`
/// and `www.example.com` give `example.co.uk` and `example.com`; `x.github.io` gives itself).
/// A public suffix, single label or IP literal is returned unchanged, so it can only ever
/// match itself exactly.
String registrableDomain(String host) {
  final h = normalizeSiteHost(host);
  final labels = h.split('.');
  if (labels.length < 2 || labels.every(_ipLikeLabel.hasMatch)) return h;
  final keep = publicSuffixLabelCount(labels) + 1;
  if (labels.length <= keep) return h;
  return labels.sublist(labels.length - keep).join('.');
}

/// True when [host] is an onion host, however spelled: case and trailing
/// dots are normalised first, and a bare `onion` counts too. Every
/// "never .onion here" check must go through this (or [isOnionUrlString])
/// so a trailing-dot spelling cannot slip past one call site.
bool isOnionHost(String host) {
  final h = normalizeSiteHost(host);
  return h == 'onion' || h.endsWith('.onion');
}

/// True when [url] parses to an onion host (see [isOnionHost]).
bool isOnionUrlString(String? url) {
  final host = Uri.tryParse(url ?? '')?.host ?? '';
  return host.isNotEmpty && isOnionHost(host);
}
