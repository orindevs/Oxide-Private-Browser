/// Command palette + omnibox `@` commands.
/// Pure Dart, no I/O and no network: callers pass the already-local lists
/// (open tabs, DataStore history/bookmarks rows) and this file only parses
/// and ranks. Nothing here is AI, nothing leaves the device, and a command
/// query must never be handed to a search engine or to remote suggestions.
/// Privacy rules enforced here, not just in the UI:
/// - `@tabs` only ever lists tabs of the *current* tab kind, so standard
/// tabs never surface inside a private/onion context (or the reverse).
/// - `@bookmarks` / `@history` return nothing outside a standard tab, so
/// standard browsing data cannot leak into a private/onion surface.
/// - Bookmark/history rows are http(s) only and never `.onion`, matching
/// [LocalSuggestions] (local_suggestions.dart).
library;

import 'host_classification.dart';

/// The tab kind a palette/omnibox command runs in. Mirrors TabKind without
/// importing the model, so this file stays pure and unit-testable.
enum CommandTabKind { standard, privateTab, onion }

extension CommandTabKindX on CommandTabKind {
  bool get isPrivate => this != CommandTabKind.standard;

  String get label => switch (this) {
    CommandTabKind.standard => 'Standard',
    CommandTabKind.privateTab => 'Private',
    CommandTabKind.onion => 'Tor',
  };
}

/// An omnibox scope: `@tabs`, `@bookmarks`, `@history`, `@settings`.
enum OmniboxScope { tabs, bookmarks, history, settings }

extension OmniboxScopeX on OmniboxScope {
  /// Canonical typed form, e.g. `@tabs`.
  String get token => '@$name';

  String get label => switch (this) {
    OmniboxScope.tabs => 'Tabs',
    OmniboxScope.bookmarks => 'Bookmarks',
    OmniboxScope.history => 'History',
    OmniboxScope.settings => 'Settings',
  };

  String get hint => switch (this) {
    OmniboxScope.tabs => 'Search open tabs',
    OmniboxScope.bookmarks => 'Search bookmarks',
    OmniboxScope.history => 'Search history',
    OmniboxScope.settings => 'Search settings',
  };

  String get icon => switch (this) {
    OmniboxScope.tabs => 'tabs',
    OmniboxScope.bookmarks => 'bookmark',
    OmniboxScope.history => 'history',
    OmniboxScope.settings => 'settings',
  };
}

/// A parsed omnibox command: a scope plus the free-text query after it.
class OmniboxCommand {
  const OmniboxCommand(this.scope, this.query);

  final OmniboxScope scope;

  /// Text after the scope token, trimmed (may be empty: bare `@tabs`).
  final String query;

  bool get isBare => query.isEmpty;
}

enum CommandEntryKind { action, tab, bookmark, history, setting, scopeHint }

/// One row in the palette / omnibox command results. Exactly one payload
/// field is meaningful per [kind]: [actionId], [tabId], [url],
/// [settingsQuery] or [completion].
class CommandEntry {
  const CommandEntry({
    required this.id,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.actionId,
    this.tabId,
    this.url,
    this.settingsQuery,
    this.completion,
    this.keywords = '',
    this.isCurrentTab = false,
  });

  final String id;
  final CommandEntryKind kind;
  final String title;
  final String subtitle;

  /// OxideIcon name.
  final String icon;
  final String? actionId;
  final String? tabId;
  final String? url;

  /// Prefilled Settings search text for a setting row.
  final String? settingsQuery;

  /// Text a scope hint writes back into the omnibox, e.g. `@tabs `.
  final String? completion;

  /// Extra match terms, never displayed.
  final String keywords;

  final bool isCurrentTab;

  String get _haystack =>
      '$title $subtitle $keywords ${url ?? ''}'.toLowerCase();
}

/// An open tab as the palette sees it (mapped from TabModel by callers).
class CommandTab {
  const CommandTab({
    required this.id,
    required this.title,
    required this.url,
    required this.displayHost,
    required this.kind,
    this.isActive = false,
    this.lastActiveAt,
  });

  final String id;
  final String title;
  final String url;
  final String displayHost;
  final CommandTabKind kind;
  final bool isActive;
  final DateTime? lastActiveAt;
}

/// What the palette may offer right now (current page state).
class CommandContext {
  const CommandContext({
    required this.kind,
    this.currentTabId,
    this.hasPage = false,
    this.isBookmarked = false,
    this.canFindInPage = false,
  });

