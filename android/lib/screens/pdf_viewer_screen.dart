// Inline PDF viewer: pages are rendered natively with Android's
// PdfRenderer (PdfViewer.kt) and shown as images — no PDF library, no new
// dependencies, and the file never leaves the phone. Tapping a page opens
// it full-screen with pinch zoom (InteractiveViewer) at a higher render
// width. Password-protected PDFs cannot be opened (PdfRenderer has no
// password API); those, and any other failure, offer "Open in another app".
import 'dart:async';
import 'dart:typed_data';

import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../services/platform_service.dart';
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
  'password' =>
    'This PDF is password-protected, and Oxide cannot open protected PDFs yet.',
  'not_found' => 'This file is no longer there.',
  'permission' => 'Oxide no longer has permission to read this file.',
  'too_large' => 'This PDF is too large to open inside Oxide.',
  _ => 'This PDF could not be opened. It may be damaged.',
};

class PdfViewerScreen extends StatefulWidget {
  const PdfViewerScreen({super.key, required this.uri, required this.fileName});

  /// Content/file URI (or plain path) of the saved PDF.
  final String uri;
  final String fileName;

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
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    final token = _token;
    if (token != null) unawaited(PlatformService.instance.pdfClose(token));
    super.dispose();
  }

  Future<void> _open() async {
    final res = await PlatformService.instance.pdfOpen(widget.uri);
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
      _token = (res['token'] as num?)?.toInt();
      _pageCount = (res['pageCount'] as num?)?.toInt() ?? 0;
      _sizes = sizes;
      if (_pageCount <= 0) _errorReason = 'invalid';
    });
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
    controller.dispose();
    if (target == null || !mounted || _pageWidth <= 0) return;
    final page = (target - 1).clamp(0, _pageCount - 1);
    var offset = _pagePadding;
    for (var i = 0; i < page; i++) {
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
              Text(
                'Page ${_currentPage + 1} of $_pageCount',
                style: OxideTypography.settingSubtitle,
              ),
          ],
        ),
        actions: [
          if (_pageCount > 1)
            IconButton(
              tooltip: 'Go to page'.tr,
              icon: OxideIcon('list', size: 22, color: OxideColors.textPrimary),
              onPressed: _jumpToPage,
            ),
          IconButton(
            tooltip: 'Share'.tr,
            icon: OxideIcon('share', size: 22, color: OxideColors.textPrimary),
            onPressed: () => _openExternal(share: true),
          ),
          IconButton(
            tooltip: 'Open in another app'.tr,
            icon: OxideIcon(
              'external_link',
              size: 22,
              color: OxideColors.textPrimary,
            ),
            onPressed: () => _openExternal(share: false),
          ),
        ],
      ),
      body: _body(),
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
            return Padding(
              padding: EdgeInsets.only(
                bottom: page == _pageCount - 1 ? 0 : _pageGap,
              ),
              child: Semantics(
                button: true,
                label: 'Page ${page + 1} of $_pageCount. Tap to zoom.',
                child: GestureDetector(
                  onTap: () => _openZoom(page),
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
                    child: FutureBuilder<Uint8List?>(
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
                        if (snapshot.connectionState == ConnectionState.done) {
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
                            color: OxideColors.black.withValues(alpha: 0.26),
                          ),
                        );
                      },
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
