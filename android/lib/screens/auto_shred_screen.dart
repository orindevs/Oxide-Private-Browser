import 'package:flutter/material.dart';
import '../services/app_language.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/auto_shred.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Auto-Shred Sites. When the last standard tab on a listed site closes, Oxide clears that site's
/// cookies, site storage and caches. Only sites on this list are affected. Off for every site until one is added.
class AutoShredScreen extends ConsumerStatefulWidget {
  const AutoShredScreen({super.key});

  @override
  ConsumerState<AutoShredScreen> createState() => _AutoShredScreenState();
}

class _AutoShredScreenState extends ConsumerState<AutoShredScreen> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final entry = autoShredEntry(_controller.text);
    if (entry == null) {
      setState(() => _error = 'Enter a web address, for example example.com.');
      return;
    }
    if (ref.read(settingsProvider).autoShredDomains.contains(entry)) {
      setState(() => _error = '$entry is already on the list.');
      return;
    }
    ref.read(settingsProvider.notifier).addAutoShredDomain(entry);
    _controller.clear();
    setState(() => _error = null);
    OxideToast.show(
      context,
      'Oxide will clear $entry when its last tab closes.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final domains = ref.watch(
      settingsProvider.select((s) => s.autoShredDomains),
    );
    return SubScreen(
      title: 'Auto-Shred Sites',
      subtitle:
          'When the last tab on a listed site closes, Oxide clears that site\'s cookies and saved data. '
          'Sites not on this list are not affected. Undo still brings a closed tab back before its data is cleared.',
      children: [
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _controller,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    inputFormatters: [
                      FilteringTextInputFormatter.singleLineFormatter,
                    ],
                    onSubmitted: (_) => _add(),
                    decoration: dialogDeco('example.com'),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: OxideColors.statusBurn,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _add,
                      child: Text(
                        'Add site'.tr,
                        style: TextStyle(
                          color: OxideColors.accentPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const GroupLabel('Sites'),
        if (domains.isEmpty)
          const CardBlock(
            children: [
              OxideEmptyState(
                compact: true,
                icon: 'eraser',
                title: 'No sites on the list',
                message:
                    'Add a site above and its cookies and saved '
                    'data are cleared when its last tab closes.',
              ),
            ],
          )
        else
          CardBlock(
            children: [
              for (var i = 0; i < domains.length; i++) ...[
                if (i > 0) const DividerLine(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          domains[i],
                          style: OxideTypography.settingTitle,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove ${domains[i]}',
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          ref
                              .read(settingsProvider.notifier)
                              .removeAutoShredDomain(domains[i]);
                        },
                        icon: OxideIcon(
                          'trash',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }
}
