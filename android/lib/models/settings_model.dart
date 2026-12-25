import 'package:flutter/foundation.dart';

enum SearchEngineId {
  duckduckgo,
  startpage,
  qwant,
  mojeek,
  ecosia,
  google,
  kagi,
  searxng,
  wikipedia,
  ddgOnion,
  custom,
}

class SearchEngine {
  final SearchEngineId id;
  final String name;
  final String subtitle;
  final String templateUrl; // %s placeholder
  final bool onionCapable;
  final String? onionUrl;

  const SearchEngine({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.templateUrl,
    this.onionCapable = false,
    this.onionUrl,
  });

  /// True when the address is a .onion service. Such an address is used only inside a Tor tab.
  bool get isOnionAddress =>
      (Uri.tryParse(templateUrl.replaceAll('%s', 'x'))?.host ?? '').endsWith(
        '.onion',
      );
}

/// SearXNG preset: the public instance priv.au. Users can replace it (Configure Instance).
const String kSearxngPresetUrl = 'https://priv.au/search?q=%s';

/// Public SearXNG instances for Configure Instance. The only instance in the searx.space survey
/// (https://searx.space/data/instances.json, 92 instances) with a SearXNG-specific privacy policy: its footer links
/// to a legal notice and privacy page that names SearXNG and states server logs are deleted after 24 hours.
/// Feed: HTTP A+, TLS A+, no analytics, search 100%, uptime 99.3%. Re-check before shipping; live search was
/// not verified from the build sandbox. priv.au stays the default preset (kSearxngPresetUrl). Its footer has no policy link.
const List<String> kSearxngCurated = ['https://searx.tiekoetter.com'];

/// Engines shown as standard-tab choices (and, with the Tor entry, for private and Tor tabs).
const List<SearchEngine> kSearchEngines = [
  SearchEngine(
    id: SearchEngineId.duckduckgo,
    name: 'DuckDuckGo',
    subtitle: 'Default • Privacy-focused search',
    templateUrl: 'https://duckduckgo.com/?q=%s',
    onionCapable: true,
    onionUrl: 'https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.startpage,
    name: 'Startpage',
    subtitle: 'Google results, privately',
    templateUrl: 'https://www.startpage.com/sp/search?query=%s',
  ),
  SearchEngine(
    id: SearchEngineId.qwant,
    name: 'Qwant',
    subtitle: 'European privacy engine',
    templateUrl: 'https://www.qwant.com/?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.mojeek,
    name: 'Mojeek',
    subtitle: 'Independent crawler index',
    templateUrl: 'https://www.mojeek.com/search?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.ecosia,
    name: 'Ecosia',
    subtitle: 'Privacy-minded, plants trees',
    templateUrl: 'https://www.ecosia.org/search?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.google,
    name: 'Google',
    subtitle: 'Google Search, direct',
    templateUrl: 'https://www.google.com/search?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.kagi,
    name: 'Kagi',
    subtitle: 'Paid, ad-free search',
    templateUrl: 'https://kagi.com/search?q=%s',
  ),
  SearchEngine(
    id: SearchEngineId.searxng,
    name: 'SearXNG',
    subtitle: 'Open-source privacy metasearch',
    templateUrl: kSearxngPresetUrl,
  ),
];

/// DuckDuckGo's onion service. Offered only for Tor tabs.
const SearchEngine kDdgOnionEngine = SearchEngine(
  id: SearchEngineId.ddgOnion,
  name: 'DuckDuckGo Onion (.onion)',
  subtitle: 'Default for Tor tabs',
  templateUrl: 'https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/?q=%s',
  onionCapable: true,
  onionUrl: 'https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/?q=%s',
);

/// Wikipedia, used only for the one-tap engine row under the address bar.
const SearchEngine kWikipediaEngine = SearchEngine(
  id: SearchEngineId.wikipedia,
  name: 'Wikipedia',
  subtitle: 'Encyclopedia search',
  templateUrl: 'https://en.wikipedia.org/w/index.php?search=%s',
);

/// One-tap engines under the address bar while typing a search, in this order.
const List<SearchEngineId> kQuickSearchOrder = [
  SearchEngineId.duckduckgo,
  SearchEngineId.google,
  SearchEngineId.searxng,
  SearchEngineId.wikipedia,
];

const Set<SearchEngineId> kQuickSearchEngineIds = {
  SearchEngineId.duckduckgo,
  SearchEngineId.google,
  SearchEngineId.searxng,
  SearchEngineId.wikipedia,
};

/// Turns an address the user typed for SearXNG into a search template with one %s.
/// Accepts a base address (https://searx.example.org) or a full template with one %s. Null when invalid.
String? searxngTemplateFrom(String raw) {
  var t = raw.trim();
  if (t.isEmpty || !t.startsWith('https://')) return null;
  final count = '%s'.allMatches(t).length;
  if (count == 1) {
    final probe = Uri.tryParse(t.replaceAll('%s', 'x'));
    return (probe != null && probe.host.isNotEmpty) ? t : null;
  }
  if (count != 0) return null;
  while (t.endsWith('/')) {
    t = t.substring(0, t.length - 1);
  }
  final uri = Uri.tryParse(t);
  if (uri == null || uri.host.isEmpty || uri.hasQuery || uri.hasFragment) {
    return null;
  }
  final suffix = uri.path.endsWith('/search') ? '' : '/search';
  return '$t$suffix?q=%s';
}

/// The host of a search template, for display (for example priv.au).
String searchHostOf(String template) =>
    Uri.tryParse(template.replaceAll('%s', 'x'))?.host ?? '';

enum ShieldLevel { aggressive, standard, disabled }

/// What the centre dock button does in standard tabs. Burn is default;
/// Settings replaces it with a gear that opens Settings, so an accidental
/// tap cannot wipe data. Private/Tor always keep Burn. Local only.
enum DockCenterAction { burn, settings }

/// How much standard-mode history a Burn removes. [everything] is the
/// original behaviour and the default. A shorter range keeps older
/// history and recently-closed tabs; cookies, cache, site data,
/// archived tabs and logs cannot be aged (Gecko clears them whole), so
/// they are always fully cleared and the Settings/confirm copy says so.
/// Private and Tor Burns ignore the range: their session data is always
/// wiped whole. Local only: never synced or backed up.
enum BurnRange { last24Hours, last7Days, last14Days, last21Days, everything }

extension BurnRangeInfo on BurnRange {
  /// Settings picker / confirm label (English source, translated at use).
  String get label => switch (this) {
    BurnRange.last24Hours => 'Last 24 hours',
    BurnRange.last7Days => 'Last 7 days',
    BurnRange.last14Days => 'Last 14 days',
    BurnRange.last21Days => 'Last 21 days',
    BurnRange.everything => 'Everything',
  };

  bool get isEverything => this == BurnRange.everything;

  /// Earliest history time this range removes, or null for no limit.
  DateTime? since(DateTime now) => switch (this) {
    BurnRange.last24Hours => now.subtract(const Duration(hours: 24)),
    BurnRange.last7Days => now.subtract(const Duration(days: 7)),
    BurnRange.last14Days => now.subtract(const Duration(days: 14)),
    BurnRange.last21Days => now.subtract(const Duration(days: 21)),
    BurnRange.everything => null,
  };
}

enum CookieBlocking { blockThirdParty, blockAll, crossSiteTrackers }

enum HttpsMode { strict, balanced, off }

enum TorSecurityLevel { standard, safer, safest }

/// Tor Routing Mode. Tor is app-wide, so it cannot be limited to one tab.
/// torTabsOnly: Tor runs only while an onion tab is open. allPrivateTabs: Tor runs while any private
/// tab is open. alwaysOn: Tor runs for every tab. The old "disabled" value maps to torTabsOnly on load.
enum TorActivation { torTabsOnly, allPrivateTabs, alwaysOn }

