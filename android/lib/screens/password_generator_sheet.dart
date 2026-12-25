import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../services/clipboard_wiper.dart';
import '../services/password_generator.dart';
import '../services/pwned_passwords.dart';
import '../state/tor_provider.dart';
import '../widgets/oxide_glass.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Opens the password generator. Nothing is saved here. The user copies the
/// password and pastes it where they need it, and the clipboard is cleared after 30 seconds.
Future<void> showPasswordGenerator(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _PasswordGeneratorSheet(),
  );
}

class _PasswordGeneratorSheet extends StatefulWidget {
  const _PasswordGeneratorSheet();

  @override
  State<_PasswordGeneratorSheet> createState() =>
      _PasswordGeneratorSheetState();
}

class _PasswordGeneratorSheetState extends State<_PasswordGeneratorSheet> {
  PasswordOptions _opts = const PasswordOptions();
  late String _password = PasswordGenerator.generate(_opts);
  bool _copied = false;
  String? _pwnedResult;
  bool _checking = false;

  Future<void> _checkPwned() async {
    // The breach check connects directly, outside Tor: refuse while
    // Tor is in any phase but off, or the direct request would reveal
    // the real IP (same rule as the vault health check). Fails closed
    // if the Tor state cannot be read.
    var torBlocks = true;
    try {
      torBlocks =
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(torProvider).phase !=
          TorPhase.off;
    } catch (_) {}
    if (torBlocks) {
      setState(() {
        _checking = false;
        _pwnedResult = 'Tor is on, so the breach check was not run. It would reveal your real IP. Turn Tor off to check.'
            .tr;
      });
      return;
    }
    setState(() {
      _checking = true;
      _pwnedResult = null;
    });
    try {
      final count = await PwnedPasswords().check(_password);
      if (!mounted) return;
      setState(() {
        _checking = false;
        _pwnedResult = count == 0
            ? 'Not found in known breaches. Only a short scrambled code was sent, never the password.'
                  .tr
            : count == 1
            ? 'Seen 1 time in breaches — generate another.'.tr
            : 'Seen {0} times in breaches — generate another.'.trf([count]);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _pwnedResult = 'Could not check right now. Nothing was sent except a short scrambled code.'
            .tr;
      });
    }
  }

  void _regenerate() {
    setState(() {
      _pwnedResult = null;
      _password = PasswordGenerator.generate(_opts);
      _copied = false;
    });
  }

  void _change(PasswordOptions next) {
    _opts = next;
    _regenerate();
  }

  Future<void> _copy() async {
    await ClipboardWiper.copySecret(_password);
    if (!mounted) return;
    setState(() => _copied = true);
    OxideToast.show(
      context,
      'Password copied. The clipboard clears in 30 seconds.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom =
        MediaQuery.of(context).viewInsets.bottom +
        MediaQuery.of(context).padding.bottom;
    return Container(
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: OxideSheetDragHandle(onDismiss: () => Navigator.of(context).pop())),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Password generator'.tr,
                    style: OxideTypography.screenHeader,
                  ),
                ),
                IconButton(
                  tooltip: 'Close'.tr,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: OxideIcon(
                    'close',
                    color: OxideColors.textSecondary,
                    size: 22,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
              decoration: OxideGlass.cardDecoration(context, radius: 12),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      _password,
                      style: OxideTypography.monoSmall.copyWith(
                        fontSize: 16,
                        letterSpacing: 0.4,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Generate another'.tr,
                    onPressed: _regenerate,
                    icon: OxideIcon(
                      'refresh',
                      color: OxideColors.textSecondary,
                      size: 20,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _copy,
              icon: OxideIcon('copy', color: OxideColors.bgCanvas, size: 18),
              label: Text(_copied ? 'Copy again'.tr : 'Copy password'.tr),
            ),
            const SizedBox(height: 6),
            Text(
              _copied
                  ? 'Copied. The clipboard is cleared after 30 seconds, unless you copy something else first.'
                        .tr
                  : 'Copied passwords are removed from the clipboard after 30 seconds.'
                        .tr,
              style: OxideTypography.settingSubtitle,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _checking ? null : _checkPwned,
              icon: OxideIcon(
                'shield_check',
                color: OxideColors.textSecondary,
                size: 18,
              ),
              label: Text(
                _checking
                    ? 'Checking…'.tr
                    : 'Check against breaches (Have I Been Pwned)'.tr,
              ),
            ),
            if (_pwnedResult != null) ...[
              const SizedBox(height: 6),
              Text(_pwnedResult!, style: OxideTypography.settingSubtitle),
            ],
            const SizedBox(height: 16),
            CardBlock(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Length'.tr,
                          style: OxideTypography.settingTitle,
                        ),
                      ),
                      Text(
                        '${_opts.length}',
                        style: OxideTypography.settingTitle,
                      ),
                    ],
                  ),
                ),
                Slider(
                  min: PasswordOptions.minLength.toDouble(),
                  max: PasswordOptions.maxLength.toDouble(),
                  divisions:
                      PasswordOptions.maxLength - PasswordOptions.minLength,
                  value: _opts.length.toDouble(),
                  label: '${_opts.length}',
                  onChanged: (v) => _change(_opts.copyWith(length: v.round())),
                ),
                const DividerLine(),
                ToggleRow(
                  title: 'Uppercase letters',
                  value: _opts.uppercase,
                  onChanged: (v) => _change(_opts.copyWith(uppercase: v)),
                ),
                const DividerLine(),
                ToggleRow(
                  title: 'Numbers',
                  value: _opts.numbers,
                  onChanged: (v) => _change(_opts.copyWith(numbers: v)),
                ),
                const DividerLine(),
                ToggleRow(
                  title: 'Symbols',
                  subtitle: 'Only symbols that most login forms accept.',
                  value: _opts.symbols,
                  onChanged: (v) => _change(_opts.copyWith(symbols: v)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
