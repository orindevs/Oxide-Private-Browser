import 'package:flutter/material.dart';

import '../theme/oxide_colors.dart';

/// The address field's controller. Shows the scheme ("https://" or "http://") dimmed, so
/// the website name stands out, as Chrome does. The text itself is not changed.
class UrlFieldController extends TextEditingController {
  UrlFieldController() : super();

  /// The part of [url] that is the scheme and its separator, or empty when there is none.
  static String schemeOf(String url) {
    final m = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').firstMatch(url);
    return m?.group(0) ?? '';
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final scheme = schemeOf(text);
    if (scheme.isEmpty) {
      return TextSpan(style: style, text: text);
    }
    return TextSpan(
      style: style,
      children: [
        TextSpan(text: scheme, style: style?.copyWith(color: OxideColors.textMuted)),
        TextSpan(text: text.substring(scheme.length)),
      ],
    );
  }
}