/// Location Permission Mode. blockAll denies geolocation without a prompt (the default).
/// askEveryTime uses the usual prompt. mock never touches the device GPS: pages get the spoofed position.
enum LocationMode { blockAll, askEveryTime, mock }

/// Seconds for Tor's MaxCircuitDirtiness from the Circuit Reuse Limit label.
/// "Never" uses one year, the largest value used.
int torDirtinessSeconds(String label) => switch (label) {
  '5 minutes' => 300,
  'Never' => 31536000,
  _ => 60,
};

enum TorBridge { none, obfs4, snowflake, custom }

enum ThemeModeSetting { oledDark, pitchBlack, system }

/// Interface language. English is source/fallback; Arabic and Urdu are RTL.
enum AppLanguage {
  english,
  spanish,
  arabic,
  french,
  german,
  hindi,
  portuguese,
  italian,
  japanese,
  korean,
  chinese,
  russian,
  turkish,
  indonesian,
  urdu,
  bengali,
}

/// Default Page Text Size. The one page-size control, shown in Appearance > Layout / Display.
/// It drives GeckoView font scaling. The old Accessibility slider (80–200%) is removed, so stored
/// values outside this range are clamped on load.
// 80% to 200%, the Accessibility range. The same setting drives Appearance.
const double kPageTextScaleMin = 0.80;
const double kPageTextScaleMax = 2.00;
double clampPageTextScale(double v) =>
    v.isNaN ? 1.0 : v.clamp(kPageTextScaleMin, kPageTextScaleMax).toDouble();

enum AccentColorSetting {
  oxideEmber,
  torViolet,
  cobaltBlue,
  emerald,
  monochrome,

  /// Pure white accent: controls, outlines and icons go white
  /// (best on the dark palettes; on light it stays white by choice).
  white,
  materialYou,

  /// User-picked hue (theme lite); the colour lives in
  /// [SettingsState.customAccentHex] and is contrast-normalised on apply.
  custom,
}

/// Default custom accent (Oxide Ember), as '#RRGGBB'.
const String kDefaultCustomAccentHex = '#FF6B2B';

/// Validates a stored custom accent. Returns the normalised '#RRGGBB'
/// (upper-case), or null for anything else, so a corrupt/synced value can
/// never reach the palette.
String? normalizeAccentHex(String raw) {
  final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(raw.trim());
  return m == null ? null : '#${m.group(1)!.toUpperCase()}';
}
// materialYou takes the Android 12+ wallpaper colour; older phones fall back to Oxide Ember.

enum AddressBarPosition { top, bottom }

enum DockMode { alwaysVisible, autoHideOnScroll, minimalist }

/// Bottom bar look. floating: the rounded pill that floats over the page (default).
/// docked: an edge-to-edge bar flush with the bottom of the screen, with no overlap on the page.
enum DockStyle { floating, docked }

/// Optional extra button in the bottom bar (toolbar shortcut). none (the
/// default) keeps the five-button dock unchanged; any other value adds one
/// button for that action, wired by the browser screen.
enum ToolbarShortcut { none, bookmark, share, downloads, reader }

/// Display label for a [ToolbarShortcut] (Settings picker, dock semantics).
String toolbarShortcutLabel(ToolbarShortcut v) => switch (v) {
  ToolbarShortcut.none => 'None',
  ToolbarShortcut.bookmark => 'Bookmark',
  ToolbarShortcut.share => 'Share',
  ToolbarShortcut.downloads => 'Downloads',
  ToolbarShortcut.reader => 'Reader',
};

enum AnimationSpeed { full, fast, reduced }

/// Ember glass intensity (Appearance). subtle is the default faux-glass;
/// vivid allows real backdrop blur on static surfaces only; solid is opaque.
enum GlassStyle { solid, subtle, vivid }

enum TabLayout { grid2, compactList, cardStack }

/// Where a bare new tab (+ button, Home) starts.
enum NewTabOpens { speedDialHome, blankPage }

/// Auto-close unused standard tabs. Default is 3 months (Chrome's
/// inactive-tab behaviour); a saved choice always wins on upgrade.
enum AutoCloseTabs { never, after1Day, after7Days, after30Days, after90Days }

/// When an unused standard tab moves to the Inactive section.
/// Default 21 days (Chrome); `never` turns the section off.
enum InactiveTabsAfter { never, after7Days, after21Days, after30Days }

/// Sleeping tabs: close the native session of an unused standard tab to
/// free memory; it reloads from its address when opened again. Opt-in:
/// `never` (the default) keeps every tab loaded. Pinned, Private and
/// Tor tabs never sleep.
enum SleepTabsAfter {
  never,
  after30Minutes,
  after1Hour,
  after6Hours,
  after24Hours,
}

/// Containers: up to five named groups of standard tabs, each with its own cookies.
const int kContainerSlots = 5;
const int kContainerNameMax = 20;

/// Default colour and icon per slot, used until a container is set up.
const List<String> kDefaultContainerColors = [
  'blue',
  'emerald',
  'amber',
  'violet',
  'rose',
];
const List<String> kDefaultContainerIcons = [
  'briefcase',
  'user',
  'shopping_bag',
  'landmark',
  'users',
];

/// Trims a container name and cuts it to [kContainerNameMax] characters.
String cleanContainerName(String raw) {
  final t = raw.trim();
  return t.length <= kContainerNameMax ? t : t.substring(0, kContainerNameMax);
}

/// Encrypted DNS provider. On by default; the switch is in Settings > Privacy & Security.
/// Every preset is a public RFC 8484 DNS-over-HTTPS endpoint. The provider sees the
/// names you look up (never page content), so the notes below say who runs it,
/// what it filters, and its logging stance in plain language.
enum EncryptedDnsProvider {
  cloudflare,
  quad9,
  mullvad,
  mullvadAdblock,
  adguard,
  adguardUnfiltered,
  controlD,
  controlDAds,
  nextDns,
  google,
  openDns,
  wikimedia,
  custom,
}

/// DNS over HTTPS address for each preset. [EncryptedDnsProvider.custom] uses
/// the user's own validated address instead (see [resolvedEncryptedDnsUrl]).
String encryptedDnsUrl(EncryptedDnsProvider p) => switch (p) {
  EncryptedDnsProvider.cloudflare =>
    'https://mozilla.cloudflare-dns.com/dns-query',
  EncryptedDnsProvider.quad9 => 'https://dns.quad9.net/dns-query',
  EncryptedDnsProvider.mullvad => 'https://dns.mullvad.net/dns-query',
  EncryptedDnsProvider.mullvadAdblock =>
    'https://adblock.dns.mullvad.net/dns-query',
  EncryptedDnsProvider.adguard => 'https://dns.adguard-dns.com/dns-query',
  EncryptedDnsProvider.adguardUnfiltered =>
    'https://unfiltered.adguard-dns.com/dns-query',
  EncryptedDnsProvider.controlD => 'https://freedns.controld.com/p0',
  EncryptedDnsProvider.controlDAds => 'https://freedns.controld.com/p2',
  EncryptedDnsProvider.nextDns => 'https://dns.nextdns.io/dns-query',
  EncryptedDnsProvider.google => 'https://dns.google/dns-query',
  EncryptedDnsProvider.openDns => 'https://doh.opendns.com/dns-query',
  EncryptedDnsProvider.wikimedia => 'https://wikimedia-dns.org/dns-query',
  EncryptedDnsProvider.custom => '',
};

