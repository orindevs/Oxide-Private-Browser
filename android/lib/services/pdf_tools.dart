import 'dart:ui';

/// Pure logic for the PDF viewer's depth features (search, links,
/// page text, annotation). The native side (PdfViewer.kt, Android 15+
/// PdfRenderer APIs) returns plain maps; everything here parses and
/// validates them so malformed native data can never crash the UI or
/// smuggle an unsafe link onto a tap target.
///
/// Rects are `[left, top, right, bottom]` in PDF page points, the
/// same coordinate space PdfRenderer reports page sizes in.

/// One search hit: [page] (0-based) plus its highlight rects.
class PdfMatch {
  final int page;
  final List<Rect> bounds;
  const PdfMatch({required this.page, required this.bounds});
}

/// A tappable link on a page: either a web [uri] or an internal
/// destination [destPage] (0-based).
class PdfLink {
  final List<Rect> bounds;
  final String? uri;
  final int? destPage;
  const PdfLink({required this.bounds, this.uri, this.destPage});

  bool get isInternal => destPage != null;
}

List<Rect> _rects(Object? raw) {
  if (raw is! List) return const [];
  final out = <Rect>[];
  for (final r in raw) {
    if (r is List && r.length >= 4) {
      final v = [for (final n in r.take(4)) (n as num?)?.toDouble()];
      if (v.every((n) => n != null && n.isFinite)) {
        final rect = Rect.fromLTRB(v[0]!, v[1]!, v[2]!, v[3]!);
        if (rect.width > 0 && rect.height > 0) out.add(rect);
      }
    }
  }
  return out;
}

/// Parses the native `pdfSearch` reply's `matches` list.
List<PdfMatch> parsePdfMatches(Object? raw) {
  if (raw is! List) return const [];
  final out = <PdfMatch>[];
  for (final m in raw) {
    if (m is! Map) continue;
    final page = (m['page'] as num?)?.toInt();
    final bounds = _rects(m['bounds']);
    if (page == null || page < 0 || bounds.isEmpty) continue;
    out.add(PdfMatch(page: page, bounds: bounds));
  }
  return out;
}

/// True when a PDF link may be offered for opening: http/https (onion
/// included — it opens in a Tor tab, never a standard one) or mailto.
/// Everything else (javascript:, file:, intent:, data:) is refused.
bool isOpenablePdfLink(String uri) {
  final parsed = Uri.tryParse(uri.trim());
  if (parsed == null) return false;
  return switch (parsed.scheme.toLowerCase()) {
    'http' || 'https' => parsed.host.isNotEmpty && parsed.userInfo.isEmpty,
    'mailto' => parsed.path.contains('@'),
    _ => false,
  };
}

bool isOnionPdfLink(String uri) =>
    (Uri.tryParse(uri)?.host.toLowerCase() ?? '').endsWith('.onion');

/// Parses the native `pdfPageLinks` reply. Unsafe URIs are dropped
/// here so they never become tap targets.
List<PdfLink> parsePdfLinks(Object? rawLinks, Object? rawGotos) {
  final out = <PdfLink>[];
  if (rawLinks is List) {
    for (final l in rawLinks) {
      if (l is! Map) continue;
      final uri = '${l['uri'] ?? ''}';
      final bounds = _rects(l['bounds']);
      if (bounds.isEmpty || !isOpenablePdfLink(uri)) continue;
      out.add(PdfLink(bounds: bounds, uri: uri));
    }
  }
  if (rawGotos is List) {
    for (final g in rawGotos) {
      if (g is! Map) continue;
      final dest = (g['page'] as num?)?.toInt();
      final bounds = _rects(g['bounds']);
      if (bounds.isEmpty || dest == null || dest < 0) continue;
      out.add(PdfLink(bounds: bounds, destPage: dest));
    }
  }
  return out;
}

/// Scales a page-points rect to the rendered page box.
Rect scalePdfRect(Rect rect, Size pageSize, Size boxSize) {
  if (pageSize.width <= 0 || pageSize.height <= 0) return Rect.zero;
  final sx = boxSize.width / pageSize.width;
  final sy = boxSize.height / pageSize.height;
  return Rect.fromLTRB(
    rect.left * sx,
    rect.top * sy,
    rect.right * sx,
    rect.bottom * sy,
  );
}

/// One freehand stroke, points normalised to 0..1 of the page box so
/// it survives any render size.
class PdfStroke {
  final int page;
  final List<Offset> points;
  const PdfStroke({required this.page, required this.points});
}

/// A highlight rectangle, normalised to 0..1 of the page box.
class PdfHighlight {
  final int page;
  final Rect rect;
  const PdfHighlight({required this.page, required this.rect});
}

/// Drops points closer than [minDistance] to the last kept one, so a
/// slow finger does not produce thousands of path points.
List<Offset> simplifyStroke(List<Offset> points, {double minDistance = 0.002}) {
  if (points.length < 3) return List.of(points);
  final out = <Offset>[points.first];
  for (final p in points.skip(1).take(points.length - 2)) {
    if ((p - out.last).distance >= minDistance) out.add(p);
  }
  out.add(points.last);
  return out;
}

/// The channel payload for `pdfSaveAnnotated`. Coordinates stay
/// normalised; native scales them by each page's point size.
Map<String, dynamic> pdfAnnotationPayload({
  required List<PdfStroke> strokes,
  required List<PdfHighlight> highlights,
}) {
  return {
    'strokes': [
      for (final s in strokes)
        if (s.points.length >= 2)
          {
            'page': s.page,
            'points': [
              for (final p in simplifyStroke(s.points))
                [p.dx.clamp(0.0, 1.0), p.dy.clamp(0.0, 1.0)],
            ],
          },
    ],
    'highlights': [
      for (final h in highlights)
        if (h.rect.width > 0.005 && h.rect.height > 0.005)
          {
            'page': h.page,
            'rect': [
              h.rect.left.clamp(0.0, 1.0),
              h.rect.top.clamp(0.0, 1.0),
              h.rect.right.clamp(0.0, 1.0),
              h.rect.bottom.clamp(0.0, 1.0),
            ],
          },
    ],
  };
}
