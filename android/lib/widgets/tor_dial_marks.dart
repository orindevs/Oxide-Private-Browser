// Bundled vector marks for the Oxide Tor Home speed dial. They are drawn in code, so no favicon is
// fetched and nothing leaves the phone. These are simple stand-in marks, not the official brand logos.
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

const String kTorMarkDuckDuckGo = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28">
  <circle cx="14" cy="14" r="13" fill="#DE5833"/>
  <path d="M9.5 8.5 V19.5 H13 A5.5 5.5 0 0 0 13 8.5 Z" fill="none" stroke="#FFFFFF" stroke-width="2.2" stroke-linejoin="round"/>
</svg>''';

const String kTorMarkTor = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28">
  <circle cx="14" cy="14" r="12.5" fill="none" stroke="#9B6DFF" stroke-opacity="0.35" stroke-width="1.2"/>
  <circle cx="14" cy="14" r="8.5" fill="none" stroke="#9B6DFF" stroke-opacity="0.7" stroke-width="1.2"/>
  <circle cx="14" cy="14" r="4" fill="#A78BFA"/>
</svg>''';

const String kTorMarkProton = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28">
  <circle cx="14" cy="14" r="13" fill="#1F1733" stroke="#3B2D5E" stroke-width="1"/>
  <path d="M10 21 V7.5 H14.5 A4.25 4.25 0 0 1 14.5 16 H10" fill="none" stroke="#F4F4F6" stroke-width="2.2" stroke-linejoin="round"/>
</svg>''';

const String kTorMarkWikipedia = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28">
  <path d="M5 7.5 L9.2 20.5 L14 10 L18.8 20.5 L23 7.5" fill="none" stroke="#F4F4F6" stroke-width="2" stroke-linejoin="miter"/>
  <path d="M3 7.5 H8 M20 7.5 H25 M7 20.5 H11.5 M16.5 20.5 H21" stroke="#F4F4F6" stroke-width="1.6" fill="none"/>
</svg>''';

/// One speed dial mark by key: 'duckduckgo', 'tor', 'proton' or 'wikipedia'. Unknown keys show nothing.
class TorDialMark extends StatelessWidget {
  final String mark;
  final double size;

  const TorDialMark({super.key, required this.mark, this.size = 28});

  @override
  Widget build(BuildContext context) {
    final svg = switch (mark) {
      'duckduckgo' => kTorMarkDuckDuckGo,
      'tor' => kTorMarkTor,
      'proton' => kTorMarkProton,
      'wikipedia' => kTorMarkWikipedia,
      _ => null,
    };
    if (svg == null) return SizedBox(width: size, height: size);
    return SvgPicture.string(svg, width: size, height: size);
  }
}
