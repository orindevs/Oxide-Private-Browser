// Inline PDF viewer: pages are rendered natively with Android's
// PdfRenderer (PdfViewer.kt) and shown as images — no PDF library, no new
// dependencies, and the file never leaves the phone. Tapping a page opens
// it full-screen with pinch zoom (InteractiveViewer) at a higher render
// width.
//
// Depth features on Android 15+ (native `features` flag): password
// prompt for protected PDFs, text search with highlights, page text
// selection/copy, tappable web/internal links, and highlight/draw
// annotation saved to a copy. On older Android those buttons are
// absent and a protected PDF offers "Open in another app" — the
// viewer says so plainly instead of pretending.
import 'dart:async';

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/pdf_tools.dart';
import '../services/platform_service.dart';
import '../widgets/oxide_glass.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';
import '../theme/oxide_route.dart';

/// True when [fileName] ends in `.pdf` (any case). Query strings are not
/// stripped: a download's file name never carries one.
bool isPdfFileName(String fileName) =>
    fileName.trim().toLowerCase().endsWith('.pdf');

/// Plain-language text for a native `pdfOpen` failure reason.
String pdfErrorText(String? reason) => switch (reason) {
  'password' => 'This PDF is password-protected, and Oxide could not open it.',
  'not_found' => 'This file is no longer there.',
  'permission' => 'Oxide no longer has permission to read this file.',
  'too_large' => 'This PDF is too large to open inside Oxide.',
  _ => 'This PDF could not be opened. It may be damaged.',
};

class PdfViewerScreen extends StatefulWidget {
  const PdfViewerScreen({
    super.key,
    required this.uri,
    required this.fileName,
    this.onOpenLink,
  });

  /// Content/file URI (or plain path) of the saved PDF.
  final String uri;
  final String fileName;

  /// Opens a tapped web link in a browser tab (standard, or Tor for
  /// onion links — the caller decides). Null hides the Open action;
  /// the link can still be copied.
  final void Function(String url)? onOpenLink;

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  static const double _pageGap = 12;
  static const double _pagePadding = 12;
  static const int _maxCachedPages = 14;

  bool _loading = true;
  String? _errorReason;
  int? _token;
  int _pageCount = 0;
  List<Size> _sizes = const [];
  int _currentPage = 0;
  double _pageWidth = 0;

  /// Android 15+ depth features available for this document.
  bool _features = false;

  bool _searching = false;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  List<PdfMatch> _matches = const [];
  int _matchIndex = -1;
  bool _searchTruncated = false;

  final Map<int, List<PdfLink>> _links = {};
  final Set<int> _linksRequested = {};

