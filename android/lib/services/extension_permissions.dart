import 'addon_service.dart';
import 'host_classification.dart';

/// Plain-language review of what an installed extension is allowed to do.
/// Pure grouping logic over [AddonInfo.permissions] / [AddonInfo.origins]
/// (granted required + granted optional, from AddonService.list). Risk is
/// about reach, not intent: a well-known blocker legitimately holds
/// "needs care" permissions. Unknown permissions are never called ordinary —
/// Oxide says it has no plain description and files them under
/// [PermissionRisk.notable].
enum PermissionRisk {
  /// Broad reach: all sites, history, cookies, blocking/rewriting requests…
  high,

  /// Real reach worth knowing about: tab addresses, downloads, clipboard…
  notable,

  /// Narrow, everyday abilities: storage, notifications, menus…
  ordinary,
}

extension PermissionRiskLabel on PermissionRisk {
  String get label => switch (this) {
    PermissionRisk.high => 'Needs care',
    PermissionRisk.notable => 'Worth knowing',
    PermissionRisk.ordinary => 'Ordinary',
  };

  String get explanation => switch (this) {
    PermissionRisk.high =>
      'Broad reach. Only keep extensions you trust with this.',
    PermissionRisk.notable => 'Real reach into your browsing. Worth a look.',
    PermissionRisk.ordinary => 'Narrow, everyday abilities.',
  };
}

/// One permission (or host origin) in plain language.
class PermissionInfo {
  /// The raw permission id or origin pattern, as Gecko reports it.
  final String id;
  final String title;
  final String explanation;
  final PermissionRisk risk;

  /// OxideIcon name for the row.
  final String iconName;

  /// True for a host origin (a site pattern) rather than an API permission.
  final bool isOrigin;

  const PermissionInfo({
    required this.id,
    required this.title,
    required this.explanation,
    required this.risk,
    required this.iconName,
    this.isOrigin = false,
  });
}

/// Permissions of one risk level, in display order.
class PermissionGroup {
  final PermissionRisk risk;
  final List<PermissionInfo> items;
  const PermissionGroup(this.risk, this.items);
}

/// The full review for one extension.
class ExtensionPermissionReview {
  final AddonInfo addon;
  final List<PermissionGroup> groups;

  const ExtensionPermissionReview(this.addon, this.groups);

  bool get isEmpty => groups.every((g) => g.items.isEmpty);

  int get total => groups.fold(0, (sum, g) => sum + g.items.length);

  /// Highest risk present, or null when the extension holds nothing.
  PermissionRisk? get highest {
    for (final group in groups) {
      if (group.items.isNotEmpty) return group.risk;
    }
    return null;
  }

  /// One-line summary, e.g. "3 permissions · Needs care".
  String get summary {
    if (isEmpty) return 'No special permissions';
    final noun = total == 1 ? 'permission' : 'permissions';
    return '$total $noun · ${highest!.label}';
  }
}

class ExtensionPermissions {
  ExtensionPermissions._();