  final CommandTabKind kind;
  final String? currentTabId;

  /// True when the current tab shows a real web page (not Home/new tab).
  final bool hasPage;
  final bool isBookmarked;
  final bool canFindInPage;
}

class CommandPalette {
  CommandPalette._();

  static const int omniboxMaxResults = 6;
  static const int paletteMaxResults = 30;

  // `@tabs`, `@tab`, `@bookmarks`, `@bookmark`, `@history`, `@settings`,
  // `@setting`, optionally followed by `:` or whitespace and a query.
  // `@tabsfoo` deliberately does not match (it stays an ordinary search),
  // and neither does a handle like `@someone`.
  static final RegExp _scopeRe = RegExp(
    r'^@(tabs?|bookmarks?|history|settings?)(?:\s*:\s*|\s+)?(.*)$',
    caseSensitive: false,
    dotAll: true,
  );

  /// Parses `@scope query`, or null when [input] is not a scoped command.
  static OmniboxCommand? parse(String input) {
    final t = input.trim();
    final m = _scopeRe.firstMatch(t);
    if (m == null) return null;
    // The regex's optional separator would also match `@tabsfoo` with the
    // query `foo`; require the character after the scope word (if any) to
    // be a separator, so glued-on text stays a search.
    final scopeWord = m.group(1)!;
    final rest = t.substring(1 + scopeWord.length);
    if (rest.isNotEmpty && !rest.startsWith(RegExp(r'[\s:]'))) return null;
    final scope = switch (scopeWord.toLowerCase()) {
      'tab' || 'tabs' => OmniboxScope.tabs,
      'bookmark' || 'bookmarks' => OmniboxScope.bookmarks,
      'history' => OmniboxScope.history,
      _ => OmniboxScope.settings,
    };
    return OmniboxCommand(scope, (m.group(2) ?? '').trim());
  }

  /// True for input the omnibox must treat as a command and never search:
  /// a scoped `@…` command, a partial scope (`@`, `@ta`), or `>…` actions.
  static bool isCommandInput(String input) {
    final t = input.trimLeft();
    if (t.startsWith('>')) return true;
    if (parse(t) != null) return true;
    return scopeHints(t).isNotEmpty;
  }

  /// Scope completions for a partial `@` prefix (`@`, `@t`, `@bo`…).
  /// Empty once a full scope (or a non-scope word) is typed.
  static List<CommandEntry> scopeHints(String input) {
    final t = input.trim();
    if (!t.startsWith('@') || t.contains(RegExp(r'\s'))) return const [];
    if (parse(t) != null) return const [];
    final prefix = t.substring(1).toLowerCase();
    return [
      for (final scope in OmniboxScope.values)
        if (scope.name.startsWith(prefix))
          CommandEntry(
            id: 'scope:${scope.name}',
            kind: CommandEntryKind.scopeHint,
            title: scope.token,
            subtitle: scope.hint,
            icon: scope.icon,
            completion: '${scope.token} ',
            keywords: scope.label,
          ),
    ];
  }

  /// The action query of a `>…` command, or null when [input] is not one.
  static String? actionQuery(String input) {
    final t = input.trimLeft();
    if (!t.startsWith('>')) return null;
    return t.substring(1).trim();
  }

  /// Why a scoped command has no rows in this context, for an honest empty
  /// state. Null when rows may exist (the query simply matched nothing).
  static String? scopeNotice(OmniboxScope scope, CommandTabKind kind) {
    if (kind.isPrivate &&
        (scope == OmniboxScope.bookmarks || scope == OmniboxScope.history)) {
      return '${scope.label} ${scope == OmniboxScope.history ? 'is' : 'are'} '
          'not shown in ${kind.label} tabs.';
    }
    return null;
  }