/// Short name shown in Settings.
String encryptedDnsLabel(EncryptedDnsProvider p) => switch (p) {
  EncryptedDnsProvider.cloudflare => 'Cloudflare (default)',
  EncryptedDnsProvider.quad9 => 'Quad9',
  EncryptedDnsProvider.mullvad => 'Mullvad',
  EncryptedDnsProvider.mullvadAdblock => 'Mullvad (ad-blocking)',
  EncryptedDnsProvider.adguard => 'AdGuard (ad-blocking)',
  EncryptedDnsProvider.adguardUnfiltered => 'AdGuard (unfiltered)',
  EncryptedDnsProvider.controlD => 'Control D (unfiltered)',
  EncryptedDnsProvider.controlDAds => 'Control D (malware + ads)',
  EncryptedDnsProvider.nextDns => 'NextDNS',
  EncryptedDnsProvider.google => 'Google',
  EncryptedDnsProvider.openDns => 'OpenDNS (Cisco)',
  EncryptedDnsProvider.wikimedia => 'Wikimedia',
  EncryptedDnsProvider.custom => 'Custom…',
};

/// One-line privacy/filtering note shown under the provider name.
String encryptedDnsNote(EncryptedDnsProvider p) => switch (p) {
  EncryptedDnsProvider.cloudflare => 'Fast anycast, no filtering. Mozilla-partner endpoint; Cloudflare says query data is not sold or used for ads.',
  EncryptedDnsProvider.quad9 => 'Swiss non-profit. Blocks known malicious domains; says it does not log personal data.',
  EncryptedDnsProvider.mullvad =>
    'Swedish, RAM-only servers, no logging, no filtering. Free, no account.',
  EncryptedDnsProvider.mullvadAdblock =>
    'Mullvad no-logging DNS that also blocks ad/tracker domains.',
  EncryptedDnsProvider.adguard => 'Blocks ad/tracker domains at DNS level. Cyprus (EU); public DNS stated no-logging.',
  EncryptedDnsProvider.adguardUnfiltered =>
    'AdGuard without filtering. Cyprus (EU); public DNS stated no-logging.',
  EncryptedDnsProvider.controlD =>
    'Canada, free unfiltered profile, stated zero logs on free DNS.',
  EncryptedDnsProvider.controlDAds =>
    'Control D free profile blocking malware and ad/tracker domains.',
  EncryptedDnsProvider.nextDns => 'Public endpoint, or paste your own NextDNS profile address as Custom for your blocklists/logging choices.',
  EncryptedDnsProvider.google => 'Very fast anycast, no filtering. Google keeps temporary query logs — weakest privacy choice here.',
  EncryptedDnsProvider.openDns =>
    'Cisco. Blocks some malicious domains; query logging applies.',
  EncryptedDnsProvider.wikimedia =>
    'Run by the Wikimedia Foundation, no filtering, minimal logging.',
  EncryptedDnsProvider.custom => 'Your own DNS-over-HTTPS address, e.g. a NextDNS profile or home Pi-hole. HTTPS only.',
};

/// Validates a user-entered custom DoH address. Returns the normalised URL,
/// or null when it must be refused: non-HTTPS, credentials in the URL,
/// fragment, missing host, whitespace, or absurd length. A LAN address is
/// allowed (home Pi-hole/AdGuard Home) — the UI warns it only works at home.
String? validateCustomDnsUrl(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t.length > 512 || t.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(t);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty || uri.hasFragment) return null;
  if (uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '').endsWith('.onion'))
    return null;
  return uri.toString();
}

/// The DoH address actually handed to Gecko. A custom choice with an invalid
/// or empty address falls back to Cloudflare rather than breaking lookups.
String resolvedEncryptedDnsUrl(EncryptedDnsProvider p, String customDnsUrl) {
  if (p != EncryptedDnsProvider.custom) return encryptedDnsUrl(p);
  return validateCustomDnsUrl(customDnsUrl) ??
      encryptedDnsUrl(EncryptedDnsProvider.cloudflare);
}

enum ExternalLinkBehavior {
  newPrivateTab,
  standardTab,
  askEveryTime,
  newTorTab,
}

@immutable
class SettingsState {
  // Onboarding
  final bool hasCompletedOnboarding;

  /// Notification permission has been requested once (onboarding or first
  /// start after update), so background-audio controls can show without
  /// prompting on every launch. Local only; never synced/backed up.
  final bool notificationPermissionAsked;

  /// Automatic update notifications (Settings > About Oxide Browser).
  /// On by default. Play installs: daily Google Play check + notification
  /// when a newer version is ready (native PlayUpdateManager). Non-Play
  /// installs fall back to the monthly calendar reminder — see
  /// lib/services/update_reminder.dart. The reminded/snoozed timestamps
  /// live outside settings so showing a reminder never counts as a
  /// settings change for sync.
  final bool updateReminderEnabled;

  // Search
  final SearchEngineId defaultEngine;
  final SearchEngineId privateEngine;

  /// Engine for Tor (onion) tabs. Separate from the private-tab engine.
  final SearchEngineId torEngine;

  /// SearXNG search template (one %s). The preset is priv.au; users can set their own instance.
  final String searxngUrl;
  final bool showSearchSuggestions;

  /// On-device suggestions from history/bookmarks/speed dials. Default on;
  /// never shown in private/onion tabs. Separate from network suggestions.
  final bool showLocalSuggestions;

  /// Local Top Sites on Home from history frecency. On-device only.
  final bool showTopSites;

  /// Rewrite AMP URLs to canonical publisher page.
  final bool deAmpLinks;
  final bool liteMode;

  /// Brave-style background play: a standard tab's playing video keeps its
  /// audio going (media notification + lock-screen controls) when Oxide is
  /// left or the screen locks. Private/Tor tabs never qualify. On by default.
  final bool backgroundPlay;

  /// Google Translate (ON by default, owner decision,
  /// superseding the earlier opt-in): foreign pages offer one-tap
  /// translation, and page text is sent to Google only when the user taps
  /// Translate. Never offered in private/Tor tabs; offline Bergamot packs
  /// are the private choice. Existing installs: a stored value always wins
  /// over this default, so anyone who turned it off stays off. A stored
  /// `false` from before this change cannot be told apart from an explicit
  /// opt-out (the whole settings JSON is persisted on any change), so it is
  /// kept off rather than force-enabled; only fresh installs and payloads
  /// with no stored key get the new ON default.
  final bool googleTranslateEnabled;

  /// Preferred Google Translate target language code. Empty means use the
  /// device language, Chrome/Brave-style, with no per-page selection.
  final String translateTargetLanguage;
  final bool searchBangsEnabled;

  // Appearance
  final ThemeModeSetting themeMode;
  final AppLanguage appLanguage;
  final AccentColorSetting accentColor;

  /// Custom accent '#RRGGBB', used when [accentColor] is custom.
  final String customAccentHex;
  final AddressBarPosition addressBarPosition;
  final DockMode dockMode;

  /// Look of the bottom bar. Default floating. Saved as its name.
  final DockStyle dockStyle;

  /// Optional extra bottom-bar button. Default [ToolbarShortcut.none].
  final ToolbarShortcut toolbarShortcut;

  /// Customise toolbar & menu layout JSON (order + hidden ids). See customise_layout.dart.
  final String customiseLayoutJson;
  final bool showShieldStatsOnHome;
  final bool showSpeedDialOnHome;
  final bool showJumpBackIn;

  /// Home button beside the address pill. Long-press it to remove;
  /// re-enable in Settings > Appearance & Themes.
  final bool showHomeButton;
  final TorSecurityLevel torSecurityLevel;
  final AnimationSpeed animationSpeed;
  final GlassStyle glassStyle;

  // Tabs & nav
  final TabLayout tabLayout;
  final AutoCloseTabs autoCloseTabs;
  final InactiveTabsAfter inactiveTabsAfter;
  final SleepTabsAfter sleepTabsAfter;
  final bool encryptedDns;

  /// Strict DoH mode (TRR_MODE_ONLY): fails closed instead of falling back to system DNS. Off by default.
  final bool strictDns;

  /// Names of the container slots. An empty name means the slot is not in use.
  final List<String> containerNames;

