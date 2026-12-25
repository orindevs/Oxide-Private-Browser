import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../models/batch_b_models.dart';
import '../models/reading_item.dart';
import 'batch_b_screens.dart';
import '../models/tab_model.dart';
import '../services/bookmark_io.dart';
import '../services/data_store.dart';
import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';
import '../widgets/site_icon.dart';
import 'reader_view.dart';
import '../theme/oxide_route.dart';

/// Local history and bookmarks. Both live only on this device.
/// Opening an entry creates a new tab. History is not recorded for private or burn tabs.
class HistoryBookmarksScreen extends ConsumerStatefulWidget {
  const HistoryBookmarksScreen({super.key, this.initialTab = 0});
  final int initialTab; // 0 = History, 1 = Bookmarks, 2 = Reading, 3 = Archives

  @override
  ConsumerState<HistoryBookmarksScreen> createState() =>
      _HistoryBookmarksScreenState();
}

class _HistoryBookmarksScreenState
    extends ConsumerState<HistoryBookmarksScreen> {
  late int _tab = widget.initialTab;
  List<Map<String, dynamic>> _history = const [];
  List<Map<String, dynamic>> _bookmarks = const [];
  List<ReadingItem> _reading = const [];
  List<PageArchive> _archives = const [];
  final _search = TextEditingController();

  /// Bookmark filters (folders, tags). null = all; '' = Unsorted folder.
  String? _folderFilter;
  String? _tagFilter;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final h = await DataStore.history();
    final b = await DataStore.bookmarks();
    final r = await DataStore.readingList();
    final a = await DataStore.pageArchives();
    if (!mounted) return;
    setState(() {
      // Onion addresses are never history/bookmarks: a stored row
      // naming one (older/hostile store) is not shown here.
      _history = [
        for (final e in h)
          if (!isOnionAddress('${e['url'] ?? ''}')) e,
      ];
      _bookmarks = [
        for (final e in b)
          if (!isOnionAddress('${e['url'] ?? ''}')) e,
      ];
      _reading = r;
      _archives = a;
    });
  }

  /// Stored `at` may be a string (older/synced rows); a hard cast to
  /// num crashed the screen and blocked removal. Coerce like DataStore does.
  static int _atOf(Map<String, dynamic> e) {
    final v = e['at'];
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.toInt() ?? 0;
    return 0;
  }

  String _ago(int ms) {
    final d = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(ms),
    );
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  void _open(String url) {
    if (_tab == 2) {
      DataStore.markReadingItemRead(url);
    }
    // Open in the kind/container the user is currently in. Defaulting to a standard
    // tab recorded the visit in history, persisted cookies/storage in the standard profile,
    // and (from an onion tab) went over the direct connection. The active tab is the
    // originating tab (this screen is pushed over it); with no active tab, fall back to the
    // current switcher mode, and to standard only when there are no tabs at all.
    final state = ref.read(browserProvider);
    final active = state.activeTab;
    var kind =
        active?.kind ??
        (state.tabs.isEmpty ? TabKind.standard : state.tabSwitcherMode);
    // An onion address only ever opens in a Tor tab, never direct
    // in the standard/private tab the user happens to be in.
    if (isOnionAddress(url)) kind = TabKind.onion;
    ref
        .read(browserProvider.notifier)
        .createTab(
          kind: kind,
          url: url,
          containerSlot: kind == TabKind.standard
              ? active?.containerSlot
              : null,
        );
    Navigator.of(context).pop();
  }

  /// Reading tab tap: an item with a stored article opens offline in
  /// Reader (no page load, works with no connection); without one it
  /// opens the live page as before. Long-press always opens the live
  /// page, as does the offline view's open-original button.
  void _openReading(ReadingItem item) {
    final article = item.articleJson == null
        ? null
        : ReaderArticle.fromJson(item.articleJson!);
    if (article == null) {
      _open(item.url);
      return;
    }
    DataStore.markReadingItemRead(item.url).then((_) => _reload());
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (ctx) => OfflineReaderScreen(
          article: article,
          fallbackTitle: item.title,
          fallbackHost: item.host,
          onOpenOriginal: () {
            Navigator.of(ctx).pop();
            _open(item.url);
          },
        ),
      ),
    );
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text('Clear history?'.tr, style: OxideTypography.screenHeader),
        content: Text(
          'All local history entries will be removed. Bookmarks stay.'.tr,
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Clear'.tr,
              style: TextStyle(
                color: OxideColors.statusBurn,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final cleared = await DataStore.clearHistory();
    await _reload();
    if (mounted && !cleared) {
      OxideToast.show(
        context,
        'Could not clear history. It may still be stored.',
      );
    }
  }

  Future<void> _removeBookmark(String url) async {
    final removed = await DataStore.removeBookmark(url);
    await _reload();
    if (context.mounted && !removed) {
      OxideToast.show(context, 'Could not remove that bookmark.');
    }
  }

  Widget _segment(String label, int index) {
    final active = _tab == index;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _tab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? OxideColors.accentTint : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: active
                  ? OxideColors.accentPrimary
                  : OxideColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _row({
    required String title,
    required String url,
    required int at,
    required VoidCallback onRemove,
    String removeLabel = 'Remove',
    String? meta,
    VoidCallback? onLongPress,
    VoidCallback? onTap,
  }) {
    final host = Uri.tryParse(url)?.host ?? '';
    final label = (title.isEmpty ? url : title).trim();
    return InkWell(
      onTap: onTap ?? () => _open(url),
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            // The site's own icon when saved, otherwise the first letter of the title.
            SiteIcon(
              host: host,
              size: 20,
              fetchMissing: true,
              fallback: SizedBox(
                width: 20,
                height: 20,
                child: Center(
                  child: Text(
                    label.isEmpty ? '?' : label.characters.first.toUpperCase(),
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title.isEmpty ? url : title,
                    style: OxideTypography.settingTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    url,
                    style: TextStyle(
                      color: OxideColors.textMuted,
                      fontSize: 11,
                      fontFamily: OxideTypography.ui,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta == null || meta.isEmpty
                        ? _ago(at)
                        : '${_ago(at)} · $meta',
                    style: OxideTypography.settingSubtitle,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: removeLabel,
              onPressed: onRemove,
              icon: OxideIcon('close', size: 18, color: OxideColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label, bool active, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(
      label: Text(label.tr),
      selected: active,
      onSelected: (_) => onTap(),
    ),
  );

  /// Folder and tag filters, built from the bookmarks that exist.
  Widget _filterChips() {
    final folders = _bookmarks.map((e) => '${e['folder'] ?? ''}').toSet();
    final namedFolders = folders.where((f) => f.isNotEmpty).toList()..sort();
    final tags = <String>{
      for (final e in _bookmarks)
        ...((e['tags'] as List?) ?? const []).map((t) => '$t'),
    }.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _chip(
                'All folders'.tr,
                _folderFilter == null,
                () => setState(() => _folderFilter = null),
              ),
              if (folders.contains(''))
                _chip(
                  'Unsorted'.tr,
                  _folderFilter == '',
                  () => setState(
                    () => _folderFilter = _folderFilter == '' ? null : '',
                  ),
                ),
              for (final f in namedFolders)
                _chip(
                  f,
                  _folderFilter == f,
                  () => setState(
                    () => _folderFilter = _folderFilter == f ? null : f,
                  ),
                ),
            ],
          ),
        ),
        if (tags.isNotEmpty) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final t in tags)
                  _chip(
                    '#$t',
                    _tagFilter == t,
                    () =>
                        setState(() => _tagFilter = _tagFilter == t ? null : t),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _editBookmark(Map<String, dynamic> e) async {
    final url = '${e['url']}';
    final folderCtrl = TextEditingController(text: '${e['folder'] ?? ''}');
    final tagCtrl = TextEditingController(
      text: ((e['tags'] as List?) ?? const []).join(', '),
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text('Edit bookmark'.tr, style: OxideTypography.screenHeader),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: folderCtrl,
              style: TextStyle(color: OxideColors.textPrimary),
              decoration: InputDecoration(
                labelText: 'Folder (empty = Unsorted)'.tr,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: tagCtrl,
              style: TextStyle(color: OxideColors.textPrimary),
              decoration: InputDecoration(
                labelText: 'Tags, comma separated'.tr,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Save'.tr,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (saved == true) {
      final updated = await DataStore.updateBookmarkMeta(
        url,
        folder: folderCtrl.text,
        tags: BookmarkIo.normaliseTags(tagCtrl.text.split(',')),
      );
      await _reload();
      if (mounted && !updated) {
        OxideToast.show(context, 'Could not save that bookmark change.');
      }
    }
    folderCtrl.dispose();
    tagCtrl.dispose();
  }

  Future<void> _exportBookmarks({required bool html}) async {
    // Onion rows are never bookmarks and never export.
    final items = [
      for (final e in await DataStore.bookmarks())
        if (!isOnionAddress('${e['url'] ?? ''}')) e,
    ];
    if (items.isEmpty) {
      if (mounted) OxideToast.show(context, 'No bookmarks to export yet.');
      return;
    }
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final pick = await PlatformService.instance.pickDestination(
      'create',
      suggestedName: html
          ? 'oxide-bookmarks-$stamp.html'
          : 'oxide-bookmarks-$stamp.json',
      mimeType: html ? 'text/html' : 'application/json',
    );
    if (pick['ok'] != true || pick['uri'] is! String) return;
    final text = html
        ? BookmarkIo.exportHtml(items)
        : BookmarkIo.exportJson(items);
    final res = await PlatformService.instance.writeTextToUri(
      pick['uri'] as String,
      text,
    );
    if (!mounted) return;
    OxideToast.show(
      context,
      res['ok'] == true
          ? 'Exported ${items.length} bookmarks.'
          : 'Export failed. Try another location.',
    );
  }

  Future<void> _importBookmarks() async {
    final pick = await PlatformService.instance.pickDestination('open');
    if (pick['ok'] != true || pick['uri'] is! String) return;
    final read = await PlatformService.instance.readTextFromUri(
      pick['uri'] as String,
    );
    if (!mounted) return;
    if (read['ok'] != true || read['text'] is! String) {
      OxideToast.show(
        context,
        read['reason'] == 'too_large'
            ? 'That file is larger than 5 MB.'
            : 'Could not read that file.',
      );
      return;
    }
    final parsed = BookmarkIo.parse(read['text'] as String);
    if (parsed.isEmpty) {
      OxideToast.show(context, 'No web bookmarks found in that file.');
      return;
    }
    final added = await DataStore.mergeBookmarks(parsed);
    await _reload();
    if (!mounted) return;
    if (added > 0) {
      OxideToast.show(context, 'Imported $added bookmarks.');
    } else {
      // 0 also means the write did not persist. Only claim
      // "already saved" when every parsed URL really is in the store now.
      final stored = _bookmarks.map((e) => '${e['url']}').toSet();
      final allPresent = parsed.every((b) => stored.contains('${b['url']}'));
      OxideToast.show(
        context,
        allPresent
            ? 'All ${parsed.length} bookmarks were already saved.'
            : 'Import failed. The bookmarks could not be saved.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    bool match(Map<String, dynamic> e) =>
        q.isEmpty ||
        '${e['title']}'.toLowerCase().contains(q) ||
        '${e['url']}'.toLowerCase().contains(q);
    bool bookmarkMatch(Map<String, dynamic> e) {
      if (!match(e)) {
        final tags = ((e['tags'] as List?) ?? const []).map((t) => '$t');
        if (!(q.isNotEmpty &&
            (tags.any((t) => t.contains(q)) ||
                '${e['folder'] ?? ''}'.toLowerCase().contains(q)))) {
          return false;
        }
      }
      if (_folderFilter != null && '${e['folder'] ?? ''}' != _folderFilter) {
        return false;
      }
      if (_tagFilter != null &&
          !((e['tags'] as List?) ?? const []).contains(_tagFilter)) {
        return false;
      }
      return true;
    }

    final list = _tab == 0
        ? _history.where(match).toList()
        : _tab == 1
        ? _bookmarks.where(bookmarkMatch).toList()
        : _tab == 2
        ? [
            for (final item in _reading)
              if (match(item.toJson())) item.toJson(),
          ]
        : [
            for (final item in _archives)
              if (item.matches(q))
                {
                  'id': item.id,
                  'url': item.url,
                  'title': item.title,
                  'at': item.savedAt,
                },
          ];

    final rows = <Widget>[];
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      if (i > 0) rows.add(const DividerLine());
      final url = '${e['url']}';
      final folder = '${e['folder'] ?? ''}';
      final tags = ((e['tags'] as List?) ?? const [])
          .map((t) => '#$t')
          .join(' ');
      final readingItem = _tab == 2
          ? _reading.where((r) => r.url == url).firstOrNull
          : null;
      // Cheap shape check only; _openReading does the real parse and
      // falls back to the live page if the stored copy is corrupt.
      final storedArticle = readingItem?.articleJson;
      final hasOffline =
          storedArticle != null && storedArticle.contains('"blocks"');
      final archiveItem = _tab == 3
          ? _archives.where((a) => a.id == '${e['id']}').firstOrNull
          : null;
      final metaParts = [
        if (_tab == 1 && folder.isNotEmpty) folder,
        if (_tab == 1 && tags.isNotEmpty) tags,
        if (_tab == 2) e['readAt'] == null ? 'Unread' : 'Read',
        if (hasOffline) 'Offline',
        if (_tab == 3) 'Saved page',
      ];
      rows.add(
        _row(
          title: '${e['title'] ?? ''}',
          url: url,
          at: _atOf(e),
          meta: metaParts.join(' · '),
          onTap: archiveItem != null
              ? () async {
                  await Navigator.of(context).push(
                    OxidePageRoute(
                      builder: (_) =>
                          PageArchiveDetailScreen(archive: archiveItem),
                    ),
                  );
                  await _reload();
                }
              : readingItem == null
              ? null
              : () => _openReading(readingItem),
          onLongPress: _tab == 1
              ? () => _editBookmark(e)
              : readingItem == null
              ? null
              : () => _open(url),
          removeLabel: _tab == 0
              ? 'Remove from history'
              : _tab == 1
              ? 'Remove bookmark'
              : _tab == 3
              ? 'Delete archive'
              : 'Remove from Reading List',
          onRemove: () async {
            if (_tab == 0) {
              final removed = await DataStore.removeHistoryEntry(
                url: url,
                at: _atOf(e),
              );
              await _reload();
              if (mounted && !removed) {
                OxideToast.show(
                  context,
                  'Could not remove that history entry.',
                );
              }
            } else if (_tab == 1) {
              await _removeBookmark(url);
            } else if (_tab == 3) {
              final removed = await DataStore.removePageArchive('${e['id']}');
              await _reload();
              if (mounted && !removed) {
                OxideToast.show(context, 'Could not delete that archive.');
              }
            } else {
              final removed = await DataStore.removeReadingItem(url);
              await _reload();
              if (mounted && !removed) {
                OxideToast.show(context, 'Could not remove that item.');
              }
            }
          },
        ),
      );
    }

    return SubScreen(
      title: 'History & Bookmarks'.tr,
      subtitle: 'Stored only on this device.'.tr,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: OxideColors.borderSubtle),
          ),
          child: Row(
            children: [
              _segment('History'.tr, 0),
              _segment('Bookmarks'.tr, 1),
              _segment('Reading'.tr, 2),
              _segment('Archives'.tr, 3),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: OxideColors.borderSubtle),
          ),
          child: Row(
            children: [
              OxideIcon('search', size: 18, color: OxideColors.textMuted),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(
                    color: OxideColors.textPrimary,
                    fontSize: 14,
                    fontFamily: OxideTypography.ui,
                  ),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: 'Search'.tr,
                    hintStyle: TextStyle(color: OxideColors.textMuted),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_tab == 1 && _bookmarks.isNotEmpty) ...[
          _filterChips(),
          const SizedBox(height: 12),
        ],
        if (rows.isEmpty)
          CardBlock(
            children: [
              if (_search.text.trim().isNotEmpty)
                OxideEmptyState(
                  compact: true,
                  icon: 'search',
                  title: 'No matches for your search.'.tr,
                  message:
                      ('Try a different search, or clear it to see '
                              'everything saved here.')
                          .tr,
                  actionLabel: 'Clear search'.tr,
                  onAction: () => setState(_search.clear),
                )
              else
                OxideEmptyState(
                  compact: true,
                  icon: _tab == 0
                      ? 'history'
                      : _tab == 1
                      ? 'bookmark'
                      : _tab == 3
                      ? 'archive'
                      : 'reader',
                  title: _tab == 0
                      ? 'No history yet'
                      : _tab == 1
                      ? 'No bookmarks yet'
                      : _tab == 3
                      ? 'No page archives yet'
                      : 'Nothing saved yet',
                  message: _tab == 0
                      ? 'Pages you visit appear here. History is off '
                            'while Burn Session on Exit is on, and '
                            'private tabs are never recorded.'
                      : _tab == 1
                      ? 'Use Bookmark in the menu to save a page here.'
                      : _tab == 3
                      ? 'Use Archive page (local) in the menu to save '
                            'a page on this device.'
                      : 'Use Save to Reading List in the menu to read '
                            'a page later, offline.',
                ),
            ],
          )
        else
          CardBlock(children: rows),
        if (_tab == 1) ...[
          const SizedBox(height: 16),
          CardBlock(
            children: [
              ActionRow(
                title: 'Import bookmarks'.tr,
                subtitle: 'JSON or HTML bookmark file'.tr,
                iconName: 'download',
                onTap: _importBookmarks,
              ),
              const DividerLine(),
              ActionRow(
                title: 'Export as JSON'.tr,
                subtitle: 'Keeps folders and tags'.tr,
                iconName: 'share',
                onTap: () => _exportBookmarks(html: false),
              ),
              const DividerLine(),
              ActionRow(
                title: 'Export as HTML'.tr,
                subtitle: 'Netscape format, readable by other browsers'.tr,
                iconName: 'share',
                onTap: () => _exportBookmarks(html: true),
              ),
            ],
          ),
        ],
        if (_tab == 0 && _history.isNotEmpty) ...[
          const SizedBox(height: 16),
          CardBlock(
            children: [
              ActionRow(
                title: 'Clear history'.tr,
                subtitle: _history.length == 1
                    ? '1 entry'
                    : '${_history.length} entries',
                iconName: 'trash',
                titleColor: OxideColors.statusBurn,
                onTap: _clearHistory,
              ),
            ],
          ),
        ],
      ],
    );
  }
}
