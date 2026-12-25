import '../models/settings_model.dart';

/// A built-in filter list that the Filter Lists toggles control.
/// Lists are downloaded at runtime (first launch, daily auto-update, or Force
/// Update), never bundled, and keep their own licences:
/// EasyList/EasyPrivacy/Fanboy's dual GPL-3.0/CC BY-SA 3.0, uBlock Origin
/// lists GPL-3.0, Brave lists MPL-2.0, Peter Lowe's non-commercial terms
/// (off by default). The adblock-rust engine itself is MPL-2.0.
class BuiltInFilterList {
  const BuiltInFilterList({
    required this.name,
    required this.url,
    required this.file,
    required this.enabled,
    this.id,
    this.license = '',
    this.subtitle = '',
    this.defaultOn = true,
  });

  final String name;
  final String url;

  /// File name inside filesDir/filters. The native side only accepts [a-z0-9_]+.txt.
  final String file;
  final bool Function(SettingsState s) enabled;

  /// Core-list id (uBlock Origin / Brave sets). Several files can share one
  /// id — one toggle controls them all (uBO's filters.txt !#includes its
  /// general + per-year files, which adblock-rust does not resolve, so each
  /// is downloaded separately, exactly as Brave's default component does).
  /// Null for the original bool-backed lists.
  final String? id;
  final String license;
  final String subtitle;
  final bool defaultOn;
}

bool Function(SettingsState) _core(String id) =>
    (s) => coreFilterIds(s).contains(id);

const _ubo =
    'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters';
const _brave = 'https://raw.githubusercontent.com/brave/adblock-lists/master';