  /// Colour tag per slot: blue, emerald, amber, violet or rose.
  final List<String> containerColors;

  /// Icon per slot, a key known to OxideIcon.
  final List<String> containerIcons;

  /// Auto-assign domains, as JSON {"slot": ["host"..]}. Built and read with ContainerRules.
  final String containerDomainsJson;
  final EncryptedDnsProvider encryptedDnsProvider;

  /// User's own DoH address for [EncryptedDnsProvider.custom]. May hold a
  /// NextDNS profile id, so it is never backed up or synced.
  final String customDnsUrl;
  final bool swipeToSwitchTabs;

  /// Swipe the URL bar down (top bar) or up (bottom bar) to open the tab grid.
  final bool swipeDownOpensTabGrid;

  /// Swipe in from the left or right page edge to go back or forward.
  final bool edgeSwipeNavigation;

  /// A long-pressed link opens its tab without switching to it.
  final bool openLinksInBackground;
  final NewTabOpens newTabOpens;
  final bool pullToRefresh;
  final ExternalLinkBehavior externalLinkBehavior;
  final bool blockAppDeepLinkHijacking;

  /// Clean Share shows a QR code of the cleaned link. On by default.
  final bool cleanShareQr;

  /// Save prompt for logins typed on web pages: 'Ask', 'Always save' or 'Never'.
  final String passwordSaveMode;

  /// Where logins come from: 'Oxide vault' (local, biometric),
  /// 'Bitwarden' (Bitwarden cloud or self-hosted Vaultwarden,
  /// fetch-on-tap, nothing stored), or 'External autofill' (another
  /// app fills; Oxide stores and fills nothing).
  final String passwordProvider;

  /// Bitwarden server base URL (cloud US/EU or a Vaultwarden
  /// self-host). Local only: never synced or backed up.
  final String bitwardenServer;

  /// Bitwarden account email. Local only; the master password and
  /// any API key are never stored anywhere.
  final String bitwardenEmail;

  /// Sites where Oxide never offers to save a login. Exact host names, lower case.
  final List<String> neverSaveSites;

  /// Fill a site's saved login on its own when it is the only match. Off by default.
  final bool autoSignIn;

  /// Biometric Tab Lock: private tabs lock when the app leaves the screen or you switch into them from a standard tab. Needs a fingerprint or face.
  final bool lockPrivateTabs;

  /// Block Local Network Access. Web pages cannot reach devices on the home network. Off by default.
  final bool blockLocalNetworkAccess;

  /// Disk cache for standard tabs. On by default (normal browser speed).
  /// Private and Tor tabs never use the disk cache either way; turning
  /// this off keeps standard tabs in memory only and clears the saved
  /// disk cache.
  final bool standardDiskCache;

  /// Auto-Shred Sites. Sites whose cookies and site storage are cleared when their last standard tab closes. Empty by default.
  final List<String> autoShredDomains;

  // Shields
  final ShieldLevel shieldLevel;
  final bool filterEasyList;
  final bool filterEasyPrivacy;
  final bool filterUboBadware;
  final bool filterFanboyAnnoyance;
  final bool filterPeterLowe;
  final bool filterPhishingDatabase;

  /// Core adblock lists (uBlock Origin + Brave) turned on, comma-separated ids
  /// from kCoreFilterLists (lib/services/filter_lists.dart). Default: all of
  /// them, matching the uBlock Origin / Brave default sets.
  final String coreFilterLists;

  /// Daily background filter-list updates. On by default; opt out in
  /// Settings > Oxide Shields. Deferred while Tor is active.
  final bool filterAutoUpdate;

  /// While uBlock Origin is installed and enabled, Oxide Shield network
  /// blocking stands down (no double-blocking/counting). Phishing warnings
  /// stay. On by default.
  final bool shieldStandDownWithUblock;
  final bool virusTotalEnabled;
  final String virusTotalApiKey;
  final CookieBlocking cookieBlocking;

  /// Shield: auto-reject cookie-consent banners with local rules (never accept-all).
  final bool cookieAutoReject;
  final bool stripTrackingParams;
  final bool blockCnameCloaking;
  final bool blockBounceTracking;

  // Privacy & security
  final HttpsMode httpsMode;
  final TorActivation torActivation;

  /// Opt-in: start the Tor daemon in the background when
  /// the app opens so onion tabs are instant. Default off — connecting
  /// to Tor is visible to the network and uses battery/data even when
  /// no onion tab is opened. Never routes other tabs through Tor.
  final bool torPrewarmOnLaunch;
  final TorBridge torBridge;

  /// Custom bridge lines, one per line. Used only when torBridge is custom.
  final String torBridgeLines;
  final bool autoRedirectOnion;
  final String torCircuitIdleTimeout;
  final String webrtcPolicy;
  final bool blockScreenshotsPrivate;
  final bool globalPrivacyControl;

  // Anti-fingerprinting
  final bool antiFingerprinting;
  final bool fpCanvasNoise;
  final bool fpWebglSpoof;
  final bool fpAudioNoise;
  final bool fpFontProtection;
  final bool fpHardwareNormalize;
  final bool fpTimezoneUtc;

  // Identity Shield: preset name ('balanced', 'maximum', 'custom') and
  // the extra mocked surfaces. Cookies, IP, network and mouse are never
  // mocked. See lib/services/identity_shield.dart.
  final String identityPreset;
  final bool fpDeviceModel;
  final String identityDeviceId;

  /// 'firefox' (Android version only) or 'chrome' (names the model).
  final String identityUaStyle;
  final bool fpScreen;

  /// Custom screen in CSS pixels; 0 means use the device preset.
  final int identityScreenWidth;
  final int identityScreenHeight;

  /// Custom pixel ratio; 0 means use the device preset.
  final double identityScreenDpr;
  final bool fpLanguage;
  final String identityLanguage;
  final bool fpBattery;
  final bool fpHideExtensions;

  /// Platform, vendor, plugins, touch points and similar browser details.
  final bool fpNavigator;
  final bool fpMediaDevices;
  final bool fpSpeechVoices;

  // Fingerprinting Strict: Standard protections plus timezone spoofing to UTC.
  // Kept in step with the Maximum preset for older settings.
  final bool fingerprintStrict;

  // Burn
  final bool burnOnExit;

  /// Standard-mode history a Burn removes. Default everything.
  final BurnRange burnRange;
  final DockCenterAction dockCenterAction;

  // Site defaults
  final String siteLocation;
  final String siteCamera;
  final String siteMic;
  final String siteNotifications;
  final bool siteJavaScript;
  final bool sitePopupsBlocked;
  final bool siteClipboardBlocked;
  final String siteAutoplay;
  final String siteDrm;

  /// Desktop Site (Default) for new tabs: 'Mobile' or 'Desktop'. The per-tab menu switch still works.
  final String siteDesktopDefault;
  final bool siteSensorsBlocked;

  // Custom search engine. The URL must be https and contain one %s.
  final String customSearchName;
  final String customSearchUrl;

  // Filter lists: newline-separated https URLs, user-triggered downloads only.
  final String customFilterUrls;

  // Regional & language lists: comma-separated ids from kRegionalFilterLists (filter_lists.dart).
  final String regionalFilterLists;

  // Custom rules: Adblock-style network rules, one per line. Applied by the native engine.
  final String customRules;

  /// Location & Sensor Privacy. See lib/services/location_privacy.dart.
  final LocationMode locationMode;

  /// Preset id from kMockLocationPresets, or "custom" for typed coordinates.
  final String mockPlace;
  final double mockLatitude;
  final double mockLongitude;

  /// IANA time zone used when mockTimezoneMatch is on (for example Europe/Zurich).
  final String mockTimezone;

  /// Random offset radius in km, 0 (off) to 5. The offset is picked once per page.
  final double mockJitterKm;
  final bool mockTimezoneMatch;

