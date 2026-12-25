import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../models/tab_model.dart';
import '../screens/downloads_screen.dart';
import '../screens/extensions_screen.dart';
import '../screens/history_screen.dart';
import '../services/command_palette.dart';
import '../services/data_store.dart';
import '../state/browser_provider.dart';
import '../state/webview_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_route.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';

/// How the palette reaches the surface that opened it. The sheet itself
/// runs tab/settings/download actions through the providers; only the
/// things that belong to the host screen come through here.
class CommandPaletteHost {
  const CommandPaletteHost({
    required this.kind,
    required this.currentTabId,
    required this.hasPage,
    required this.isBookmarked,
    required this.onOpenUrl,
    required this.onOpenSettings,
    required this.onOpenTabGrid,
    this.onFindInPage,
  });

  final CommandTabKind kind;
  final String? currentTabId;
  final bool hasPage;
  final bool isBookmarked;

  /// Opens a bookmark/history URL in the host's tab (address-bar submit on
  /// a page, Home open on Home), so engine/container routing still applies.
  final ValueChanged<String> onOpenUrl;

  /// Opens Settings, prefilled with [query] when given. Hosts route this
  /// through the shell's private-lock guard where one applies.
  final ValueChanged<String?> onOpenSettings;
  final VoidCallback onOpenTabGrid;

  /// Browser screen only; null on Home (no page to search).
  final VoidCallback? onFindInPage;

  CommandContext get context => CommandContext(
    kind: kind,
    currentTabId: currentTabId,
    hasPage: hasPage,
    isBookmarked: isBookmarked,
    canFindInPage: onFindInPage != null,
  );
}

CommandTabKind commandKindOf(TabKind kind) => switch (kind) {
  TabKind.standard => CommandTabKind.standard,
  TabKind.privateTab => CommandTabKind.privateTab,
  TabKind.onion => CommandTabKind.onion,
};

List<CommandTab> commandTabsOf(BrowserState browser) => [
  // Search-open-tabs sees the active Space's standard tabs only;
  // private/onion tabs are listed as before.
  for (final t in browser.tabs)
    if (t.kind != TabKind.standard ||
        browser.activeSpaceId == null ||
        t.spaceId == browser.activeSpaceId)
      CommandTab(
        id: t.id,
        title: t.title,
        url: t.url,
        displayHost: t.displayHost,
        kind: commandKindOf(t.kind),
        isActive:
            t.id == browser.activeTabIdFor(t.kind) &&
            t.kind == browser.tabSwitcherMode,
        lastActiveAt: t.lastActiveAt,
      ),
];

/// Runs one palette/omnibox entry. Returns false only for a scope hint,
/// whose completion text the caller writes into its own text field.
/// [context] must be a host context that outlives any sheet being closed.
bool activateCommandEntry(
  BuildContext context,
  WidgetRef ref,
  CommandEntry entry,
  CommandPaletteHost host,
) {
  final notifier = ref.read(browserProvider.notifier);
  void push(Widget page) {
    Navigator.of(context).push(OxidePageRoute<void>(builder: (_) => page));
  }

  switch (entry.kind) {
    case CommandEntryKind.scopeHint:
      return false;
    case CommandEntryKind.tab:
      if (entry.tabId != null) notifier.selectTab(entry.tabId!);
    case CommandEntryKind.bookmark:
    case CommandEntryKind.history:
      if (entry.url != null) host.onOpenUrl(entry.url!);
    case CommandEntryKind.setting:
      host.onOpenSettings(entry.settingsQuery);
    case CommandEntryKind.action:
      switch (entry.actionId) {
        case 'new-tab':
          notifier.createTab(kind: TabKind.standard);
        case 'new-private-tab':
          notifier.createTab(kind: TabKind.privateTab);
        case 'new-tor-tab':
          notifier.createTab(kind: TabKind.onion);
        case 'tab-grid':
          host.onOpenTabGrid();
        case 'reload':
          if (host.currentTabId != null) {
            ref.read(webViewManagerProvider).reload(host.currentTabId!);
          }
        case 'find-in-page':
          host.onFindInPage?.call();
        case 'toggle-bookmark':
          if (host.currentTabId != null) {
            notifier.toggleBookmark(host.currentTabId!);
          }
        case 'history':
          push(const HistoryBookmarksScreen());
        case 'bookmarks':
          push(const HistoryBookmarksScreen(initialTab: 1));
        case 'downloads':
          push(const DownloadsScreen());
        case 'extensions':
          push(const ExtensionsScreen());
        case 'settings':
          host.onOpenSettings(null);
        case 'close-tab':
          if (host.currentTabId != null) {
            notifier.closeTab(host.currentTabId!);
          }
      }
  }
  return true;
}

