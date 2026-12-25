import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../services/app_language.dart';

import 'dart:ui' as ui;

import '../services/batch_b_logic.dart';
import '../services/request_policy.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';

/// Clean Share. Shows the page link with tracking parameters removed, a QR code of that
/// same link, and the system share sheet. Nothing is sent anywhere by the app itself.
/// [onPrint] adds "Print or save as PDF" here, so it no longer takes a row in the ⋮ menu.
Future<void> showCleanShare(
  BuildContext context, {
  required String url,
  required String title,
  bool showQr = true,
  VoidCallback? onPrint,
}) {
  final cleaned = RequestPolicy.cleanForShare(url, extraParams: const {'si'});
  return showDialog<void>(
    context: context,
    builder: (ctx) => _CleanShareDialog(
      url: cleaned.url,
      removed: cleaned.removed,
      title: title,
      showQr: showQr,
      onPrint: onPrint,
    ),
  );
}

class _CleanShareDialog extends StatelessWidget {
  const _CleanShareDialog({
    required this.url,
    required this.removed,
    required this.title,
    required this.showQr,
    this.onPrint,
  });

  /// Print or save as PDF. Null hides the button.
  final VoidCallback? onPrint;

  final String url;
  final int removed;
  final String title;

  /// Settings switch. When false the QR code is not drawn.
  final bool showQr;

  /// Renders the same cleaned link as a PNG (qr_flutter, pure Dart) and
  /// hands it to the system share sheet. Nothing is uploaded by Oxide.
  Future<void> _shareQrImage(BuildContext context) async {
    try {
      final painter = QrPainter(
        data: url,
        version: QrVersions.auto,
        gapless: true,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Colors.black,
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Colors.black,
        ),
      );
      final image = await painter.toImage(720);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) throw StateError('no png');
      if (!context.mounted) return;
      Navigator.pop(context);
      await Share.shareXFiles(
        [XFile.fromData(byteData.buffer.asUint8List(), mimeType: 'image/png')],
        fileNameOverrides: ['oxide-qr.png'],
        subject: title.isEmpty ? null : title,
        text: url,
      );
    } catch (_) {
      if (context.mounted) {
        OxideToast.show(context, 'Could not create the QR image.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final note = removed == 0
        ? 'No tracking parameters found.'.tr
        : removed == 1
        ? '1 tracking parameter removed.'.tr
        : '{0} tracking parameters removed.'.trf([removed]);
    return Dialog(
      backgroundColor: OxideColors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Clean Share'.tr, style: OxideTypography.screenHeader),
            const SizedBox(height: 6),
            Text(note, style: OxideTypography.settingSubtitle),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: OxideColors.surfaceCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: OxideColors.borderSubtle),
              ),
              child: SelectableText(
                url,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  color: OxideColors.textPrimary,
                ),
              ),
            ),
            if (showQr) ...[
              const SizedBox(height: 16),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  // Long URLs exceed QR capacity; show a fallback
                  // message instead of a silently blank white box. Copy and
                  // Share above/below still carry the full link.
                  child: !qrCanEncode(url)
                      ? SizedBox(
                          width: 180,
                          height: 180,
                          child: Center(
                            child: Padding(
                              padding: EdgeInsets.all(12),
                              child: Text(
                                'Link too long for a QR code. Use Copy or Share instead.'
                                    .tr,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: OxideTypography.ui,
                                  fontSize: 13,
                                  color: Colors.black87,
                                ),
                              ),
                            ),
                          ),
                        )
                      : QrImageView(
                          data: url,
                          version: QrVersions.auto,
                          size: 180,
                          backgroundColor: Colors.white,
                          errorStateBuilder: (context, error) => SizedBox(
                            width: 180,
                            height: 180,
                            child: Center(
                              child: Padding(
                                padding: EdgeInsets.all(12),
                                child: Text(
                                  'Link too long for a QR code. Use Copy or Share instead.'
                                      .tr,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 13,
                                    color: Colors.black87,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ],
            if (showQr && qrCanEncode(url)) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _shareQrImage(context),
                  icon: OxideIcon(
                    'qr_code',
                    size: 18,
                    color: OxideColors.textPrimary,
                  ),
                  label: Text('Share QR image'.tr),
                ),
              ),
            ],
            if (onPrint != null) ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    onPrint!();
                  },
                  icon: OxideIcon(
                    'print',
                    size: 18,
                    color: OxideColors.textPrimary,
                  ),
                  label: Text('Print or save as PDF'.tr),
                ),
              ),
            ],
            const SizedBox(height: 18),
            // A Wrap, not a Row: on a 390 dp phone the three buttons are wider than the dialog,
            // so the Row overflowed by about 23 dp.
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 4,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    'Close'.tr,
                    style: TextStyle(color: OxideColors.textSecondary),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: url));
                    if (context.mounted) {
                      OxideToast.show(context, 'Clean link copied.');
                    }
                  },
                  child: Text(
                    'Copy'.tr,
                    style: TextStyle(color: OxideColors.accentPrimary),
                  ),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(context);
                    Share.share(url, subject: title.isEmpty ? null : title);
                  },
                  child: Text('Share'.tr),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