final List<BuiltInFilterList> kBuiltInFilterLists = [
  BuiltInFilterList(
    name: 'EasyList',
    url: 'https://easylist.to/easylist/easylist.txt',
    file: 'easylist.txt',
    enabled: (s) => s.filterEasyList,
    license: 'GPL-3.0 / CC BY-SA 3.0',
    subtitle: 'Blocks most ads and banners on websites.',
  ),
  BuiltInFilterList(
    name: 'EasyPrivacy',
    url: 'https://easylist.to/easylist/easyprivacy.txt',
    file: 'easyprivacy.txt',
    enabled: (s) => s.filterEasyPrivacy,
    license: 'GPL-3.0 / CC BY-SA 3.0',
    subtitle: 'Blocks trackers that follow you between sites.',
  ),
  // --- UBlock Origin core set (GPL). These complement EasyList /
  // EasyPrivacy rather than duplicating them: they are uBO's own rules,
  // which is why uBO and Brave both enable the whole set by default. No
  // combined EasyList+EasyPrivacy bundle is offered, so nothing downloads
  // the same rules twice.
  BuiltInFilterList(
    id: 'ubo_filters',
    name: 'uBlock Origin – Filters',
    url: '$_ubo/filters.txt',
    file: 'ubo_filters.txt',
    enabled: _core('ubo_filters'),
    license: 'GPL-3.0',
    subtitle: 'uBlock Origin core ad-blocking rules.',
  ),
  BuiltInFilterList(
    id: 'ubo_filters',
    name: 'uBlock Origin – Filters',
    url: '$_ubo/filters-general.txt',
    file: 'ubo_filters_general.txt',
    enabled: _core('ubo_filters'),
    license: 'GPL-3.0',
  ),
  for (final year in [2020, 2021, 2022, 2023, 2024, 2025, 2026])
    BuiltInFilterList(
      id: 'ubo_filters',
      name: 'uBlock Origin – Filters',
      url: '$_ubo/filters-$year.txt',
      file: 'ubo_filters_$year.txt',
      enabled: _core('ubo_filters'),
      license: 'GPL-3.0',
    ),
  BuiltInFilterList(
    id: 'ubo_privacy',
    name: 'uBlock Origin – Privacy',
    url: '$_ubo/privacy.txt',
    file: 'ubo_privacy.txt',
    enabled: _core('ubo_privacy'),
    license: 'GPL-3.0',
    subtitle: 'uBlock Origin tracker and privacy rules.',
  ),
  BuiltInFilterList(
    id: 'ubo_privacy',
    name: 'uBlock Origin – Privacy',
    url: '$_ubo/resource-abuse.txt',
    file: 'ubo_resource_abuse.txt',
    enabled: _core('ubo_privacy'),
    license: 'GPL-3.0',
  ),
  BuiltInFilterList(
    id: 'ubo_quick_fixes',
    name: 'uBlock Origin – Quick Fixes',
    url: '$_ubo/quick-fixes.txt',
    file: 'ubo_quick_fixes.txt',
    enabled: _core('ubo_quick_fixes'),
    license: 'GPL-3.0',
    subtitle: 'Fast fixes for sites broken by blocking.',
  ),
  BuiltInFilterList(
    id: 'ubo_unbreak',
    name: 'uBlock Origin – Unbreak',
    url: '$_ubo/unbreak.txt',
    file: 'ubo_unbreak.txt',
    enabled: _core('ubo_unbreak'),
    license: 'GPL-3.0',
    subtitle: 'Exceptions that keep sites working with blocking on.',
  ),
  BuiltInFilterList(
    name: 'uBlock Origin badware',
    url: '$_ubo/badware.txt',
    file: 'ubo_badware.txt',
    enabled: (s) => s.filterUboBadware,
    license: 'GPL-3.0',
  ),
  // --- Brave lists (MPL), the Brave-default additions on top of the
  // uBlock Origin set. brave-unbreak lives at the repo root; the copy under
  // brave-lists/ is a stub.
  BuiltInFilterList(
    id: 'brave_unbreak',
    name: 'Oxide – Unbreak',
    url: '$_brave/brave-unbreak.txt',
    file: 'brave_unbreak.txt',
    enabled: _core('brave_unbreak'),
    license: 'MPL-2.0',
    subtitle: 'Oxide exceptions that keep sites working.',
  ),
  BuiltInFilterList(
    id: 'brave_specific',
    name: 'Oxide – Specific',
    url: '$_brave/brave-lists/brave-specific.txt',
    file: 'brave_specific.txt',
    enabled: _core('brave_specific'),
    license: 'MPL-2.0',
    subtitle: 'Oxide ad and tracker rules.',
  ),
  BuiltInFilterList(
    id: 'brave_social',
    name: 'Oxide – Social',
    url: '$_brave/brave-lists/brave-social.txt',
    file: 'brave_social.txt',
    enabled: _core('brave_social'),
    license: 'MPL-2.0',
    subtitle: 'Oxide social-media widget rules.',
  ),
  BuiltInFilterList(
    id: 'brave_android_specific',
    name: 'Oxide – Android Specific',
    url: '$_brave/brave-lists/brave-android-specific.txt',
    file: 'brave_android_specific.txt',
    enabled: _core('brave_android_specific'),
    license: 'MPL-2.0',
    subtitle: 'Oxide fixes specific to Android.',
  ),
  BuiltInFilterList(
    id: 'brave_firstparty',
    name: 'Oxide – First Party',
    url: '$_brave/brave-lists/brave-firstparty.txt',
    file: 'brave_firstparty.txt',
    enabled: _core('brave_firstparty'),
    license: 'MPL-2.0',
    subtitle: 'Rules that also apply to first-party requests.',
  ),
  BuiltInFilterList(
    name: "Fanboy's Annoyance",
    url: 'https://easylist.to/easylist/fanboy-annoyance.txt',
    file: 'fanboy_annoyance.txt',
    enabled: (s) => s.filterFanboyAnnoyance,
    license: 'GPL-3.0 / CC BY-SA 3.0',
  ),
  BuiltInFilterList(
    name: 'Phishing.Database (active phishing domains)',
    url: 'https://raw.githubusercontent.com/Phishing-Database/Phishing.Database/master/phishing-domains-ACTIVE.txt',
    file: 'phishing_domains.txt',
    enabled: (s) => s.filterPhishingDatabase,
    subtitle: 'Warns before opening known phishing sites. Checked on this phone only.',
  ),
  BuiltInFilterList(
    name: "Peter Lowe's ad servers",
    url: 'https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext',
    file: 'peter_lowe.txt',
    enabled: (s) => s.filterPeterLowe,
    license: 'Non-commercial',
    defaultOn: false,
  ),
];