/// Opens the command palette as a compact OLED/ember sheet. [initialQuery]
/// may be plain text, a `>` action query, or a scoped `@tabs …` command.
Future<void> showCommandPalette(
  BuildContext context, {
  required CommandPaletteHost host,
  String initialQuery = '',
}) {
  HapticFeedback.selectionClick();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) =>
        _CommandPaletteSheet(host: host, initialQuery: initialQuery),
  );
}

class _CommandPaletteSheet extends ConsumerStatefulWidget {
  const _CommandPaletteSheet({required this.host, required this.initialQuery});

  final CommandPaletteHost host;
  final String initialQuery;

  @override
  ConsumerState<_CommandPaletteSheet> createState() =>
      _CommandPaletteSheetState();
}

class _CommandPaletteSheetState extends ConsumerState<_CommandPaletteSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialQuery,
  );
  final FocusNode _focus = FocusNode();
  List<Map<String, dynamic>> _history = const [];
  List<Map<String, dynamic>> _bookmarks = const [];
  bool _loaded = false;
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
    // Standard tabs only: private/onion palettes never even read the
    // standard history/bookmarks stores.
    if (!widget.host.kind.isPrivate) {
      Future.wait([DataStore.history(), DataStore.bookmarks()]).then((r) {
        if (!mounted) return;
        setState(() {
          _history = r[0];
          _bookmarks = r[1];
          _loaded = true;
        });
      });
    } else {
      _loaded = true;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<CommandEntry> _results(BrowserState browser) =>
      CommandPalette.resultsFor(
        _controller.text,
        context: widget.host.context,
        tabs: commandTabsOf(browser),
        history: _history,
        bookmarks: _bookmarks,
      );

  void _activate(CommandEntry entry) {
    HapticFeedback.selectionClick();
    if (entry.kind == CommandEntryKind.scopeHint) {
      _controller.value = TextEditingValue(
        text: entry.completion ?? '',
        selection: TextSelection.collapsed(
          offset: (entry.completion ?? '').length,
        ),
      );
      setState(() => _selected = 0);
      _focus.requestFocus();
      return;
    }
    // Capture the host navigator before popping: actions push pages and
    // switch tabs from the surface underneath the sheet.
    final hostContext = Navigator.of(context).context;
    Navigator.of(context).pop();
    activateCommandEntry(hostContext, ref, entry, widget.host);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event, int count) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown && count > 0) {
      setState(() => _selected = (_selected + 1) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && count > 0) {
      setState(() => _selected = (_selected - 1 + count) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String? _emptyText() {
    final scoped = CommandPalette.parse(_controller.text);
    if (scoped != null) {
      final notice = CommandPalette.scopeNotice(scoped.scope, widget.host.kind);
      if (notice != null) {
        return scoped.scope == OmniboxScope.history
            ? 'History is not shown in {0} tabs.'.trf([
                widget.host.kind.label.tr,
              ])
            : 'Bookmarks are not shown in {0} tabs.'.trf([
                widget.host.kind.label.tr,
              ]);
      }
      if (!_loaded &&
          (scoped.scope == OmniboxScope.bookmarks ||
              scoped.scope == OmniboxScope.history)) {
        return 'Loading…'.tr;
      }
      if (scoped.isBare) {
        return switch (scoped.scope) {
          OmniboxScope.tabs => 'No tabs yet.'.tr,
          OmniboxScope.bookmarks => 'No bookmarks yet.'.tr,
          OmniboxScope.history => 'No history yet.'.tr,
          OmniboxScope.settings => 'No settings yet.'.tr,
        };
      }
      return switch (scoped.scope) {
        OmniboxScope.tabs => 'No tabs match “{0}”.'.trf([scoped.query]),
        OmniboxScope.bookmarks => 'No bookmarks match “{0}”.'.trf([
          scoped.query,
        ]),
        OmniboxScope.history => 'No history match “{0}”.'.trf([scoped.query]),
        OmniboxScope.settings => 'No settings match “{0}”.'.trf([scoped.query]),
      };
    }
    return 'No commands match “{0}”.'.trf([_controller.text.trim()]);
  }

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(browserProvider);
    final results = _results(browser);
    final selected = results.isEmpty
        ? -1
        : _selected.clamp(0, results.length - 1);
    final media = MediaQuery.of(context);
    final maxHeight = (media.size.height - media.viewInsets.bottom) * 0.72;

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: OxideGlassSheet(
          overWeb: widget.host.hasPage,
          solid: widget.host.kind != CommandTabKind.standard,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Row(
                  children: [
                    OxideIcon(
                      'wand',
                      size: 18,
                      color: OxideColors.accentPrimary,
                    ),
                    const SizedBox(width: 8),
                    Text('Commands'.tr, style: OxideTypography.settingTitle),
                    const Spacer(),
                    Text(
                      'On-device only'.tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 11,
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Focus(
                  onKeyEvent: (node, event) =>
                      _onKey(node, event, results.length),
                  child: TextField(
                    controller: _controller,
                    focusNode: _focus,
                    autofocus: true,
                    style: TextStyle(
                      color: OxideColors.textPrimary,
                      fontFamily: OxideTypography.ui,
                      fontSize: 15,
                    ),
                    decoration: InputDecoration(
                      hintText:
                          ('Type a command, or @tabs @bookmarks '
                                  '@history @settings')
                              .tr,
                      hintStyle: TextStyle(color: OxideColors.textMuted),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(12),
                        child: OxideIcon(
                          'search',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                      ),
                      filled: true,
                      fillColor: OxideColors.surfaceCard,
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: OxideColors.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: OxideColors.accentPrimary,
                        ),
                      ),
                    ),
                    textInputAction: TextInputAction.go,
                    onChanged: (_) => setState(() => _selected = 0),
                    onSubmitted: (_) {
                      if (results.isNotEmpty) {
                        _activate(results[selected < 0 ? 0 : selected]);
                      }
                    },
                  ),
                ),
              ),
              Flexible(
                child: results.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                        child: Text(
                          _emptyText() ?? '',
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 13,
                            color: OxideColors.textMuted,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                        itemCount: results.length,
                        itemBuilder: (context, i) => CommandEntryRow(
                          entry: results[i],
                          selected: i == selected,
                          onTap: () => _activate(results[i]),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One compact command row, shared by the palette sheet and the inline
/// omnibox/Home command results.
class CommandEntryRow extends StatelessWidget {
  const CommandEntryRow({
    super.key,
    required this.entry,
    required this.onTap,
    this.selected = false,
  });

  final CommandEntry entry;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    // Action/setting/scope-hint rows are Oxide's own English; tab,
    // bookmark and history rows carry the user's titles and hosts and
    // are shown as-is (only the generated 'New Tab'/'Current tab'
    // wording on tab rows is translated).
    final uiText =
        entry.kind == CommandEntryKind.action ||
        entry.kind == CommandEntryKind.setting;
    final title = uiText
        ? entry.title.tr
        : entry.kind == CommandEntryKind.tab && entry.title == 'New Tab'
        ? 'New Tab'.tr
        : entry.title;
    final subtitle = uiText || entry.kind == CommandEntryKind.scopeHint
        ? entry.subtitle.tr
        : entry.kind == CommandEntryKind.tab &&
              entry.subtitle.startsWith('Current tab · ')
        ? 'Current tab · {0}'.trf([
            entry.subtitle.substring('Current tab · '.length) == 'New Tab'
                ? 'New Tab'.tr
                : entry.subtitle.substring('Current tab · '.length),
          ])
        : entry.kind == CommandEntryKind.tab && entry.subtitle == 'New Tab'
        ? 'New Tab'.tr
        : entry.subtitle;
    return Semantics(
      button: true,
      label: '$title, $subtitle',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? OxideColors.accentTint : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: selected
                ? Border(
                    left: BorderSide(
                      color: OxideColors.accentPrimary,
                      width: 2,
                    ),
                  )
                : null,
          ),
          child: Row(
            children: [
              OxideIcon(
                entry.icon,
                color: selected
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 14,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 11,
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (entry.isCurrentTab)
                Text(
                  'Current'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.accentPrimary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Inline command results for the omnibox / Home search prompt, with an
/// honest empty/privacy notice instead of a silent blank.
class CommandEntryRows extends StatelessWidget {
  const CommandEntryRows({
    super.key,
    required this.entries,
    required this.onTap,
    this.notice,
  });

  final List<CommandEntry> entries;
  final ValueChanged<CommandEntry> onTap;

  /// Shown when [entries] is empty (privacy block, no match, loading).
  final String? notice;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      if (notice == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Text(
          notice!.tr,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 12,
            color: OxideColors.textMuted,
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final e in entries)
          CommandEntryRow(entry: e, onTap: () => onTap(e)),
      ],
    );
  }
}

/// Compact discoverability row for the expanded omnibox / Home prompt:
/// opens the palette, or inserts a scope prefix to type after.
/// Bookmarks/history chips are hidden outside standard tabs.
class CommandScopeChips extends StatelessWidget {
  const CommandScopeChips({
    super.key,
    required this.kind,
    required this.onOpenPalette,
    required this.onScope,
  });

  final CommandTabKind kind;
  final VoidCallback onOpenPalette;
  final ValueChanged<OmniboxScope> onScope;

  @override
  Widget build(BuildContext context) {
    Widget chip(
      String label,
      String icon,
      VoidCallback onTap, {
      bool primary = false,
    }) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        button: true,
        label: primary ? 'Open command palette'.tr : 'Search {0}'.trf([label]),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Container(
              height: 44,
              padding: const EdgeInsets.fromLTRB(7, 5, 13, 5),
              decoration: primary
                  ? OxideGlass.decoration(context, radius: 999, active: true)
                  : BoxDecoration(
                      color: OxideColors.surfaceCard,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: OxideColors.borderSubtle),
                    ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: OxideColors.accentPrimary.withValues(
                        alpha: primary ? 0.22 : 0.12,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: OxideIcon(
                      icon,
                      size: 15,
                      color: OxideColors.accentPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12.5,
                      fontWeight: primary ? FontWeight.w700 : FontWeight.w600,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('Commands', 'wand', onOpenPalette, primary: true),
          chip('@tabs', 'tabs', () => onScope(OmniboxScope.tabs)),
          if (!kind.isPrivate) ...[
            chip(
              '@bookmarks',
              'bookmark',
              () => onScope(OmniboxScope.bookmarks),
            ),
            chip('@history', 'history', () => onScope(OmniboxScope.history)),
          ],
          chip('@settings', 'settings', () => onScope(OmniboxScope.settings)),
        ],
      ),
    );
  }
}