  /// Blocks devicemotion and deviceorientation events (sensor fingerprinting).
  final bool blockMotionSensors;

  // Per-site overrides: JSON object host -> {permission: allow|block|ask}.
  final String siteOverridesJson;

  /// Per-site Boosts JSON (darken/widen/sticky/images/font/zapped elements). See site_boosts.dart.
  final String siteBoostsJson;

  // Advanced
  final bool extDarkMode;
  final bool extSponsorBlock;
  final bool extCookieDismiss;
  final bool extBypassPaywalls;

  /// RDAP (WHOIS) domain lookup in the site sheet. Off by default:
  /// a lookup sends the domain to rdap.org and the registry.
  /// Never runs in Private or Tor tabs.
  final bool rdapWhoisEnabled;
  final bool devConsole;
  final String downloadLocation;
  final bool askWhereToSave;
  final bool stripExif;
  final bool wifiOnlyLargeDownloads;
  final bool parallelDownloader;

  /// Downloads from Tor tabs go through the Tor SOCKS proxy. Off means Tor-tab downloads are refused (never direct).
  final bool downloadViaTor;
  final double textScale;
  final bool forceEnableZoom;
  final bool highContrastFocus;
  // Accessibility.
  final bool fontInflation;
  final bool reduceMotion;
  final bool pageScrollbars;
  final bool showReaderButton;
  final bool simplifiedTabList;

  const SettingsState({
    this.hasCompletedOnboarding = false,
    this.notificationPermissionAsked = false,
    this.updateReminderEnabled = true,
    this.defaultEngine = SearchEngineId.duckduckgo,
    this.privateEngine = SearchEngineId.duckduckgo,
    this.torEngine = SearchEngineId.ddgOnion,
    this.searxngUrl = kSearxngPresetUrl,
    this.showSearchSuggestions = false,
    this.showLocalSuggestions = true,
    this.showTopSites = true,
    this.deAmpLinks = true,
    this.liteMode = false,
    this.backgroundPlay = true,
    this.googleTranslateEnabled = true,
    this.translateTargetLanguage = '',
    this.searchBangsEnabled = true,
    this.themeMode = ThemeModeSetting.oledDark,
    this.appLanguage = AppLanguage.english,
    this.accentColor = AccentColorSetting.oxideEmber,
    this.customAccentHex = kDefaultCustomAccentHex,
    this.addressBarPosition = AddressBarPosition.top,
    this.dockMode = DockMode.autoHideOnScroll,
    this.dockStyle = DockStyle.floating,
    this.toolbarShortcut = ToolbarShortcut.none,
    this.customiseLayoutJson = '{}',
    this.showShieldStatsOnHome = true,
    this.showSpeedDialOnHome = true,
    this.showJumpBackIn = true,
    this.showHomeButton = true,
    this.torSecurityLevel = TorSecurityLevel.safer,
    this.animationSpeed = AnimationSpeed.full,
    this.glassStyle = GlassStyle.subtle,
    this.tabLayout = TabLayout.grid2,
    this.autoCloseTabs = AutoCloseTabs.after90Days,
    this.inactiveTabsAfter = InactiveTabsAfter.after21Days,
    this.sleepTabsAfter = SleepTabsAfter.never,
    this.encryptedDns = true,
    this.strictDns = false,
    this.containerNames = const ['', '', '', '', ''],
    this.containerColors = kDefaultContainerColors,
    this.containerIcons = kDefaultContainerIcons,
    this.containerDomainsJson = '{}',
    this.encryptedDnsProvider = EncryptedDnsProvider.cloudflare,
    this.customDnsUrl = '',
    this.swipeToSwitchTabs = true,
    this.swipeDownOpensTabGrid = true,
    this.edgeSwipeNavigation = true,
    this.openLinksInBackground = false,
    this.newTabOpens = NewTabOpens.speedDialHome,
    this.pullToRefresh = true,
    this.externalLinkBehavior = ExternalLinkBehavior.newPrivateTab,
    this.blockAppDeepLinkHijacking = true,
    this.cleanShareQr = true,
    this.passwordSaveMode = 'Ask',
    this.passwordProvider = 'Oxide vault',
    this.bitwardenServer = 'https://vault.bitwarden.com',
    this.bitwardenEmail = '',
    this.neverSaveSites = const [],
    this.autoSignIn = false,
    this.lockPrivateTabs = false,
    this.blockLocalNetworkAccess =
        true, // on by default: pages must not probe the home network
    this.standardDiskCache = true,
    this.autoShredDomains = const [],
    this.shieldLevel = ShieldLevel.aggressive,
    this.filterEasyList = true,
    this.filterEasyPrivacy = true,
    this.filterUboBadware = true,
    this.filterFanboyAnnoyance = true,
    this.filterPeterLowe = false, // off by default (licence: non-commercial, see UBlockExtension.kt)
    this.filterPhishingDatabase = true,
    this.coreFilterLists =
        'ubo_filters,ubo_privacy,ubo_quick_fixes,ubo_unbreak,'
        'brave_unbreak,brave_specific,brave_social,brave_android_specific,'
        'brave_firstparty',
    this.filterAutoUpdate = true,
    this.shieldStandDownWithUblock = true,
    this.virusTotalEnabled =
        false, // opt-in, bring your own key; hash lookup only
    this.virusTotalApiKey = '',
    this.cookieBlocking = CookieBlocking.blockThirdParty,
    this.cookieAutoReject = true,
    this.stripTrackingParams = true,
    this.blockCnameCloaking =
        false, // OFF by default; matches NativeFlags.cnameCloaking
    this.blockBounceTracking = true,
    this.httpsMode = HttpsMode.balanced,
    this.torActivation =
        TorActivation.torTabsOnly, // onion tabs only by default
    this.torPrewarmOnLaunch =
        false, // opt-in: network-visible + battery/data cost
    this.torBridge = TorBridge.none,
    this.torBridgeLines = '',
    this.autoRedirectOnion = true,
    this.torCircuitIdleTimeout = '60 seconds',
    this.webrtcPolicy = 'Disable Non-Proxied UDP',
    this.blockScreenshotsPrivate = true,
    this.globalPrivacyControl = true,
    this.antiFingerprinting = true,
    this.fpCanvasNoise = true,
    this.fpWebglSpoof = true,
    this.fpAudioNoise = true,
    this.fpFontProtection = true,
    this.fpHardwareNormalize = true,
    this.fpTimezoneUtc = false,
    this.identityPreset = 'balanced',
    this.fpDeviceModel = true,
    this.identityDeviceId = 'pixel_8',
    this.identityUaStyle = 'firefox',
    this.fpScreen = true,
    this.identityScreenWidth = 0,
    this.identityScreenHeight = 0,
    this.identityScreenDpr = 0,
    this.fpLanguage = false,
    this.identityLanguage = 'en-US',
    this.fpBattery = true,
    this.fpHideExtensions = true,
    this.fpNavigator = true,
    this.fpMediaDevices = false,
    this.fpSpeechVoices = false,
    this.burnOnExit = false,
    this.burnRange = BurnRange.everything,
    this.dockCenterAction = DockCenterAction.burn,
    this.siteLocation = 'Blocked',
    this.siteCamera = 'Ask first',
    this.siteMic = 'Ask first',
    this.siteNotifications = 'Blocked',
    this.siteJavaScript = true,
    this.sitePopupsBlocked = true,
    this.siteClipboardBlocked = true,
    this.siteAutoplay = 'Blocked',
    this.siteDrm = 'Ask first',
    this.siteDesktopDefault = 'Mobile',
    this.siteSensorsBlocked = true,
    this.customSearchName = '',
    this.customSearchUrl = '',
    this.customFilterUrls = '',
    this.regionalFilterLists = '',
    this.customRules = '',
    this.locationMode = LocationMode.blockAll,
    this.mockPlace = 'zurich',
    this.mockLatitude = 47.3769,
    this.mockLongitude = 8.5417,
    this.mockTimezone = 'Europe/Zurich',
    this.mockJitterKm = 0,
    this.mockTimezoneMatch = true,
    this.blockMotionSensors = false,
    this.fingerprintStrict = false,
    this.siteOverridesJson = '{}',
    this.siteBoostsJson = '{}',
    this.extDarkMode = false,
    this.extSponsorBlock = true,
    this.extCookieDismiss = true,
    this.extBypassPaywalls = false,
    this.rdapWhoisEnabled = false,
    this.devConsole = false,
    this.downloadLocation = '/storage/emulated/0/Download/Oxide',
    this.askWhereToSave = false,
    this.stripExif = true,
    this.wifiOnlyLargeDownloads = false,
    this.parallelDownloader = true,
    this.downloadViaTor = true,
    this.textScale = 1.0,
    this.forceEnableZoom = true,
    this.highContrastFocus = false,
    this.fontInflation = false,
    this.reduceMotion = false,
    this.pageScrollbars = false,
    this.showReaderButton = true,
    this.simplifiedTabList = false,
  });