  /// Rows for one omnibox/palette input. [input] may be a scoped command,
  /// a partial `@` prefix, a `>` action query, or plain palette text
  /// (actions + tabs + bookmarks + history + settings, ranked together).
  /// [history]/[bookmarks] are DataStore rows (`{url, title, at?}`); pass
  /// empty lists when not loaded yet. They are ignored outside standard
  /// tabs regardless of what the caller passes.
  static List<CommandEntry> resultsFor(
    String input, {
    required CommandContext context,
    required List<CommandTab> tabs,
    List<Map<String, dynamic>> history = const [],
    List<Map<String, dynamic>> bookmarks = const [],
    int maxResults = paletteMaxResults,
  }) {
    final hints = scopeHints(input);
    if (hints.isNotEmpty) return hints.take(maxResults).toList();

    final scoped = parse(input);
    if (scoped != null) {
      return _rank(
        _scopedEntries(scoped.scope, context, tabs, history, bookmarks),
        scoped.query,
        maxResults,
      );
    }

    final actionsOnly = actionQuery(input);
    if (actionsOnly != null) {
      return _rank(actionEntries(context), actionsOnly, maxResults);
    }

    // Plain palette text: everything local, one ranked list.
    final query = input.trim();
    final all = <CommandEntry>[
      ...actionEntries(context),
      ..._tabEntries(context, tabs),
      if (!context.kind.isPrivate) ..._urlEntries(bookmarks, bookmark: true),
      if (!context.kind.isPrivate) ..._urlEntries(history, bookmark: false),
      ...settingEntries(),
    ];
    if (query.isEmpty) {
      // Bare palette: actions first (defined order), then recent tabs,
      // then settings. Bookmarks/history join once the user types, so the
      // opening list stays compact and predictable.
      final opening = <CommandEntry>[
        ...actionEntries(context),
        ..._tabEntries(context, tabs),
        ...settingEntries(),
      ];
      return opening.take(maxResults).toList();
    }
    return _rank(all, query, maxResults);
  }

  static List<CommandEntry> _scopedEntries(
    OmniboxScope scope,
    CommandContext context,
    List<CommandTab> tabs,
    List<Map<String, dynamic>> history,
    List<Map<String, dynamic>> bookmarks,
  ) => switch (scope) {
    OmniboxScope.tabs => _tabEntries(context, tabs),
    OmniboxScope.bookmarks =>
      context.kind.isPrivate
          ? const []
          : _urlEntries(bookmarks, bookmark: true),
    OmniboxScope.history =>
      context.kind.isPrivate ? const [] : _urlEntries(history, bookmark: false),
    OmniboxScope.settings => settingEntries(),
  };

  /// Same-kind tabs only (see the privacy rules at the top). Active tab
  /// first, then most recently used, then tab order.
  static List<CommandEntry> _tabEntries(
    CommandContext context,
    List<CommandTab> tabs,
  ) {
    final mine = [
      for (final t in tabs)
        if (t.kind == context.kind) t,
    ];
    final order = {for (var i = 0; i < mine.length; i++) mine[i].id: i};
    mine.sort((a, b) {
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      final at = a.lastActiveAt, bt = b.lastActiveAt;
      if (at != null && bt != null) {
        final byRecent = bt.compareTo(at);
        if (byRecent != 0) return byRecent;
      } else if (at != null || bt != null) {
        return at != null ? -1 : 1;
      }
      return order[a.id]!.compareTo(order[b.id]!);
    });
    return [
      for (final t in mine)
        CommandEntry(
          id: 'tab:${t.id}',
          kind: CommandEntryKind.tab,
          title: t.title.trim().isEmpty ? 'New Tab' : t.title.trim(),
          subtitle: t.isActive
              ? 'Current tab · ${_tabSubtitle(t)}'
              : _tabSubtitle(t),
          icon: switch (t.kind) {
            CommandTabKind.standard => 'tabs',
            CommandTabKind.privateTab => 'incognito_glasses',
            CommandTabKind.onion => 'onion_circuit',
          },
          tabId: t.id,
          url: t.url,
          keywords: '${t.kind.label} tab switch',
          isCurrentTab: t.isActive,
        ),
    ];
  }

  static String _tabSubtitle(CommandTab t) {
    if (t.url.isEmpty || t.url == 'oxide://newtab') return 'New Tab';
    return t.displayHost.isEmpty ? t.url : t.displayHost;
  }

