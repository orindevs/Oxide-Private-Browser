import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';

/// Normalises typed/pasted input to a bare host, or null when it is not
/// a valid host. Accepts a full address (scheme, path, query, port and
/// a trailing dot are stripped) so pasting a page address works.
String? normalizeSiteHost(String input) {
  var host = input.trim().toLowerCase();
  host = host.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
  host = host.split('/').first.split('?').first.split('#').first;
  if (host.contains('@')) host = host.split('@').last;
  host = host.split(':').first;
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty || host.length > 253) return null;
  final labels = host.split('.');
  if (labels.length < 2) return null;
  for (final label in labels) {
    if (label.isEmpty || label.length > 63) return null;
    if (!RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$').hasMatch(label)) {
      return null;
    }
  }
  // Top-level label: letters only, at least two (rejects bare IPs here,
  // which per-site permission overrides are not keyed by).
  if (!RegExp(r'^[a-z]{2,}$').hasMatch(labels.last)) return null;
  return host;
}

/// Add site: ember-glass dialog with live validation. Pops with the
/// normalised host, or null when cancelled.
class AddSiteDialog extends StatefulWidget {
  const AddSiteDialog({super.key});

  @override
  State<AddSiteDialog> createState() => _AddSiteDialogState();
}

class _AddSiteDialogState extends State<AddSiteDialog> {
  final _ctrl = TextEditingController();
  bool _touched = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String? get _host => normalizeSiteHost(_ctrl.text);
  bool get _showError =>
      _touched && _ctrl.text.trim().isNotEmpty && _host == null;

  void _submit() {
    final host = _host;
    if (host == null) {
      setState(() => _touched = true);
      HapticFeedback.selectionClick();
      return;
    }
    Navigator.pop(context, host);
  }

  @override
  Widget build(BuildContext context) {
    final valid = _host != null;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.fromLTRB(20, 24, 20, 24 + keyboard),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: OxideGlassBox(
          radius: 24,
          active: true,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Material(
            type: MaterialType.transparency,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: OxideColors.accentPrimary.withValues(
                            alpha: 0.16,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: OxideColors.accentPrimary.withValues(
                              alpha: 0.35,
                            ),
                          ),
                        ),
                        child: OxideIcon(
                          'globe',
                          size: 20,
                          color: OxideColors.accentPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Add site'.tr,
                              style: OxideTypography.screenHeader,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Override permissions for one host'.tr,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 12,
                                color: OxideColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  TextField(
                    controller: _ctrl,
                    autofocus: true,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: const [AutofillHints.url],
                    inputFormatters: [
                      FilteringTextInputFormatter.singleLineFormatter,
                      FilteringTextInputFormatter.deny(RegExp(r'\s')),
                    ],
                    onChanged: (_) => setState(() => _touched = true),
                    onSubmitted: (_) => _submit(),
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 15,
                      color: OxideColors.textPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: 'example.com',
                      hintStyle: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 15,
                        color: OxideColors.textSecondary,
                      ),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(13),
                        child: OxideIcon(
                          'globe',
                          size: 18,
                          color: _showError
                              ? OxideColors.statusBurn
                              : OxideColors.textSecondary,
                        ),
                      ),
                      suffixIcon: valid
                          ? const Padding(
                              padding: EdgeInsets.all(13),
                              child: OxideIcon(
                                'check_circle',
                                size: 18,
                                color: OxideColors.statusSuccess,
                              ),
                            )
                          : null,
                      filled: true,
                      fillColor: OxideColors.surfaceCard.withValues(
                        alpha: 0.55,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: _showError
                              ? OxideColors.statusBurn
                              : OxideColors.borderSubtle,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: _showError
                              ? OxideColors.statusBurn
                              : OxideColors.accentPrimary,
                          width: 1.4,
                        ),
                      ),
                    ),
                  ),
                  // Reserved line: error/helper never shifts the buttons.
                  SizedBox(
                    height: 28,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _showError ? 'Enter a host such as example.com'.tr : '',
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          color: OxideColors.statusBurn,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                        ),
                        child: Text(
                          'Cancel'.tr,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            color: OxideColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: valid ? _submit : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: OxideColors.accentPrimary,
                          disabledBackgroundColor: OxideColors.surfaceCard
                              .withValues(alpha: 0.6),
                          foregroundColor: OxideColors.onAccent,
                          disabledForegroundColor: OxideColors.textSecondary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          'Next'.tr,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
