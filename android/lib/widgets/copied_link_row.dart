import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_language.dart';

import '../services/host_classification.dart';
import '../services/omnibox_resolver.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';

/// The web address inside copied [text], or null when there is none.
/// Accepts an exact http(s) address, a bare host (`example.com/path`), or
/// the first http(s) address embedded in a longer copied message. Anything
/// the omnibox would treat as a search is not a copied link. `.onion`
/// addresses and addresses carrying user-info (`user@host`, a classic
/// spoofing shape) are refused: this row only ever shows in a standard
/// tab, and neither belongs in one.
String? copiedLinkUrl(String? text) {
  final t = text?.trim() ?? '';
  if (t.isEmpty) return null;

  String? accept(String candidate) {
    final resolved = OmniboxResolver.resolve(candidate, bangsEnabled: false);
    if (resolved.isSearch) return null;
    final uri = Uri.tryParse(resolved.url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    if (host == 'onion' || host.endsWith('.onion')) return null;
    return resolved.url;
  }

  final exact = accept(t);
  if (exact != null) return exact;

  // A link shared inside a sentence: "look at https://example.com/x".
  final embedded = RegExp(
    r'https?://[^\s<>"'
    "'"
    r']+',
  ).firstMatch(t);
  if (embedded == null) return null;
  var candidate = embedded.group(0)!;
  // Sentence punctuation stuck to the end is not part of the address; a
  // closing bracket only counts when it has no opener inside the address.
  while (candidate.isNotEmpty &&
      '.,;:!?'.contains(candidate[candidate.length - 1])) {
    candidate = candidate.substring(0, candidate.length - 1);
  }
  for (final pair in const [('(', ')'), ('[', ']'), ('{', '}')]) {
    while (candidate.endsWith(pair.$2) &&
        pair.$2.allMatches(candidate).length >
            pair.$1.allMatches(candidate).length) {
      candidate = candidate.substring(0, candidate.length - 1);
    }
  }
  return accept(candidate);
}

/// "Open copied link" row for the empty omnibox.
/// Privacy shape, deliberately unlike browsers that peek at the clipboard
/// to decide whether to offer this: the row is generic, shows no copied
/// content, and the clipboard is read **only** when the user taps it.
/// The caller hides it in private/Tor tabs entirely.
class CopiedLinkRow extends StatefulWidget {
  const CopiedLinkRow({super.key, required this.onOpen});

  /// Called with the validated address after a tap reads the clipboard.
  final ValueChanged<String> onOpen;

  @override
  State<CopiedLinkRow> createState() => _CopiedLinkRowState();
}

class _CopiedLinkRowState extends State<CopiedLinkRow> {
  bool _reading = false;

  Future<void> _tap() async {
    if (_reading) return;
    HapticFeedback.selectionClick();
    setState(() => _reading = true);
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      text = null;
    }
    if (!mounted) return;
    setState(() => _reading = false);
    if (text == null || text.trim().isEmpty) {
      OxideToast.show(context, 'Clipboard is empty.');
      return;
    }
    final url = copiedLinkUrl(text);
    if (url == null) {
      OxideToast.show(context, "Clipboard doesn't contain a link.");
      return;
    }
    // Show where this goes before opening: clipboard text can be planted
    // by another app or page, so the destination is never a surprise.
    final uri = Uri.tryParse(url);
    final host = uri?.host ?? '';
    final warnings = <String>[
      if (uri?.scheme == 'http') 'This link is not encrypted (http).'.tr,
      if (isNonPublicHost(host))
        'This link points to a local-network device or a raw address, not a normal website name.'
            .tr,
    ];
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text('Open copied link?'.tr),
        content: Text(
          [
            'It goes to {0}:'.trf([host]),
            url,
            ...warnings,
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Open'.tr),
          ),
        ],
      ),
    );
    if (sure == true && mounted) widget.onOpen(url);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Open copied link. Clipboard is read only when you tap.'.tr,
      child: Material(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: _reading ? null : _tap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: OxideColors.borderSubtle),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: OxideColors.accentTint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: OxideIcon(
                    'link',
                    size: 18,
                    color: OxideColors.accentPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Open copied link'.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      Text(
                        'Read only when you tap'.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 11,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_reading)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: OxideColors.accentPrimary,
                    ),
                  )
                else
                  OxideIcon(
                    'arrow_up_right',
                    size: 18,
                    color: OxideColors.textSecondary,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