  SettingsState copyWith({
    bool? hasCompletedOnboarding,
    bool? notificationPermissionAsked,
    bool? updateReminderEnabled,
    SearchEngineId? defaultEngine,
    SearchEngineId? privateEngine,
    SearchEngineId? torEngine,
    String? searxngUrl,
    bool? showSearchSuggestions,
    bool? showLocalSuggestions,
    bool? showTopSites,
    bool? deAmpLinks,
    bool? liteMode,
    bool? backgroundPlay,
    bool? googleTranslateEnabled,
    String? translateTargetLanguage,
    bool? searchBangsEnabled,
    ThemeModeSetting? themeMode,
    AppLanguage? appLanguage,
    AccentColorSetting? accentColor,
    String? customAccentHex,
    AddressBarPosition? addressBarPosition,
    DockMode? dockMode,
    DockStyle? dockStyle,
    ToolbarShortcut? toolbarShortcut,
    String? customiseLayoutJson,
    bool? showShieldStatsOnHome,
    bool? showSpeedDialOnHome,
    bool? showJumpBackIn,
    bool? showHomeButton,
    TorSecurityLevel? torSecurityLevel,
    AnimationSpeed? animationSpeed,
    GlassStyle? glassStyle,
    TabLayout? tabLayout,
    AutoCloseTabs? autoCloseTabs,
    InactiveTabsAfter? inactiveTabsAfter,
    SleepTabsAfter? sleepTabsAfter,
    bool? encryptedDns,
    bool? strictDns,
    List<String>? containerNames,
    List<String>? containerColors,
    List<String>? containerIcons,
    String? containerDomainsJson,
    EncryptedDnsProvider? encryptedDnsProvider,
    String? customDnsUrl,
    bool? swipeToSwitchTabs,
    bool? swipeDownOpensTabGrid,
    bool? edgeSwipeNavigation,
    bool? openLinksInBackground,
    NewTabOpens? newTabOpens,
    bool? pullToRefresh,
    ExternalLinkBehavior? externalLinkBehavior,
    bool? blockAppDeepLinkHijacking,
    bool? cleanShareQr,
    String? passwordSaveMode,
    String? passwordProvider,
    String? bitwardenServer,
    String? bitwardenEmail,
    List<String>? neverSaveSites,
    bool? autoSignIn,
    bool? lockPrivateTabs,
    bool? blockLocalNetworkAccess,
    bool? standardDiskCache,
    List<String>? autoShredDomains,
    ShieldLevel? shieldLevel,
    bool? filterEasyList,
    bool? filterEasyPrivacy,
    bool? filterUboBadware,
    bool? filterFanboyAnnoyance,
    bool? filterPeterLowe,
    bool? filterPhishingDatabase,
    String? coreFilterLists,
    bool? filterAutoUpdate,
    bool? shieldStandDownWithUblock,
    bool? virusTotalEnabled,
    String? virusTotalApiKey,
    CookieBlocking? cookieBlocking,
    bool? cookieAutoReject,
    bool? stripTrackingParams,
    bool? blockCnameCloaking,
    bool? blockBounceTracking,
    HttpsMode? httpsMode,
    TorActivation? torActivation,
    bool? torPrewarmOnLaunch,
    TorBridge? torBridge,
    String? torBridgeLines,
    bool? autoRedirectOnion,
    String? torCircuitIdleTimeout,
    String? webrtcPolicy,
    bool? blockScreenshotsPrivate,
    bool? globalPrivacyControl,
    bool? antiFingerprinting,
    bool? fpCanvasNoise,
    bool? fpWebglSpoof,
    bool? fpAudioNoise,
    bool? fpFontProtection,
    bool? fpHardwareNormalize,
    bool? fpTimezoneUtc,
    String? identityPreset,
    bool? fpDeviceModel,
    String? identityDeviceId,
    String? identityUaStyle,
    bool? fpScreen,
    int? identityScreenWidth,
    int? identityScreenHeight,
    double? identityScreenDpr,
    bool? fpLanguage,
    String? identityLanguage,
    bool? fpBattery,
    bool? fpHideExtensions,
    bool? fpNavigator,
    bool? fpMediaDevices,
    bool? fpSpeechVoices,
    bool? burnOnExit,
    BurnRange? burnRange,
    DockCenterAction? dockCenterAction,
    String? siteLocation,
    String? siteCamera,
    String? siteMic,
    String? siteNotifications,
    bool? siteJavaScript,
    bool? sitePopupsBlocked,
    bool? siteClipboardBlocked,
    String? siteAutoplay,
    String? siteDrm,
    String? siteDesktopDefault,
    bool? siteSensorsBlocked,
    String? customSearchName,
    String? customSearchUrl,
    String? customFilterUrls,
    String? regionalFilterLists,
    String? customRules,
    LocationMode? locationMode,
    String? mockPlace,
    double? mockLatitude,
    double? mockLongitude,
    String? mockTimezone,
    double? mockJitterKm,
    bool? mockTimezoneMatch,
    bool? blockMotionSensors,
    bool? fingerprintStrict,
    String? siteOverridesJson,
    String? siteBoostsJson,
    bool? extDarkMode,
    bool? extSponsorBlock,
    bool? extCookieDismiss,
    bool? extBypassPaywalls,
    bool? rdapWhoisEnabled,
    bool? devConsole,
    String? downloadLocation,
    bool? askWhereToSave,
    bool? stripExif,
    bool? wifiOnlyLargeDownloads,
    bool? parallelDownloader,
    bool? downloadViaTor,
    double? textScale,
    bool? forceEnableZoom,
    bool? highContrastFocus,
    bool? fontInflation,
    bool? reduceMotion,
    bool? pageScrollbars,
    bool? showReaderButton,
    bool? simplifiedTabList,
  }) {
    return SettingsState(
      hasCompletedOnboarding:
          hasCompletedOnboarding ?? this.hasCompletedOnboarding,
      notificationPermissionAsked:
          notificationPermissionAsked ?? this.notificationPermissionAsked,
      updateReminderEnabled:
          updateReminderEnabled ?? this.updateReminderEnabled,
      defaultEngine: defaultEngine ?? this.defaultEngine,
      privateEngine: privateEngine ?? this.privateEngine,
      torEngine: torEngine ?? this.torEngine,
      searxngUrl: searxngUrl ?? this.searxngUrl,
      showSearchSuggestions:
          showSearchSuggestions ?? this.showSearchSuggestions,
      showLocalSuggestions: showLocalSuggestions ?? this.showLocalSuggestions,
      showTopSites: showTopSites ?? this.showTopSites,
      deAmpLinks: deAmpLinks ?? this.deAmpLinks,
      liteMode: liteMode ?? this.liteMode,
      backgroundPlay: backgroundPlay ?? this.backgroundPlay,
      googleTranslateEnabled:
          googleTranslateEnabled ?? this.googleTranslateEnabled,
      translateTargetLanguage:
          translateTargetLanguage ?? this.translateTargetLanguage,
      searchBangsEnabled: searchBangsEnabled ?? this.searchBangsEnabled,
      themeMode: themeMode ?? this.themeMode,
      appLanguage: appLanguage ?? this.appLanguage,
      accentColor: accentColor ?? this.accentColor,
      customAccentHex:
          normalizeAccentHex(customAccentHex ?? '') ?? this.customAccentHex,
      addressBarPosition: addressBarPosition ?? this.addressBarPosition,
      dockMode: dockMode ?? this.dockMode,
      dockStyle: dockStyle ?? this.dockStyle,
      toolbarShortcut: toolbarShortcut ?? this.toolbarShortcut,
      customiseLayoutJson: customiseLayoutJson ?? this.customiseLayoutJson,
      showShieldStatsOnHome:
          showShieldStatsOnHome ?? this.showShieldStatsOnHome,
      showSpeedDialOnHome: showSpeedDialOnHome ?? this.showSpeedDialOnHome,
      showJumpBackIn: showJumpBackIn ?? this.showJumpBackIn,
      showHomeButton: showHomeButton ?? this.showHomeButton,
      torSecurityLevel: torSecurityLevel ?? this.torSecurityLevel,
      animationSpeed: animationSpeed ?? this.animationSpeed,
      glassStyle: glassStyle ?? this.glassStyle,
      tabLayout: tabLayout ?? this.tabLayout,
      autoCloseTabs: autoCloseTabs ?? this.autoCloseTabs,
      inactiveTabsAfter: inactiveTabsAfter ?? this.inactiveTabsAfter,
      sleepTabsAfter: sleepTabsAfter ?? this.sleepTabsAfter,
      encryptedDns: encryptedDns ?? this.encryptedDns,
      strictDns: strictDns ?? this.strictDns,
      containerNames: containerNames ?? this.containerNames,
      containerColors: containerColors ?? this.containerColors,
      containerIcons: containerIcons ?? this.containerIcons,
      containerDomainsJson: containerDomainsJson ?? this.containerDomainsJson,
      encryptedDnsProvider: encryptedDnsProvider ?? this.encryptedDnsProvider,
      customDnsUrl: customDnsUrl ?? this.customDnsUrl,
      swipeToSwitchTabs: swipeToSwitchTabs ?? this.swipeToSwitchTabs,
      swipeDownOpensTabGrid:
          swipeDownOpensTabGrid ?? this.swipeDownOpensTabGrid,
      edgeSwipeNavigation: edgeSwipeNavigation ?? this.edgeSwipeNavigation,
      openLinksInBackground:
          openLinksInBackground ?? this.openLinksInBackground,
      newTabOpens: newTabOpens ?? this.newTabOpens,
      pullToRefresh: pullToRefresh ?? this.pullToRefresh,
      externalLinkBehavior: externalLinkBehavior ?? this.externalLinkBehavior,
      blockAppDeepLinkHijacking:
          blockAppDeepLinkHijacking ?? this.blockAppDeepLinkHijacking,
      cleanShareQr: cleanShareQr ?? this.cleanShareQr,
      passwordSaveMode: passwordSaveMode ?? this.passwordSaveMode,
      passwordProvider: passwordProvider ?? this.passwordProvider,
      bitwardenServer: bitwardenServer ?? this.bitwardenServer,
      bitwardenEmail: bitwardenEmail ?? this.bitwardenEmail,
      neverSaveSites: neverSaveSites ?? this.neverSaveSites,
      autoSignIn: autoSignIn ?? this.autoSignIn,
      lockPrivateTabs: lockPrivateTabs ?? this.lockPrivateTabs,
      blockLocalNetworkAccess:
          blockLocalNetworkAccess ?? this.blockLocalNetworkAccess,
      standardDiskCache: standardDiskCache ?? this.standardDiskCache,
      autoShredDomains: autoShredDomains ?? this.autoShredDomains,
      shieldLevel: shieldLevel ?? this.shieldLevel,
      filterEasyList: filterEasyList ?? this.filterEasyList,
      filterEasyPrivacy: filterEasyPrivacy ?? this.filterEasyPrivacy,
      filterUboBadware: filterUboBadware ?? this.filterUboBadware,
      filterFanboyAnnoyance:
          filterFanboyAnnoyance ?? this.filterFanboyAnnoyance,
      filterPeterLowe: filterPeterLowe ?? this.filterPeterLowe,
      filterPhishingDatabase:
          filterPhishingDatabase ?? this.filterPhishingDatabase,
      coreFilterLists: coreFilterLists ?? this.coreFilterLists,
      filterAutoUpdate: filterAutoUpdate ?? this.filterAutoUpdate,
      shieldStandDownWithUblock:
          shieldStandDownWithUblock ?? this.shieldStandDownWithUblock,
      virusTotalEnabled: virusTotalEnabled ?? this.virusTotalEnabled,
      virusTotalApiKey: virusTotalApiKey ?? this.virusTotalApiKey,
      cookieBlocking: cookieBlocking ?? this.cookieBlocking,
      cookieAutoReject: cookieAutoReject ?? this.cookieAutoReject,
      stripTrackingParams: stripTrackingParams ?? this.stripTrackingParams,
      blockCnameCloaking: blockCnameCloaking ?? this.blockCnameCloaking,
      blockBounceTracking: blockBounceTracking ?? this.blockBounceTracking,
      httpsMode: httpsMode ?? this.httpsMode,
      torActivation: torActivation ?? this.torActivation,
      torPrewarmOnLaunch: torPrewarmOnLaunch ?? this.torPrewarmOnLaunch,
      torBridge: torBridge ?? this.torBridge,
      torBridgeLines: torBridgeLines ?? this.torBridgeLines,
      autoRedirectOnion: autoRedirectOnion ?? this.autoRedirectOnion,
      torCircuitIdleTimeout:
          torCircuitIdleTimeout ?? this.torCircuitIdleTimeout,
      webrtcPolicy: webrtcPolicy ?? this.webrtcPolicy,
      blockScreenshotsPrivate:
          blockScreenshotsPrivate ?? this.blockScreenshotsPrivate,
      globalPrivacyControl: globalPrivacyControl ?? this.globalPrivacyControl,
      antiFingerprinting: antiFingerprinting ?? this.antiFingerprinting,
      fpCanvasNoise: fpCanvasNoise ?? this.fpCanvasNoise,
      fpWebglSpoof: fpWebglSpoof ?? this.fpWebglSpoof,
      fpAudioNoise: fpAudioNoise ?? this.fpAudioNoise,
      fpFontProtection: fpFontProtection ?? this.fpFontProtection,
      fpHardwareNormalize: fpHardwareNormalize ?? this.fpHardwareNormalize,
      fpTimezoneUtc: fpTimezoneUtc ?? this.fpTimezoneUtc,
      identityPreset: identityPreset ?? this.identityPreset,
      fpDeviceModel: fpDeviceModel ?? this.fpDeviceModel,
      identityDeviceId: identityDeviceId ?? this.identityDeviceId,
      identityUaStyle: identityUaStyle ?? this.identityUaStyle,
      fpScreen: fpScreen ?? this.fpScreen,
      identityScreenWidth: identityScreenWidth ?? this.identityScreenWidth,
      identityScreenHeight: identityScreenHeight ?? this.identityScreenHeight,
      identityScreenDpr: identityScreenDpr ?? this.identityScreenDpr,
      fpLanguage: fpLanguage ?? this.fpLanguage,
      identityLanguage: identityLanguage ?? this.identityLanguage,
      fpBattery: fpBattery ?? this.fpBattery,
      fpHideExtensions: fpHideExtensions ?? this.fpHideExtensions,
      fpNavigator: fpNavigator ?? this.fpNavigator,
      fpMediaDevices: fpMediaDevices ?? this.fpMediaDevices,
      fpSpeechVoices: fpSpeechVoices ?? this.fpSpeechVoices,
      burnOnExit: burnOnExit ?? this.burnOnExit,
      burnRange: burnRange ?? this.burnRange,
      dockCenterAction: dockCenterAction ?? this.dockCenterAction,
      siteLocation: siteLocation ?? this.siteLocation,
      siteCamera: siteCamera ?? this.siteCamera,
      siteMic: siteMic ?? this.siteMic,
      siteNotifications: siteNotifications ?? this.siteNotifications,
      siteJavaScript: siteJavaScript ?? this.siteJavaScript,
      sitePopupsBlocked: sitePopupsBlocked ?? this.sitePopupsBlocked,
      siteClipboardBlocked: siteClipboardBlocked ?? this.siteClipboardBlocked,
      siteAutoplay: siteAutoplay ?? this.siteAutoplay,
      siteDrm: siteDrm ?? this.siteDrm,
      siteDesktopDefault: siteDesktopDefault ?? this.siteDesktopDefault,
      siteSensorsBlocked: siteSensorsBlocked ?? this.siteSensorsBlocked,
      customSearchName: customSearchName ?? this.customSearchName,
      customSearchUrl: customSearchUrl ?? this.customSearchUrl,
      customFilterUrls: customFilterUrls ?? this.customFilterUrls,
      regionalFilterLists: regionalFilterLists ?? this.regionalFilterLists,
      customRules: customRules ?? this.customRules,
      locationMode: locationMode ?? this.locationMode,
      mockPlace: mockPlace ?? this.mockPlace,
      mockLatitude: mockLatitude ?? this.mockLatitude,
      mockLongitude: mockLongitude ?? this.mockLongitude,
      mockTimezone: mockTimezone ?? this.mockTimezone,
      mockJitterKm: mockJitterKm ?? this.mockJitterKm,
      mockTimezoneMatch: mockTimezoneMatch ?? this.mockTimezoneMatch,
      blockMotionSensors: blockMotionSensors ?? this.blockMotionSensors,
      fingerprintStrict: fingerprintStrict ?? this.fingerprintStrict,
      siteOverridesJson: siteOverridesJson ?? this.siteOverridesJson,
      siteBoostsJson: siteBoostsJson ?? this.siteBoostsJson,
      extDarkMode: extDarkMode ?? this.extDarkMode,
      extSponsorBlock: extSponsorBlock ?? this.extSponsorBlock,
      extCookieDismiss: extCookieDismiss ?? this.extCookieDismiss,
      extBypassPaywalls: extBypassPaywalls ?? this.extBypassPaywalls,
      rdapWhoisEnabled: rdapWhoisEnabled ?? this.rdapWhoisEnabled,
      devConsole: devConsole ?? this.devConsole,
      downloadLocation: downloadLocation ?? this.downloadLocation,
      askWhereToSave: askWhereToSave ?? this.askWhereToSave,
      stripExif: stripExif ?? this.stripExif,
      wifiOnlyLargeDownloads:
          wifiOnlyLargeDownloads ?? this.wifiOnlyLargeDownloads,
      parallelDownloader: parallelDownloader ?? this.parallelDownloader,
      downloadViaTor: downloadViaTor ?? this.downloadViaTor,
      textScale: textScale ?? this.textScale,
      forceEnableZoom: forceEnableZoom ?? this.forceEnableZoom,
      highContrastFocus: highContrastFocus ?? this.highContrastFocus,
      fontInflation: fontInflation ?? this.fontInflation,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      pageScrollbars: pageScrollbars ?? this.pageScrollbars,
      showReaderButton: showReaderButton ?? this.showReaderButton,
      simplifiedTabList: simplifiedTabList ?? this.simplifiedTabList,
    );
  }

