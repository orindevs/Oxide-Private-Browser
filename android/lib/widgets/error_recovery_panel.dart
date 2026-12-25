import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_language.dart';

import '../services/diagnostic_console.dart';
import '../services/profiles.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_typography.dart';

/// Shown in place of a widget that failed to build. It is dark and plain, and it scrolls, so it
/// fits in any space. It shows the error, the first four stack lines, and three actions: copy the report,
/// reset the saved settings, and reload the app. It never shows a web address or page content.
class ErrorRecoveryPanel extends StatefulWidget {
  final FlutterErrorDetails details;

  /// Starts the app again from the root. Supplied by main().
  final VoidCallback onReload;

  const ErrorRecoveryPanel({
    super.key,
    required this.details,
    required this.onReload,
  });

  /// Number of stack lines in the panel and in the copied report.
  static const int stackLines = 4;

  /// The text the copy button puts on the clipboard: the error, then the first stack lines.
  static String reportFor(FlutterErrorDetails details) {
    final stack = (details.stack?.toString() ?? '')
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .take(stackLines);
    // Exception text can embed the page address that triggered the
    // error; redact hosts/URLs before it is shown or copied.
    return redactForLog([details.exceptionAsString(), ...stack].join('\n'));
  }

  @override
  State<ErrorRecoveryPanel> createState() => _ErrorRecoveryPanelState();
}

class _ErrorRecoveryPanelState extends State<ErrorRecoveryPanel> {
  // Dark red, never black, so a failed screen is visibly an error (see main.dart).
  static const Color _background = Color(0xFF2A0B0B);
  static const Color _text = Color(0xFFF2F2F4);
  static const Color _muted = Color(0xFFD9B7B7);
  static const Color _ember = Color(0xFFF05A24);
  static const Color _panel = Color(0x40000000);

  String _status = '';

  Future<void> _copy() async {
    await Clipboard.setData(
      ClipboardData(text: ErrorRecoveryPanel.reportFor(widget.details)),
    );
    if (mounted) setState(() => _status = 'Error copied.');
  }

  Future<void> _resetSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = Profiles.keyFor(
        kSettingsPrefsKey,
        profileId: Profiles.cachedActiveId,
      );
      await prefs.remove(key);
      // Phase-1 encryption migration marker goes with the document,
      // so a reset is not mistaken for a plaintext downgrade.
      await prefs.remove('oxe_migrated__$key');
      if (mounted)
        setState(() => _status = 'Settings reset. Reload Oxide to apply.');
    } catch (_) {
      if (mounted)
        setState(
          () =>
              _status = 'Settings could not be reset. Close and reopen Oxide.',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _background,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Oxide hit a problem'.tr,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: _text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Copy the report, or reset the saved settings and reload.'.tr,
                style: TextStyle(fontSize: 14, color: _muted),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _panel,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  ErrorRecoveryPanel.reportFor(widget.details),
                  style: OxideTypography.monoSmall.copyWith(
                    color: _text,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _ember,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _copy,
                    child: Text('Copy error'.tr),
                  ),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: _text),
                    onPressed: _resetSettings,
                    child: Text('Reset settings'.tr),
                  ),
                  FilledButton.tonal(
                    onPressed: widget.onReload,
                    child: Text('Reload'.tr),
                  ),
                ],
              ),
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  _status,
                  style: const TextStyle(fontSize: 13, color: _muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
