import 'package:flutter/material.dart';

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
              title: const Text('Download media'),
              subtitle: items.isEmpty
                  ? null
                  : Text(
                      downloadable > 0
                          ? '$downloadable downloadable'
                                '${streams > 0 ? ' · $streams streaming' : ''}'
                          : 'Streaming only — nothing here is a single file',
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
                title: const Text('No downloadable media found yet'),
                subtitle: Text(
                  _emptyReason(pageUrl),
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
                  color: i.downloadable ? null : OxideColors.textSecondary,
                ),
                title: Text(
                  i.suggestedFileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_subtitle(i)),
                enabled: i.downloadable,
                onTap: () => Navigator.pop(ctx, i),
              ),
          ],
        ),
      ),
    ),
  );
}

String _subtitle(SniffedMedia i) {
  if (!i.downloadable) return i.streamReason;
  final size = i.contentLength > 0
      ? ' · ${(i.contentLength / 1048576).toStringAsFixed(1)} MB'
      : '';
  final host = i.host.isEmpty ? '' : ' · ${i.host}';
  return '${i.format.toUpperCase()}$size$host';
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