  final ScrollController _scroll = ScrollController();
  final Map<int, Uint8List> _cache = {};
  final Map<int, Future<Uint8List?>> _inFlight = {};
  // Pages whose render failed for good (not 'stale'), so rebuilds do not
  // re-render them in a loop.
  final Set<int> _failedPages = {};
  int _renderWidth = 1080;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _open();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    final token = _token;
    if (token != null) unawaited(PlatformService.instance.pdfClose(token));
    super.dispose();
  }

  Future<void> _open({String? password, int attempt = 0}) async {
    final res = await PlatformService.instance.pdfOpen(
      widget.uri,
      password: password,
    );
    if (!mounted) {
      // The screen went away while opening: close what we just opened so
      // the native document does not linger.
      final token = res['token'];
      if (res['ok'] == true && token is num) {
        unawaited(PlatformService.instance.pdfClose(token.toInt()));
      }
      return;
    }
    if (res['ok'] != true) {
      // Protected PDF on Android 15+: ask for the password and retry.
      // The password is only handed to the native renderer; it is
      // never stored.
      if (res['reason'] == 'password' &&
          res['canPassword'] == true &&
          attempt < 3) {
        if (attempt > 0) {
          OxideToast.show(context, 'That password did not open this PDF.');
        }
        final entered = await _askPdfPassword();
        if (!mounted) return;
        if (entered != null && entered.isNotEmpty) {
          await _open(password: entered, attempt: attempt + 1);
          return;
        }
      }
      setState(() {
        _loading = false;
        _errorReason = res['reason'] as String?;
      });
      return;
    }
    final sizes = <Size>[];
    final rawSizes = res['sizes'];
    if (rawSizes is List) {
      for (final entry in rawSizes) {
        if (entry is List && entry.length >= 2) {
          final w = (entry[0] as num?)?.toDouble() ?? 0;
          final h = (entry[1] as num?)?.toDouble() ?? 0;
          sizes.add(w > 0 && h > 0 ? Size(w, h) : const Size(612, 792));
        }
      }
    }
    setState(() {
      _loading = false;
      _errorReason = null;
      _token = (res['token'] as num?)?.toInt();
      _pageCount = (res['pageCount'] as num?)?.toInt() ?? 0;
      _sizes = sizes;
      _features = res['features'] == true;
      if (_pageCount <= 0) _errorReason = 'invalid';
    });
  }

  Future<String?> _askPdfPassword() async {
    final controller = TextEditingController();
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Password-protected PDF'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the password for this PDF. It is used only to open '
                      'the file on this phone and is not saved.'
                  .tr,
              style: OxideTypography.settingSubtitle,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              style: TextStyle(
                color: OxideColors.textPrimary,
                fontFamily: OxideTypography.ui,
                fontSize: 14,
              ),
              decoration: dialogDeco('PDF password'),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ],
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton(
            'Open',
            () => Navigator.of(ctx).pop(controller.text),
          ),
        ],
      ),
    );
    // Dispose after the dialog exit animation: disposing now throws
    // "used after being disposed" while the route rebuilds.
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    return entered;
  }

  Size _sizeOf(int page) =>
      page < _sizes.length ? _sizes[page] : const Size(612, 792);

  double _heightOf(int page, double width) {
    final size = _sizeOf(page);
    return width * size.height / size.width;
  }

  void _onScroll() {
    if (_pageCount == 0 || _pageWidth <= 0 || !_scroll.hasClients) return;
    final offset = _scroll.offset + _pagePadding;
    var top = 0.0;
    var page = _pageCount - 1;
    for (var i = 0; i < _pageCount; i++) {
      final bottom = top + _heightOf(i, _pageWidth) + _pageGap;
      if (offset < bottom) {
        page = i;
        break;
      }
      top = bottom;
    }
    if (page != _currentPage && mounted) {
      setState(() => _currentPage = page);
    }
  }

  Future<Uint8List?> _pageBytes(int page, {int? width}) {
    final cached = _cache[page];
    if (cached != null && width == null) return Future.value(cached);
    if (width == null && _failedPages.contains(page)) {
      return Future.value(null);
    }
    final key = width == null ? page : -page - 1;
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final token = _token;
    if (token == null) return Future.value(null);
    final future = PlatformService.instance
        .pdfRenderPage(token: token, page: page, width: width ?? _renderWidth)
        .then((res) {
          _inFlight.remove(key);
          final bytes = res['bytes'];
          if (res['ok'] != true || bytes is! Uint8List) {
            if (width == null && res['reason'] != 'stale') {
              _failedPages.add(page);
            }
            return null;
          }
          if (width == null) {
            _cache[page] = bytes;
            _trimCache(keepNear: page);
          }
          return bytes;
        });
    _inFlight[key] = future;
    return future;
  }

  void _trimCache({required int keepNear}) {
    while (_cache.length > _maxCachedPages) {
      var farthest = -1;
      var farthestDistance = -1;
      for (final page in _cache.keys) {
        final distance = (page - keepNear).abs();
        if (distance > farthestDistance) {
          farthestDistance = distance;
          farthest = page;
        }
      }
      if (farthest < 0) return;
      _cache.remove(farthest);
    }
  }

  Future<void> _openExternal({required bool share}) async {
    final res = await PlatformService.instance.downloadOpen(
      uri: widget.uri,
      fileName: widget.fileName,
      share: share,
    );
    if (!mounted || res['ok'] == true) return;
    OxideToast.show(
      context,
      res['reason'] == 'no_app'
          ? 'No app on this phone can open this file.'
          : 'Could not open this file.',
    );
  }

  Future<void> _scrollToPage(int page) async {
    if (_pageWidth <= 0 || _pageCount == 0) return;
    final target = page.clamp(0, _pageCount - 1);
    var offset = _pagePadding;
    for (var i = 0; i < target; i++) {
      offset += _heightOf(i, _pageWidth) + _pageGap;
    }
    if (OxideMotion.reducedIn(context)) {
      _scroll.jumpTo(offset);
      return;
    }
    await _scroll.animateTo(
      offset,
      duration: OxideMotion.d(const Duration(milliseconds: 300)),
      curve: Curves.easeOut,
    );
  }

  Future<void> _jumpToPage() async {
    final controller = TextEditingController(text: '${_currentPage + 1}');
    final target = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Go to page (1–{0})'.trf([_pageCount]),
          style: OxideTypography.screenHeader,
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: TextStyle(
            color: OxideColors.textPrimary,
            fontFamily: OxideTypography.ui,
            fontSize: 14,
          ),
          decoration: dialogDeco('Page number'),
          onSubmitted: (v) => Navigator.of(ctx).pop(int.tryParse(v)),
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton(
            'Go',
            () => Navigator.of(ctx).pop(int.tryParse(controller.text)),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    if (target == null || !mounted) return;
    await _scrollToPage(target - 1);
  }

  // ---- Search ----

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _matches = const [];
        _matchIndex = -1;
        _searchCtrl.clear();
      }
    });
  }

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 400),
      () => _runSearch(query),
    );
  }

  Future<void> _runSearch(String query) async {
    final token = _token;
    if (token == null) return;
    if (query.trim().isEmpty) {
      setState(() {
        _matches = const [];
        _matchIndex = -1;
      });
      return;
    }
    final res = await PlatformService.instance.pdfSearch(
      token: token,
      query: query.trim(),
    );
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, 'Search is not available for this PDF.');
      return;
    }
    final matches = parsePdfMatches(res['matches']);
    setState(() {
      _matches = matches;
      _searchTruncated = res['truncated'] == true;
      _matchIndex = matches.isEmpty ? -1 : 0;
    });
    if (matches.isNotEmpty) await _scrollToPage(matches.first.page);
  }

  Future<void> _stepMatch(int delta) async {
    if (_matches.isEmpty) return;
    final next = (_matchIndex + delta) % _matches.length;
    setState(() => _matchIndex = next < 0 ? next + _matches.length : next);
    await _scrollToPage(_matches[_matchIndex].page);
  }

  // ---- Links ----

  void _ensureLinks(int page) {
    if (!_features || _token == null || !_linksRequested.add(page)) return;
    final token = _token!;
    PlatformService.instance.pdfPageLinks(token: token, page: page).then((res) {
      if (!mounted || res['ok'] != true) return;
      final links = parsePdfLinks(res['links'], res['gotos']);
      if (links.isNotEmpty) setState(() => _links[page] = links);
    });
  }

  Future<void> _tapLink(PdfLink link) async {
    if (link.isInternal) {
      await _scrollToPage(link.destPage!);
      return;
    }
    final uri = link.uri!;
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Open this link?'.tr, style: OxideTypography.screenHeader),
        content: Text(uri, style: OxideTypography.settingSubtitle),
        actions: [
          dialogCancelButton(ctx),
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: uri));
              if (ctx.mounted) Navigator.of(ctx).pop(false);
            },
            child: Text(
              'Copy'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          if (widget.onOpenLink != null)
            dialogActionButton('Open', () => Navigator.of(ctx).pop(true)),
        ],
      ),
    );
    if (open == true && mounted) widget.onOpenLink?.call(uri);
  }

  // ---- Page text (selection / copy) ----

  Future<void> _showPageText(int page) async {
    final token = _token;
    if (token == null) return;
    final res = await PlatformService.instance.pdfPageText(
      token: token,
      page: page,
    );
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, 'Text is not available for this PDF.');
      return;
    }
    final text = '${res['text'] ?? ''}'.trim();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: OxideColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: OxideSheetDragHandle(onDismiss: () => Navigator.of(ctx).pop())),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Page {0} text'.trf([page + 1]),
                      style: OxideTypography.screenHeader,
                    ),
                  ),
                  if (text.isNotEmpty)
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (ctx.mounted) {
                          OxideToast.show(ctx, 'Page text copied.');
                        }
                      },
                      icon: OxideIcon(
                        'copy',
                        size: 18,
                        color: OxideColors.accentPrimary,
                      ),
                      label: Text('Copy all'.tr),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: text.isEmpty
                      ? Text(
                          'This page has no text Oxide can read. It may '
                                  'be a scanned image.'
                              .tr,
                          style: OxideTypography.settingSubtitle,
                        )
                      : SelectableText(text, style: OxideTypography.body),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Annotate ----

  void _openAnnotate(int page) {
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (_) => _PdfAnnotatePage(
          page: page,
          pageCount: _pageCount,
          pageSize: _sizeOf(page),
          initialBytes: _cache[page],
          loadBytes: () => _pageBytes(page, width: 1600),
          onSave: _saveAnnotated,
        ),
      ),
    );
  }

  /// Writes an annotated copy to a user-chosen file. The original is
  /// never touched. Returns true when the copy was saved.
  Future<bool> _saveAnnotated(
    List<PdfStroke> strokes,
    List<PdfHighlight> highlights,
  ) async {
    final token = _token;
    if (token == null) return false;
    final base = widget.fileName.toLowerCase().endsWith('.pdf')
        ? widget.fileName.substring(0, widget.fileName.length - 4)
        : widget.fileName;
    final pick = await PlatformService.instance.pickDestination(
      'create',
      suggestedName: '$base-annotated.pdf',
      mimeType: 'application/pdf',
    );
    if (pick['ok'] != true || pick['uri'] is! String) return false;
    final res = await PlatformService.instance.pdfSaveAnnotated(
      token: token,
      destUri: pick['uri'] as String,
      payload: pdfAnnotationPayload(strokes: strokes, highlights: highlights),
    );
    if (!mounted) return res['ok'] == true;
    if (res['ok'] == true) {
      // Annotations now live in the open document too; re-render the
      // touched pages so the list shows them.
      setState(() {
        for (final s in strokes) {
          _cache.remove(s.page);
          _failedPages.remove(s.page);
        }
        for (final h in highlights) {
          _cache.remove(h.page);
          _failedPages.remove(h.page);
        }
      });
      OxideToast.show(context, 'Annotated copy saved.');
      return true;
    }
    OxideToast.show(context, 'Could not save the annotated copy.');
    return false;
  }

  void _openZoom(int page) {
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (_) => _PdfZoomPage(
          title: 'Page ${page + 1} of $_pageCount',
          initialBytes: _cache[page],
          // A wider render so pinch zoom stays sharp; native clamps it.
          loadBytes: () => _pageBytes(page, width: 2048),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      appBar: AppBar(
        backgroundColor: OxideColors.bgCanvas,
        foregroundColor: OxideColors.textPrimary,
        leading: IconButton(
          tooltip: 'Back'.tr,
          icon: OxideIcon('back', size: 22, color: OxideColors.textPrimary),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OxideTypography.screenHeader.copyWith(fontSize: 16),
            ),
            if (_pageCount > 0)
              InkWell(
                onTap: _pageCount > 1 ? _jumpToPage : null,
                child: Text(
                  'Page ${_currentPage + 1} of $_pageCount',
                  style: OxideTypography.settingSubtitle,
                ),
              ),
          ],
        ),
        actions: [
          if (_features && _pageCount > 0) ...[
            IconButton(
              tooltip: 'Search in PDF'.tr,
              icon: OxideIcon(
                'search',
                size: 22,
                color: _searching
                    ? OxideColors.accentPrimary
                    : OxideColors.textPrimary,
              ),
              onPressed: _toggleSearch,
            ),
            IconButton(
              tooltip: 'Annotate'.tr,
              icon: OxideIcon('edit', size: 22, color: OxideColors.textPrimary),
              onPressed: () => _openAnnotate(_currentPage),
            ),
          ],
          PopupMenuButton<String>(
            tooltip: 'More'.tr,
            color: OxideColors.surfaceElevated,
            icon: OxideIcon(
              'more_vert',
              size: 22,
              color: OxideColors.textPrimary,
            ),
            onSelected: (value) {
              switch (value) {
                case 'text':
                  _showPageText(_currentPage);
                case 'goto':
                  _jumpToPage();
                case 'share':
                  _openExternal(share: true);
                case 'external':
                  _openExternal(share: false);
              }
            },
            itemBuilder: (context) => [
              if (_features && _pageCount > 0)
                PopupMenuItem(value: 'text', child: Text('Page text'.tr)),
              if (_pageCount > 1)
                PopupMenuItem(value: 'goto', child: Text('Go to page'.tr)),
              PopupMenuItem(value: 'share', child: Text('Share'.tr)),
              PopupMenuItem(
                value: 'external',
                child: Text('Open in another app'.tr),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_searching) _searchBar(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _searchBar() {
    final countText = _searchCtrl.text.trim().isEmpty
        ? ''
        : _matches.isEmpty
        ? 'No matches'.tr
        : '${_matchIndex + 1} of ${_matches.length}${_searchTruncated ? '+' : ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              autofocus: true,
              textInputAction: TextInputAction.search,
              style: TextStyle(
                color: OxideColors.textPrimary,
                fontFamily: OxideTypography.ui,
                fontSize: 14,
              ),
              decoration: dialogDeco('Search in PDF')
                  .copyWith(suffixText: countText.isEmpty ? null : countText),
              onChanged: (v) {
                setState(() {});
                _onSearchChanged(v);
              },
              onSubmitted: _runSearch,
            ),
          ),
          IconButton(
            tooltip: 'Previous match'.tr,
            icon: OxideIcon(
              'chevron_up',
              size: 22,
              color: OxideColors.textPrimary,
            ),
            onPressed: _matches.isEmpty ? null : () => _stepMatch(-1),
          ),
          IconButton(
            tooltip: 'Next match'.tr,
            icon: OxideIcon(
              'chevron_down',
              size: 22,
              color: OxideColors.textPrimary,
            ),
            onPressed: _matches.isEmpty ? null : () => _stepMatch(1),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: OxideColors.accentPrimary),
      );
    }
    if (_errorReason != null || _pageCount == 0) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              OxideIcon('file', size: 40, color: OxideColors.textSecondary),
              const SizedBox(height: 16),
              Text(
                pdfErrorText(_errorReason),
                textAlign: TextAlign.center,
                style: OxideTypography.settingTitle,
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => _openExternal(share: false),
                child: Text('Open in another app'.tr),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - _pagePadding * 2;
        _pageWidth = width;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        // Slightly above display resolution so a pinch on the zoom page
        // starts sharp; the zoom page re-renders wider anyway.
        _renderWidth = (width * dpr * 1.25).round().clamp(800, 1800);
        return ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(_pagePadding),
          itemCount: _pageCount,
          itemBuilder: (context, page) {
            final height = _heightOf(page, width);
            _ensureLinks(page);
            return Padding(
              padding: EdgeInsets.only(
                bottom: page == _pageCount - 1 ? 0 : _pageGap,
              ),
              child: Semantics(
                button: true,
                label: 'Page ${page + 1} of $_pageCount. Tap to zoom.',
                child: GestureDetector(
                  onTap: () => _openZoom(page),
                  onLongPress: _features ? () => _showPageText(page) : null,
                  child: Container(
                    width: width,
                    height: height,
                    // The page itself is paper-white in every palette;
                    // only its frame follows the theme.
                    decoration: BoxDecoration(
                      color: OxideColors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: OxideColors.borderSubtle),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        FutureBuilder<Uint8List?>(
                          future: _pageBytes(page),
                          builder: (context, snapshot) {
                            final bytes = snapshot.data;
                            if (bytes != null) {
                              return Image.memory(
                                bytes,
                                fit: BoxFit.fill,
                                gaplessPlayback: true,
                              );
                            }
                            if (snapshot.connectionState ==
                                ConnectionState.done) {
                              return Center(
                                child: Text(
                                  'Page ${page + 1} could not be shown.',
                                  style: TextStyle(
                                    color: OxideColors.black.withValues(
                                      alpha: 0.54,
                                    ),
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 13,
                                  ),
                                ),
                              );
                            }
                            return Center(
                              child: CircularProgressIndicator(
                                color: OxideColors.black.withValues(
                                  alpha: 0.26,
                                ),
                              ),
                            );
                          },
                        ),
                        ..._matchOverlays(page, Size(width, height)),
                        ..._linkOverlays(page, Size(width, height)),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  List<Widget> _matchOverlays(int page, Size box) {
    final overlays = <Widget>[];
    for (var i = 0; i < _matches.length; i++) {
      final match = _matches[i];
      if (match.page != page) continue;
      for (final rect in match.bounds) {
        final scaled = scalePdfRect(rect, _sizeOf(page), box);
        overlays.add(
          Positioned.fromRect(
            rect: scaled,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0x66F5A524),
                  border: i == _matchIndex
                      ? Border.all(color: const Color(0xFFD97706), width: 1.5)
                      : null,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        );
      }
    }
    return overlays;
  }

  List<Widget> _linkOverlays(int page, Size box) {
    final links = _links[page];
    if (links == null) return const [];
    final overlays = <Widget>[];
    for (final link in links) {
      for (final rect in link.bounds) {
        final scaled = scalePdfRect(rect, _sizeOf(page), box);
        overlays.add(
          Positioned.fromRect(
            rect: scaled,
            child: Semantics(
              button: true,
              label: link.isInternal
                  ? 'Link to page ${link.destPage! + 1}'
                  : 'Link: ${link.uri}',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _tapLink(link),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
      }
    }
    return overlays;
  }
}

/// One page full-screen with pinch/pan zoom. Shows the list's render at
/// once, then swaps in a wider render when it arrives.
class _PdfZoomPage extends StatefulWidget {
  const _PdfZoomPage({
    required this.title,
    required this.initialBytes,
    required this.loadBytes,
  });

  final String title;
  final Uint8List? initialBytes;
  final Future<Uint8List?> Function() loadBytes;

  @override
  State<_PdfZoomPage> createState() => _PdfZoomPageState();
}

class _PdfZoomPageState extends State<_PdfZoomPage> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = widget.initialBytes;
    widget.loadBytes().then((bytes) {
      if (mounted && bytes != null) setState(() => _bytes = bytes);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      appBar: AppBar(
        backgroundColor: OxideColors.bgCanvas,
        foregroundColor: OxideColors.textPrimary,
        leading: IconButton(
          tooltip: 'Back'.tr,
          icon: OxideIcon('back', size: 22, color: OxideColors.textPrimary),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          widget.title,
          style: OxideTypography.screenHeader.copyWith(fontSize: 16),
        ),
      ),
      body: bytes == null
          ? Center(
              child: CircularProgressIndicator(
                color: OxideColors.accentPrimary,
              ),
            )
          : InteractiveViewer(
              minScale: 1,
              maxScale: 6,
              child: Center(child: Image.memory(bytes, gaplessPlayback: true)),
            ),
    );
  }
}

/// Annotate one page: freehand draw or drag-a-rectangle highlight,
/// then save a copy (the original file is never changed). Marks are
/// kept in normalised page coordinates (pdf_tools.dart).
class _PdfAnnotatePage extends StatefulWidget {
  const _PdfAnnotatePage({
    required this.page,
    required this.pageCount,
    required this.pageSize,
    required this.initialBytes,
    required this.loadBytes,
    required this.onSave,
  });

  final int page;
  final int pageCount;
  final Size pageSize;
  final Uint8List? initialBytes;
  final Future<Uint8List?> Function() loadBytes;
  final Future<bool> Function(
    List<PdfStroke> strokes,
    List<PdfHighlight> highlights,
  )
  onSave;

  @override
  State<_PdfAnnotatePage> createState() => _PdfAnnotatePageState();
}

enum _AnnotateMode { draw, highlight }

class _PdfAnnotatePageState extends State<_PdfAnnotatePage> {
  Uint8List? _bytes;
  _AnnotateMode _mode = _AnnotateMode.draw;
  final List<PdfStroke> _strokes = [];
  final List<PdfHighlight> _highlights = [];
  List<Offset> _currentStroke = const [];
  Rect? _currentHighlight;
  bool _saving = false;

  bool get _hasMarks => _strokes.isNotEmpty || _highlights.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _bytes = widget.initialBytes;
    widget.loadBytes().then((bytes) {
      if (mounted && bytes != null) setState(() => _bytes = bytes);
    });
  }

  Offset _normalise(Offset local, Size box) => Offset(
    (local.dx / box.width).clamp(0.0, 1.0),
    (local.dy / box.height).clamp(0.0, 1.0),
  );

  Future<void> _save() async {
    if (!_hasMarks || _saving) return;
    setState(() => _saving = true);
    final saved = await widget.onSave(_strokes, _highlights);
    if (!mounted) return;
    setState(() => _saving = false);
    if (saved) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      appBar: AppBar(
        backgroundColor: OxideColors.bgCanvas,
        foregroundColor: OxideColors.textPrimary,
        leading: IconButton(
          tooltip: 'Back'.tr,
          icon: OxideIcon('back', size: 22, color: OxideColors.textPrimary),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          'Annotate page {0}'.trf([widget.page + 1]),
          style: OxideTypography.screenHeader.copyWith(fontSize: 16),
        ),
        actions: [
          IconButton(
            tooltip: 'Undo'.tr,
            icon: OxideIcon(
              'history',
              size: 20,
              color: OxideColors.textPrimary,
            ),
            onPressed: _hasMarks
                ? () => setState(() {
                    // Undo the most recent mark of either kind.
                    if (_highlights.isNotEmpty &&
                        (_strokes.isEmpty ||
                            _highlights.length >= _strokes.length)) {
                      _highlights.removeLast();
                    } else if (_strokes.isNotEmpty) {
                      _strokes.removeLast();
                    }
                  })
                : null,
          ),
          IconButton(
            tooltip: 'Clear marks'.tr,
            icon: OxideIcon('trash', size: 20, color: OxideColors.textPrimary),
            onPressed: _hasMarks
                ? () => setState(() {
                    _strokes.clear();
                    _highlights.clear();
                  })
                : null,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: [
                _modeChip(_AnnotateMode.draw, 'edit', 'Draw'),
                const SizedBox(width: 8),
                _modeChip(_AnnotateMode.highlight, 'palette', 'Highlight'),
                const Spacer(),
                Text(
                  'Saved as a copy'.tr,
                  style: OxideTypography.settingSubtitle,
                ),
              ],
            ),
          ),
          Expanded(
            child: bytes == null
                ? Center(
                    child: CircularProgressIndicator(
                      color: OxideColors.accentPrimary,
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final aspect =
                          widget.pageSize.width / widget.pageSize.height;
                      var boxWidth = constraints.maxWidth - 24;
                      var boxHeight = boxWidth / aspect;
                      if (boxHeight > constraints.maxHeight - 16) {
                        boxHeight = constraints.maxHeight - 16;
                        boxWidth = boxHeight * aspect;
                      }
                      final box = Size(boxWidth, boxHeight);
                      return Center(
                        child: GestureDetector(
                          onPanStart: (d) => setState(() {
                            final p = _normalise(d.localPosition, box);
                            if (_mode == _AnnotateMode.draw) {
                              _currentStroke = [p];
                            } else {
                              _currentHighlight = Rect.fromPoints(p, p);
                            }
                          }),
                          onPanUpdate: (d) => setState(() {
                            final p = _normalise(d.localPosition, box);
                            if (_mode == _AnnotateMode.draw) {
                              _currentStroke = [..._currentStroke, p];
                            } else if (_currentHighlight != null) {
                              _currentHighlight = Rect.fromPoints(
                                _currentHighlight!.topLeft,
                                p,
                              );
                            }
                          }),
                          onPanEnd: (_) => setState(() {
                            if (_mode == _AnnotateMode.draw) {
                              if (_currentStroke.length >= 2) {
                                _strokes.add(
                                  PdfStroke(
                                    page: widget.page,
                                    points: _currentStroke,
                                  ),
                                );
                              }
                              _currentStroke = const [];
                            } else if (_currentHighlight != null) {
                              final rect = _currentHighlight!;
                              if (rect.width > 0.01 && rect.height > 0.005) {
                                _highlights.add(
                                  PdfHighlight(page: widget.page, rect: rect),
                                );
                              }
                              _currentHighlight = null;
                            }
                          }),
                          child: Container(
                            width: boxWidth,
                            height: boxHeight,
                            decoration: BoxDecoration(
                              color: OxideColors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: OxideColors.borderSubtle,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.memory(
                                  bytes,
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                ),
                                CustomPaint(
                                  painter: _AnnotatePainter(
                                    strokes: _strokes,
                                    highlights: _highlights,
                                    currentStroke: _currentStroke,
                                    currentHighlight: _currentHighlight,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _hasMarks && !_saving ? _save : null,
                  child: Text(
                    _saving ? 'Saving…'.tr : 'Save annotated copy'.tr,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeChip(_AnnotateMode mode, String icon, String label) {
    final selected = _mode == mode;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => setState(() => _mode = mode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? OxideColors.accentTint : OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? OxideColors.accentPrimary
                : OxideColors.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OxideIcon(
              icon,
              size: 16,
              color: selected
                  ? OxideColors.accentPrimary
                  : OxideColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnnotatePainter extends CustomPainter {
  const _AnnotatePainter({
    required this.strokes,
    required this.highlights,
    required this.currentStroke,
    required this.currentHighlight,
  });

  final List<PdfStroke> strokes;
  final List<PdfHighlight> highlights;
  final List<Offset> currentStroke;
  final Rect? currentHighlight;

  @override
  void paint(Canvas canvas, Size size) {
    final highlightPaint = Paint()..color = const Color(0x59F5A524);
    Rect denormalise(Rect r) => Rect.fromLTRB(
      r.left * size.width,
      r.top * size.height,
      r.right * size.width,
      r.bottom * size.height,
    );
    for (final h in highlights) {
      canvas.drawRect(denormalise(h.rect), highlightPaint);
    }
    if (currentHighlight != null) {
      canvas.drawRect(denormalise(currentHighlight!), highlightPaint);
    }
    final strokePaint = Paint()
      ..color = const Color(0xFFD97706)
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    void drawStroke(List<Offset> points) {
      if (points.length < 2) return;
      final path = Path()
        ..moveTo(points.first.dx * size.width, points.first.dy * size.height);
      for (final p in points.skip(1)) {
        path.lineTo(p.dx * size.width, p.dy * size.height);
      }
      canvas.drawPath(path, strokePaint);
    }

    for (final s in strokes) {
      drawStroke(s.points);
    }
    drawStroke(currentStroke);
  }

  @override
  bool shouldRepaint(_AnnotatePainter old) =>
      old.strokes != strokes ||
      old.highlights != highlights ||
      old.currentStroke != currentStroke ||
      old.currentHighlight != currentHighlight;
}