  /// True when the custom engine has a usable name and an https URL with exactly one %s.
  bool get hasCustomSearch =>
      isValidCustomSearch(customSearchName, customSearchUrl);

  /// The engine for one id, with the user's custom engine, SearXNG instance and the Tor engine filled in.
  SearchEngine engineFor(SearchEngineId id) {
    if (id == SearchEngineId.custom) {
      if (hasCustomSearch) {
        return SearchEngine(
          id: SearchEngineId.custom,
          name: customSearchName.trim(),
          subtitle: 'Custom',
          templateUrl: customSearchUrl.trim(),
        );
      }
      return kSearchEngines.first;
    }
    if (id == SearchEngineId.searxng) {
      return SearchEngine(
        id: SearchEngineId.searxng,
        name: 'SearXNG',
        subtitle: 'Open-source privacy metasearch',
        templateUrl: searxngTemplateFrom(searxngUrl) ?? kSearxngPresetUrl,
      );
    }
    if (id == SearchEngineId.ddgOnion) return kDdgOnionEngine;
    if (id == SearchEngineId.wikipedia) return kWikipediaEngine;
    return kSearchEngines.firstWhere(
      (e) => e.id == id,
      orElse: () => kSearchEngines.first,
    );
  }

  /// Standard-tab engine (the Standard tab engine setting).
  SearchEngine get defaultSearchEngine => engineFor(defaultEngine);