/// Core (id-backed) catalog entries: uBlock Origin + Brave sets.
List<BuiltInFilterList> get kCoreFilterLists => [
  for (final b in kBuiltInFilterLists)
    if (b.id != null) b,
];

/// Core list ids, in catalog order, one per toggle.
List<String> get kCoreFilterListIds {
  final seen = <String>[];
  for (final b in kCoreFilterLists) {
    if (!seen.contains(b.id)) seen.add(b.id!);
  }
  return seen;
}

/// Ids enabled by default (SettingsState.coreFilterLists default mirrors this).
List<String> get kDefaultCoreFilterListIds {
  final seen = <String>[];
  for (final b in kCoreFilterLists) {
    if (b.defaultOn && !seen.contains(b.id)) seen.add(b.id!);
  }
  return seen;
}

/// First catalog entry for a core [id] (name/subtitle/license for the toggle).
BuiltInFilterList coreFilterListById(String id) =>
    kCoreFilterLists.firstWhere((b) => b.id == id);

/// Ids of the core lists turned on (comma-separated in
/// [SettingsState.coreFilterLists]). Unknown ids are dropped.
List<String> coreFilterIds(SettingsState s) {
  final known = kCoreFilterListIds.toSet();
  return s.coreFilterLists
      .split(',')
      .map((e) => e.trim())
      .where((e) => known.contains(e))
      .toList();
}

/// Regional and language lists. URLs checked from the build sandbox: each returned HTTP 200.
/// Downloaded with the daily auto-update or Force Update, like every other list.
class RegionalFilterList {
  const RegionalFilterList({
    required this.id,
    required this.name,
    required this.url,
    required this.file,
  });
  final String id;
  final String name;
  final String url;
  final String file;
}

const List<RegionalFilterList> kRegionalFilterLists = [
  RegionalFilterList(
    id: 'de',
    name: 'German',
    url: 'https://easylist.to/easylistgermany/easylistgermany.txt',
    file: 'regional_de.txt',
  ),
  RegionalFilterList(
    id: 'fr',
    name: 'French',
    url: 'https://easylist-downloads.adblockplus.org/liste_fr.txt',
    file: 'regional_fr.txt',
  ),
  RegionalFilterList(
    id: 'it',
    name: 'Italian',
    url: 'https://easylist-downloads.adblockplus.org/easylistitaly.txt',
    file: 'regional_it.txt',
  ),
  RegionalFilterList(
    id: 'nl',
    name: 'Dutch',
    url: 'https://easylist-downloads.adblockplus.org/easylistdutch.txt',
    file: 'regional_nl.txt',
  ),
  RegionalFilterList(
    id: 'es',
    name: 'Spanish',
    url: 'https://easylist-downloads.adblockplus.org/easylistspanish.txt',
    file: 'regional_es.txt',
  ),
  RegionalFilterList(
    id: 'ru',
    name: 'Russian',
    url: 'https://easylist-downloads.adblockplus.org/ruadlist.txt',
    file: 'regional_ru.txt',
  ),
  RegionalFilterList(
    id: 'zh',
    name: 'Chinese',
    url: 'https://easylist-downloads.adblockplus.org/easylistchina.txt',
    file: 'regional_zh.txt',
  ),
];