  /// Bookmark/history rows. http(s) only, never `.onion`, deduped by URL
  /// keeping the newest visit (history) / first save (bookmarks).
  static List<CommandEntry> _urlEntries(
    List<Map<String, dynamic>> rows, {
    required bool bookmark,
  }) {
    final byUrl = <String, ({CommandEntry entry, int at})>{};
    for (final row in rows) {
      final url = row['url'];
      if (url is! String || url.isEmpty) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty ||
          // Trailing-dot onion spellings and embedded credentials are
          // refused, matching SyncEngine.isWebUrl.
          isOnionHost(uri.host) ||
          uri.userInfo.isNotEmpty ||
          url.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) {
        continue;
      }
      final title = row['title'] is String
          ? (row['title'] as String).trim()
          : '';
      final at = row['at'] is num ? (row['at'] as num).toInt() : 0;
      final existing = byUrl[url];
      if (existing != null && existing.at >= at) continue;
      byUrl[url] = (
        entry: CommandEntry(
          id: '${bookmark ? 'bookmark' : 'history'}:$url',
          kind: bookmark ? CommandEntryKind.bookmark : CommandEntryKind.history,
          title: title.isEmpty ? uri.host : title,
          subtitle: uri.host,
          icon: bookmark ? 'bookmark' : 'history',
          url: url,
        ),
        at: at,
      );
    }
    final entries = byUrl.values.toList()..sort((a, b) => b.at.compareTo(a.at));
    return [for (final e in entries) e.entry];
  }

  /// Browser actions the palette can run, filtered by [context] so a row
  /// is never offered when it cannot act (no Reload on Home, no bookmark
  /// toggle in a private tab, no History rows leaking into private UI).
  static List<CommandEntry> actionEntries(CommandContext context) {
    CommandEntry action(
      String id,
      String title,
      String subtitle,
      String icon, {
      String keywords = '',
    }) => CommandEntry(
      id: 'action:$id',
      kind: CommandEntryKind.action,
      title: title,
      subtitle: subtitle,
      icon: icon,
      actionId: id,
      keywords: keywords,
    );

    final standard = !context.kind.isPrivate;
    return [
      action(
        'new-tab',
        'New tab',
        'Open a standard tab',
        'plus',
        keywords: 'open create',
      ),
      action(
        'new-private-tab',
        'New private tab',
        'Open a private tab',
        'incognito_glasses',
        keywords: 'incognito open create',
      ),
      action(
        'new-tor-tab',
        'New Tor tab',
        'Open an onion tab over Tor',
        'onion_circuit',
        keywords: 'onion open create',
      ),
      action(
        'tab-grid',
        'Switch tab',
        'Open the tab grid',
        'tabs',
        keywords: '@tabs grid overview',
      ),
      if (context.hasPage)
        action(
          'reload',
          'Reload page',
          'Reload the current tab',
          'refresh',
          keywords: 'refresh',
        ),
      if (context.hasPage && context.canFindInPage)
        action(
          'find-in-page',
          'Find in page',
          'Search this page',
          'find',
          keywords: 'search text',
        ),
      if (context.hasPage && standard)
        action(
          'toggle-bookmark',
          context.isBookmarked ? 'Remove bookmark' : 'Bookmark this page',
          context.isBookmarked
              ? 'Remove the current page from bookmarks'
              : 'Save the current page to bookmarks',
          'bookmark',
          keywords: 'save star favourite favorite',
        ),
      if (standard)
        action(
          'history',
          'History',
          'Open browsing history',
          'history',
          keywords: '@history visited',
        ),
      if (standard)
        action(
          'bookmarks',
          'Bookmarks',
          'Open saved bookmarks',
          'bookmark',
          keywords: '@bookmarks saved',
        ),
      action(
        'downloads',
        'Downloads',
        'Open downloads',
        'download',
        keywords: 'files saved',
      ),
      action(
        'extensions',
        'Extensions',
        'Manage add-ons',
        'extensions',
        keywords: 'addons add-ons plugins',
      ),
      action(
        'settings',
        'Settings',
        'Open Oxide settings',
        'settings',
        keywords: '@settings preferences options',
      ),
      if (context.currentTabId != null)
        action(
          'close-tab',
          'Close current tab',
          'Close this tab',
          'close',
          keywords: 'dismiss remove',
        ),
    ];
  }

  /// Compact settings catalog for `@settings` and the palette. Each row
  /// opens Settings with its search prefilled, so the exact section/row is
  /// one tap away without duplicating the full generated settings index.
  /// [CommandEntry.settingsQuery] values are terms the Settings search
  /// itself matches (tile titles, keywords and index rows).
  static List<CommandEntry> settingEntries() {
    CommandEntry setting(
      String title,
      String section,
      String icon, {
      String? query,
      String keywords = '',
    }) => CommandEntry(
      id: 'setting:$title',
      kind: CommandEntryKind.setting,
      title: title,
      subtitle: section,
      icon: icon,
      settingsQuery: query ?? title,
      keywords: keywords,
    );

    return [
      setting(
        'Search engine',
        'Settings · Basics',
        'search',
        keywords: 'duckduckgo suggestions bangs default',
      ),
      setting(
        'Suggestions from History & Bookmarks',
        'Settings · Search engine',
        'history',
        keywords: 'local suggestions omnibox',
      ),
      setting(
        'Passwords & Autofill',
        'Settings · Basics',
        'key',
        keywords: 'saved passwords passkeys biometric',
      ),
      setting(
        'Appearance & Themes',
        'Settings · Basics',
        'palette',
        keywords: 'dark oled accent address bar dock animation',
      ),
      setting(
        'Tabs & Navigation',
        'Settings · Basics',
        'tabs',
        keywords: 'grid swipe gestures new tab',
      ),
      setting(
        'Oxide Shields',
        'Settings · Privacy',
        'oxide_shield',
        keywords: 'tracker blocking filter lists cookies',
      ),
      setting(
        'Force Update All Lists',
        'Settings · Oxide Shields',
        'oxide_shield',
        keywords: 'filter lists update easylist',
      ),
      setting(
        'Privacy & Security',
        'Settings · Privacy',
        'shield_lock',
        keywords: 'https dns tor webrtc clear data',
      ),
      setting(
        'Clear Browsing Data',
        'Settings · Privacy & Security',
        'trash',
        keywords: 'wipe history cookies cache',
      ),
      setting(
        'Use encrypted DNS (DNS over HTTPS)',
        'Settings · Privacy & Security',
        'lock',
        query: 'encrypted DNS',
        keywords: 'doh dns provider cloudflare quad9',
      ),
      setting(
        'Tor Bridge Configuration',
        'Settings · Privacy & Security',
        'onion_circuit',
        keywords: 'bridges tor onion circumvention',
      ),
      setting(
        'Identity Shield',
        'Settings · Privacy',
        'fingerprint_off',
        keywords: 'canvas webgl timezone noise',
      ),
      setting(
        'Burn Session on Exit',
        'Settings · Privacy',
        'burn_flame',
        keywords: 'wipe exit auto clear burn flame fire centre button history range days',
      ),
      setting(
        'Site settings',
        'Settings · Privacy',
        'tune',
        keywords: 'permissions camera microphone location javascript',
      ),
      setting(
        'Extensions & Add-ons',
        'Settings · Advanced',
        'extensions',
        keywords: 'ublock userscripts manage',
      ),
      setting(
        'Containers',
        'Settings · Advanced',
        'tabs',
        keywords: 'isolate accounts logins',
      ),
      setting(
        'Downloads',
        'Settings · Advanced',
        'download',
        keywords: 'location ask before saving',
      ),
      setting(
        'Data & Transfer',
        'Settings · Advanced',
        'sync',
        keywords: 'import backup restore sync export',
      ),
      setting(
        'Accessibility',
        'Settings · Advanced',
        'a11y',
        keywords: 'zoom reader text size motion contrast',
      ),
      setting(
        'About Oxide Browser',
        'Settings · About',
        'info',
        keywords: 'version licenses default browser',
      ),
    ];
  }

  /// Token-AND substring ranking: every query token must appear somewhere
  /// in title/subtitle/keywords/URL. Title prefix > title > keyword >
  /// subtitle/URL; ties keep the caller's order (recency, defined order).
  static List<CommandEntry> _rank(
    List<CommandEntry> entries,
    String query,
    int maxResults,
  ) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return entries.take(maxResults).toList();
    final tokens = q.split(RegExp(r'\s+'));
    final scored = <({CommandEntry e, int score, int order})>[];
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final title = e.title.toLowerCase();
      final haystack = e._haystack;
      if (!tokens.every(haystack.contains)) continue;
      var score = 0;
      if (title.startsWith(q)) score += 100;
      if (title.contains(q)) score += 60;
      for (final token in tokens) {
        if (title.startsWith(token)) score += 25;
        if (title.contains(token)) score += 15;
        if (e.keywords.toLowerCase().contains(token)) score += 8;
        if (e.subtitle.toLowerCase().contains(token)) score += 4;
      }
      // Actions/settings are the palette's point; a same-named history row
      // should not bury them.
      score += switch (e.kind) {
        CommandEntryKind.action => 12,
        CommandEntryKind.setting => 10,
        CommandEntryKind.tab => 8,
        CommandEntryKind.bookmark => 6,
        CommandEntryKind.history => 0,
        CommandEntryKind.scopeHint => 0,
      };
      scored.add((e: e, score: score, order: i));
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.order.compareTo(b.order);
    });
    return [for (final s in scored.take(maxResults)) s.e];
  }
}