  /// (title, explanation, risk, icon) per known API permission.
  static const Map<String, (String, String, PermissionRisk, String)> _known = {
    // Needs care — broad reach.
    'webRequestBlocking': (
      'Block or change web requests',
      'Can stop, redirect or rewrite requests your browser makes. Blockers need this; it can also see where requests go.',
      PermissionRisk.high,
      'block',
    ),
    'webRequest': (
      'Watch web requests',
      'Can see the addresses of requests your browser makes, including which sites you visit.',
      PermissionRisk.high,
      'eye_off',
    ),
    'cookies': (
      'Read and change cookies',
      'Cookies can identify you to sites and keep you signed in. This can read and change them.',
      PermissionRisk.high,
      'key',
    ),
    'history': (
      'Read your browsing history',
      'Can see pages you have visited. Oxide keeps history on this phone; an extension with this can read it.',
      PermissionRisk.high,
      'history',
    ),
    'browsingData': (
      'Clear browsing data',
      'Can delete history, cookies, cache and site data.',
      PermissionRisk.high,
      'trash',
    ),
    'nativeMessaging': (
      'Talk to apps on this phone',
      'Can exchange messages with another app installed on the phone, outside the browser.',
      PermissionRisk.high,
      'app_window',
    ),
    'proxy': (
      'Route traffic through a proxy',
      'Can send your web traffic through a server it chooses, which can then see where you connect.',
      PermissionRisk.high,
      'arrow_left_right',
    ),
    'management': (
      'Manage other extensions',
      'Can see, switch off or remove your other extensions.',
      PermissionRisk.high,
      'extensions',
    ),
    'debugger': (
      'Debug web pages',
      'Deep access to page content and network traffic, meant for developer tools.',
      PermissionRisk.high,
      'code',
    ),
    'clipboardRead': (
      'Read the clipboard',
      'Can read what you copied, which may include passwords or private text.',
      PermissionRisk.high,
      'clipboard',
    ),
    'geolocation': (
      'Know your location',
      'Can ask for the phone\'s location.',
      PermissionRisk.high,
      'map_pin',
    ),
    'pkcs11': (
      'Use security devices',
      'Can work with smart cards and similar security devices.',
      PermissionRisk.high,
      'fingerprint',
    ),
    'privacy': (
      'Change privacy settings',
      'Can change browser privacy settings, such as tracking protection behaviour.',
      PermissionRisk.high,
      'shield_lock',
    ),
    'browserSettings': (
      'Change browser settings',
      'Can change some browser settings.',
      PermissionRisk.high,
      'settings',
    ),
    // Worth knowing — real but narrower reach.
    'tabs': (
      'See your tabs',
      'Can see tab titles and addresses, and open or close tabs.',
      PermissionRisk.notable,
      'tabs',
    ),
    'webNavigation': (
      'Watch page navigation',
      'Can see when pages load and where they navigate.',
      PermissionRisk.notable,
      'globe',
    ),
    'downloads': (
      'Manage downloads',
      'Can start downloads and see your download list.',
      PermissionRisk.notable,
      'download',
    ),
    'downloads.open': (
      'Open downloaded files',
      'Can open files you downloaded in other apps.',
      PermissionRisk.notable,
      'download',
    ),
    'clipboardWrite': (
      'Write to the clipboard',
      'Can put text on your clipboard, replacing what you copied.',
      PermissionRisk.notable,
      'clipboard',
    ),
    'scripting': (
      'Run code in pages',
      'Can insert and run its own code in web pages you open.',
      PermissionRisk.notable,
      'code',
    ),
    'declarativeNetRequest': (
      'Block requests by rule',
      'Can block or redirect requests using rules it declares. It does not see each request itself.',
      PermissionRisk.notable,
      'filter',
    ),
    'declarativeNetRequestWithHostAccess': (
      'Block requests by rule',
      'Can block or redirect requests on sites it has access to, using rules it declares.',
      PermissionRisk.notable,
      'filter',
    ),
    'bookmarks': (
      'Read and change bookmarks',
      'Can see, add and remove your bookmarks.',
      PermissionRisk.notable,
      'bookmark',
    ),
    'topSites': (
      'See your most-visited sites',
      'Can see which sites you visit most often.',
      PermissionRisk.notable,
      'star',
    ),
    'sessions': (
      'See recently closed tabs',
      'Can see tabs and windows you recently closed.',
      PermissionRisk.notable,
      'clock',
    ),
    'identity': (
      'Sign-in identity',
      'Can take part in sign-in flows with online accounts.',
      PermissionRisk.notable,
      'user',
    ),
    'dns': (
      'Look up site addresses',
      'Can resolve domain names, which reveals sites it asks about to your DNS provider.',
      PermissionRisk.notable,
      'globe',
    ),
    'search': (
      'Use your search engine',
      'Can run searches with the browser\'s search engine.',
      PermissionRisk.notable,
      'search',
    ),
    'find': (
      'Find text in pages',
      'Can search for text in the page you are reading.',
      PermissionRisk.notable,
      'find',
    ),
    // Ordinary — narrow abilities.
    'storage': (
      'Store its own data',
      'Can save its own settings and data on this phone.',
      PermissionRisk.ordinary,
      'hard_drive',
    ),
    'unlimitedStorage': (
      'Store more of its own data',
      'Can save a larger amount of its own data on this phone.',
      PermissionRisk.ordinary,
      'hard_drive',
    ),
    'notifications': (
      'Show notifications',
      'Can show notifications.',
      PermissionRisk.ordinary,
      'bell',
    ),
    'alarms': (
      'Run on a schedule',
      'Can wake itself up on a timer to do background work.',
      PermissionRisk.ordinary,
      'clock',
    ),
    'contextMenus': (
      'Add menu items',
      'Can add its own items to menus.',
      PermissionRisk.ordinary,
      'list',
    ),
    'menus': (
      'Add menu items',
      'Can add its own items to menus.',
      PermissionRisk.ordinary,
      'list',
    ),
    'activeTab': (
      'Access the current tab when tapped',
      'Can touch the page you are on only after you tap the extension.',
      PermissionRisk.ordinary,
      'tabs',
    ),
    'theme': (
      'Change the browser theme',
      'Can change browser colours and appearance.',
      PermissionRisk.ordinary,
      'palette',
    ),
    'idle': (
      'Know when the phone is idle',
      'Can tell whether you are actively using the phone.',
      PermissionRisk.ordinary,
      'clock',
    ),
    'captivePortal': (
      'Check sign-in pages',
      'Can tell when a Wi-Fi network wants a sign-in page.',
      PermissionRisk.ordinary,
      'wifi_off',
    ),
    'geckoViewAddons': (
      'Built-in engine access',
      'A GeckoView built-in permission. Store extensions should not need it.',
      PermissionRisk.notable,
      'extensions',
    ),
  };