/// Ids of the regional lists turned on (comma-separated in [SettingsState.regionalFilterLists]). Unknown ids are dropped.
List<String> regionalFilterIds(SettingsState s) {
  final known = {for (final r in kRegionalFilterLists) r.id};
  return s.regionalFilterLists
      .split(',')
      .map((e) => e.trim())
      .where((e) => known.contains(e))
      .toList();
}

List<RegionalFilterList> enabledRegionalLists(SettingsState s) {
  final on = regionalFilterIds(s).toSet();
  return [
    for (final r in kRegionalFilterLists)
      if (on.contains(r.id)) r,
  ];
}

/// Most custom filter lists that are ever downloaded or loaded. Each
/// list may be up to 16 MB natively and updates daily, so an unbounded
/// stored list (hand-edited prefs, a restored profile) could exhaust
/// storage and bandwidth; the cap is enforced here, the one place every
/// download/load path reads through.
const int kMaxCustomFilterLists = 20;

/// Custom list URLs stored one per line in [SettingsState.customFilterUrls],
/// deduped and capped at [kMaxCustomFilterLists].
List<String> customFilterUrls(SettingsState s) {
  final out = <String>[];
  for (final line in s.customFilterUrls.split('\n')) {
    final url = line.trim();
    if (url.isEmpty || url.length > 2048) continue;
    if (!out.contains(url)) out.add(url);
    if (out.length >= kMaxCustomFilterLists) break;
  }
  return out;
}

/// Deterministic file name for a custom list URL. The name is derived from the URL, so the same URL always maps to the same file.
/// A readable prefix is kept, then a 64-bit hash (two independent 32-bit hashes) of the exact URL,
/// so URLs that differ only in punctuation, case, or past the prefix never share a file.
/// Note: this renames files written by older versions; they are fetched again on the next Force Update.
String customFileName(String url) {
  final safe = url.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '_');
  final trimmed = safe.length > 48 ? safe.substring(0, 48) : safe;
  return 'custom_${trimmed}_${_urlHash(url)}.txt';
}

/// FNV-1a and djb2 over the exact URL text, as 16 lower-case hex digits ([a-z0-9] only,
/// so the whole name stays inside the native [a-z0-9_]+.txt rule).
String _urlHash(String url) {
  var fnv = 0x811c9dc5;
  var djb = 5381;
  for (final unit in url.codeUnits) {
    fnv = ((fnv ^ unit) * 0x01000193) & 0xffffffff;
    djb = ((djb * 33) ^ unit) & 0xffffffff;
  }
  return fnv.toRadixString(16).padLeft(8, '0') +
      djb.toRadixString(16).padLeft(8, '0');
}

/// Files the shield should load: enabled built-ins plus every custom list.
List<String> enabledFilterFiles(SettingsState s) => [
  for (final b in kBuiltInFilterLists)
    if (b.enabled(s)) b.file,
  for (final r in enabledRegionalLists(s)) r.file,
  for (final u in customFilterUrls(s)) customFileName(u),
];

/// Items to download (daily auto-update and Force Update alike): enabled built-ins plus custom lists.
List<Map<String, String>> filterDownloadItems(SettingsState s) => [
  for (final b in kBuiltInFilterLists)
    if (b.enabled(s)) {'url': b.url, 'file': b.file},
  for (final r in enabledRegionalLists(s)) {'url': r.url, 'file': r.file},
  for (final u in customFilterUrls(s)) {'url': u, 'file': customFileName(u)},
];

/// Upper bound for the custom rules text, in characters. Matches the native limit (FilterDownloader.MAX_CUSTOM_RULES_CHARS).
const int kCustomRulesMaxChars = 262144;

/// Lines that the native engine can use: not blank, not a comment (!), not a section header ([).
/// Cosmetic rules (##) are counted here, but the engine skips them.
int customRuleLines(String text) => text
    .split('\n')
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty && !e.startsWith('!') && !e.startsWith('['))
    .length;