  /// Private (non-Tor) tab engine. Always an HTTPS engine: a .onion address is never used here.
  SearchEngine get privateSearchEngine {
    final e = engineFor(privateEngine);
    return (e.isOnionAddress || e.id == SearchEngineId.ddgOnion)
        ? kSearchEngines.first
        : e;
  }

  /// Tor (onion) tab engine. Its .onion address is used only in a Tor tab.
  SearchEngine get torSearchEngine => engineFor(torEngine);

  /// The engine a tab uses for its address-bar and Home searches.
  SearchEngine searchEngineForTab({
    required bool isOnion,
    required bool isPrivate,
  }) {
    if (isOnion) return torSearchEngine;
    if (isPrivate) return privateSearchEngine;
    return defaultSearchEngine;
  }

  /// The built-in engines, resolved (SearXNG uses the user's instance).
  List<SearchEngine> get standardEngines => [
    for (final e in kSearchEngines) engineFor(e.id),
  ];

  /// The one-tap engines under the address bar, in order.
  List<SearchEngine> get quickSearchEngines => [
    for (final id in kQuickSearchOrder) engineFor(id),
  ];
}

/// Validates the custom search engine form. Returns null when valid, else the reason.
String? customSearchError(String name, String url) {
  if (name.trim().isEmpty) return 'Enter a name.';
  if (name.trim().length > 32) return 'Name must be 32 characters or fewer.';
  final u = url.trim();
  if (!u.startsWith('https://')) {
    return 'The search URL must start with https://';
  }
  final count = '%s'.allMatches(u).length;
  if (count != 1) return 'The URL must contain exactly one %s.';
  final uri = Uri.tryParse(u.replaceAll('%s', 'x'));
  if (uri == null || uri.host.isEmpty) return 'That URL is not valid.';
  return null;
}

bool isValidCustomSearch(String name, String url) =>
    customSearchError(name, url) == null;

/// True when [template] may be used as a search template at resolve time
/// http/https only, a real host, exactly one `%s`. The custom
/// search form is stricter (https only, see [customSearchError]); this is
/// the resolver-side floor so a stored/synced/hand-built template with
/// another scheme (`javascript:`, `file:`, `intent:`…) can never be
/// handed to the page loader as a search address.
bool isValidSearchTemplate(String template) {
  final t = template.trim();
  if ('%s'.allMatches(t).length != 1) return false;
  final uri = Uri.tryParse(t.replaceAll('%s', 'x'));
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  if (uri.host.isEmpty) return false;
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
  return true;
}
