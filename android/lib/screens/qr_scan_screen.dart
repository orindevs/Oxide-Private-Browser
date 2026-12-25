import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/app_language.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';

/// Camera QR scanner. Pops with the first decoded value. Camera permission is requested by the plugin.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, this.caption = 'Point the camera at the QR code'});
  final String caption;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          MobileScanner(
            onDetect: (capture) {
              if (_done) return;
              final value = capture.barcodes.isEmpty ? null : capture.barcodes.first.rawValue;
              if (value == null || value.isEmpty) return;
              _done = true;
              Navigator.of(context).pop(value);
            },
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 16, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: OxideIcon('back', color: OxideColors.textPrimary, size: 22),
                  ),
                  const SizedBox(width: 4),
                  Expanded(child: Text('Scan QR'.tr, style: OxideTypography.screenHeader.copyWith(color: OxideColors.white))),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(color: OxideColors.surfaceGlass, borderRadius: BorderRadius.circular(12)),
              child: Text(widget.caption, style: TextStyle(color: OxideColors.textPrimary, fontFamily: OxideTypography.ui, fontSize: 13)),
            ),
          ),
        ],
      ),
    );
  }
}