  /// Plain-language info for one API permission id.
  static PermissionInfo describe(String id) {
    final known = _known[id.trim()];
    if (known != null) {
      return PermissionInfo(
        id: id.trim(),
        title: known.$1,
        explanation: known.$2,
        risk: known.$3,
        iconName: known.$4,
      );
    }
    return PermissionInfo(
      id: id.trim(),
      title: id.trim(),
      explanation: 'Oxide does not have a plain description for this permission, so treat it with care.',
      risk: PermissionRisk.notable,
      iconName: 'info',
    );
  }

  /// Plain-language info for one host origin (match pattern).
  static PermissionInfo describeOrigin(String origin) {
    final raw = origin.trim();
    final scheme = raw.contains('://')
        ? raw.substring(0, raw.indexOf('://')).toLowerCase()
        : '';
    final hostPart = _originHost(raw);
    // Any pattern whose host is `*` (whatever the scheme), a wildcard
    // over a public suffix (`*.com`, `*.co.uk`), or a file pattern is
    // effectively all-sites reach and must be rated high, not notable:
    // `https://*/*` is not narrower than `*://*/*` in any way a user
    // deciding on the prompt would care about.
    final broadWildcard =
        hostPart.startsWith('*.') && isPublicSuffixHost(hostPart.substring(2));
    if (raw == '<all_urls>' ||
        hostPart == '*' ||
        broadWildcard ||
        scheme == 'file') {
      return PermissionInfo(
        id: raw,
        title: scheme == 'file'
            ? 'Access files on this device'
            : 'Access all websites',
        explanation: scheme == 'file'
            ? 'Can read and change local files the browser opens, not just websites.'
            : 'Can read and change pages on every site you visit, including what you type there. Blockers and password managers may need this.',
        risk: PermissionRisk.high,
        iconName: 'globe',
        isOrigin: true,
      );
    }
    final host = _originHost(raw);
    final wildcard = host.startsWith('*.') || host == '*';
    if (wildcard) {
      return PermissionInfo(
        id: raw,
        title:
            'Access ${host == '*' ? 'many websites' : 'all ${host.substring(2)} sites'}',
        explanation: 'Can read and change pages across a whole family of sites, not just one.',
        risk: PermissionRisk.notable,
        iconName: 'globe',
        isOrigin: true,
      );
    }
    return PermissionInfo(
      id: raw,
      title: 'Access ${host.isEmpty ? raw : host}',
      explanation: 'Can read and change pages on this site, including what you type there.',
      risk: PermissionRisk.notable,
      iconName: 'globe',
      isOrigin: true,
    );
  }

  static String _originHost(String origin) {
    var rest = origin;
    final scheme = rest.indexOf('://');
    if (scheme >= 0) rest = rest.substring(scheme + 3);
    return rest.split('/').first.split(':').first.toLowerCase();
  }

  /// Groups [permissions] and [origins] by risk, highest first, each group
  /// sorted by title. Duplicates and blanks are dropped. Empty groups are
  /// omitted, so an extension with nothing held returns an empty list.
  static List<PermissionGroup> group(
    List<String> permissions,
    List<String> origins,
  ) {
    final seen = <String>{};
    final infos = <PermissionInfo>[
      for (final p in permissions)
        if (p.trim().isNotEmpty && seen.add('p:${p.trim()}')) describe(p),
      for (final o in origins)
        if (o.trim().isNotEmpty && seen.add('o:${o.trim()}')) describeOrigin(o),
    ];
    return [
      for (final risk in PermissionRisk.values)
        if (infos.any((i) => i.risk == risk))
          PermissionGroup(
            risk,
            infos.where((i) => i.risk == risk).toList()
              ..sort((a, b) => a.title.compareTo(b.title)),
          ),
    ];
  }

  /// The review for one installed extension.
  static ExtensionPermissionReview reviewFor(AddonInfo addon) =>
      ExtensionPermissionReview(addon, group(addon.permissions, addon.origins));

  /// Reviews for every extension, riskiest first, then by name.
  static List<ExtensionPermissionReview> reviewAll(List<AddonInfo> addons) {
    final reviews = addons.map(reviewFor).toList();
    int rank(ExtensionPermissionReview r) =>
        r.highest == null ? 3 : r.highest!.index;
    reviews.sort((a, b) {
      final byRisk = rank(a).compareTo(rank(b));
      if (byRisk != 0) return byRisk;
      return a.addon.name.toLowerCase().compareTo(b.addon.name.toLowerCase());
    });
    return reviews;
  }
}
