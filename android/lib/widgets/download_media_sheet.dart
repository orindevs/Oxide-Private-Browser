import 'package:flutter/material.dart';

import '../services/app_language.dart';

import '../services/media_sniffer.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_glass.dart';

/// Download-media sheet: always shown from the menu row on
/// a standard web page, whether the sniffer found anything or not, so
/// "no finds" reads as an honest answer instead of the feature looking
/// missing. Returns the picked item, or null when dismissed / nothing
/// downloadable was chosen.
/// Honesty rules: downloadable files show format, size (when known) and
/// host; streams say *why* they cannot be downloaded (HLS/DASH playlist,
/// segment-only, blob/MSE chunks) instead of a generic refusal; when only
/// streams were found the sheet says so up top rather than implying a
/// download is one tap away.
Future<SniffedMedia?> showDownloadMediaSheet(
  BuildContext context, {
  required List<SniffedMedia> items,
  required String pageUrl,
}) {
  final downloadable = items.where((i) => i.downloadable).length;
  final streams = items.length - downloadable;
  return showModalBottomSheet<SniffedMedia>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => OxideGlassSheet(
      overWeb: true,
      child: SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text('Download media'.tr),
              subtitle: items.isEmpty
                  ? null
                  : Text(
                      downloadable > 0
                          ? streams > 0
                                ? '{0} downloadable · {1} streaming'.trf([
                                    downloadable,
                                    streams,
                                  ])
                                : '{0} downloadable'.trf([downloadable])
                          : 'Streaming only — nothing here is a single file'.tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        color: OxideColors.textSecondary,
                      ),
                    ),
            ),
            if (items.isEmpty)
              ListTile(
                leading: OxideIcon(
                  'circle_play',
                  color: OxideColors.textSecondary,
                ),
                title: Text('No downloadable media found yet'.tr),
                subtitle: Text(
                  _emptyReason(pageUrl).tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    color: OxideColors.textSecondary,
                  ),
                ),
              ),
            for (final i in items)
              ListTile(
                leading: OxideIcon(
                  i.kind == SniffedMediaKind.audio ? 'circle_play' : 'film',
                  color: i.downloadable && !_extensionMismatch(i)
                      ? null
                      : OxideColors.textSecondary,
                ),
                title: Text(
                  i.suggestedFileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_subtitle(i, pageUrl)),
                enabled: i.downloadable && !_extensionMismatch(i),
                onTap: () async {
                  // Finds can come from another tab on the same site;
                  // say so and ask before downloading those.
                  if (_foundElsewhere(i, pageUrl)) {
                    final sure = await showDialog<bool>(
                      context: ctx,
                      builder: (dctx) => AlertDialog(
                        backgroundColor: OxideColors.surfaceElevated,
                        title: Text('Found on another page'.tr),
                        content: Text(
                          'This media was found on {0}, not on the page in front of you. Download it anyway?'
                              .trf([_pageHost(i.pageUrl)]),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dctx, false),
                            child: Text('Cancel'.tr),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(dctx, true),
                            child: Text('Download'.tr),
                          ),
                        ],
                      ),
                    );
                    if (sure != true || !ctx.mounted) return;
                  }
                  if (ctx.mounted) Navigator.pop(ctx, i);
                },
              ),
          ],
        ),
      ),
    ),
  );
}

String _pageHost(String url) => Uri.tryParse(url)?.host.toLowerCase() ?? '';

/// The find's source page is a different host than the page in front
/// of the user (a background tab on a related host, or an embed).
bool _foundElsewhere(SniffedMedia i, String pageUrl) {
  final source = _pageHost(i.pageUrl);
  return source.isNotEmpty && source != _pageHost(pageUrl);
}

/// The saved name would end in a different extension than the media
/// format shown (e.g. an .apk name for MP4 content): block it rather
/// than save a file that looks like another type.
bool _extensionMismatch(SniffedMedia i) {
  if (!i.downloadable || i.format.isEmpty) return false;
  final name = i.suggestedFileName.toLowerCase();
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return false;
  return name.substring(dot + 1) != i.format.toLowerCase();
}

String _subtitle(SniffedMedia i, String pageUrl) {
  if (!i.downloadable) return i.streamReason.tr;
  if (_extensionMismatch(i)) {
    return 'Blocked: the file name does not match the {0} content.'.trf([
      i.format.toUpperCase(),
    ]);
  }
  final size = i.contentLength > 0
      ? ' · ${(i.contentLength / 1048576).toStringAsFixed(1)} MB'
      : '';
  final host = i.host.isEmpty ? '' : ' · ${i.host}';
  final source = _foundElsewhere(i, pageUrl)
      ? ' · ${'found on {0}'.trf([_pageHost(i.pageUrl)])}'
      : '';
  return '${i.format.toUpperCase()}$size$host$source';
}

String _emptyReason(String pageUrl) {
  final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
  if (host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtu.be') {
    return 'YouTube streams cannot be downloaded in Oxide. '
        'Direct media files on other sites appear here.';
  }
  return 'Press play and let the video start, then open this again. '
      'Some sites stream in protected chunks with no file to download — '
      'those show here as streaming when detected.';
}
