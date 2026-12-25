import 'package:flutter/material.dart';
import '../services/app_language.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/login_capture.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Never Saved Sites. Oxide never offers to save a login typed on these sites.
/// Autofill still works there, and saved logins are not changed.
class NeverSaveScreen extends ConsumerStatefulWidget {
  const NeverSaveScreen({super.key});

  @override
  ConsumerState<NeverSaveScreen> createState() => _NeverSaveScreenState();
}

class _NeverSaveScreenState extends ConsumerState<NeverSaveScreen> {
  /// (display side): legacy entries may repeat one site as a bare
  /// host, a `www.` host and/or an origin key (`https://host`). They are one
  /// site to [LoginCapture.isNeverSaved], so show one row per site, labelled
  /// by host; removing the row removes every stored spelling of it.
  static String _displayHost(String site) {
    var host = site.trim().toLowerCase();
    for (final scheme in const ['https://', 'http://']) {
      if (host.startsWith(scheme)) host = host.substring(scheme.length);
    }
    host = host.split('/').first;
    if (host.startsWith('www.')) host = host.substring(4);
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final site = LoginCapture.siteFromInput(_controller.text);
    if (site == null) {
      setState(() => _error = 'Enter a web address, for example example.com.');
      return;
    }
    if (LoginCapture.isNeverSaved(
      site,
      ref.read(settingsProvider).neverSaveSites,
    )) {
      setState(() => _error = '$site is already on the list.');
      return;
    }
    ref.read(settingsProvider.notifier).addNeverSaveSite(site);
    _controller.clear();
    setState(() => _error = null);
    OxideToast.show(context, 'Oxide will not offer to save logins for $site.');
  }

  @override
  Widget build(BuildContext context) {
    final stored = ref.watch(settingsProvider.select((s) => s.neverSaveSites));
    final byHost = <String, List<String>>{};
    for (final site in stored) {
      byHost.putIfAbsent(_displayHost(site), () => []).add(site);
    }
    final sites = byHost.keys.toList();
    return SubScreen(
      title: 'Never Saved Sites',
      subtitle: 'Oxide will not offer to save logins typed on these sites. Autofill still works there, and saved logins are not changed.',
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
        if (sites.isEmpty)
          const CardBlock(
            children: [
              OxideEmptyState(
                compact: true,
                icon: 'key',
                title: 'No sites on the list',
                message:
                    'Add a site above and Oxide will not offer to '
                    'save logins typed there.',
              ),
            ],
          )
        else
          CardBlock(
            children: [
              for (var i = 0; i < sites.length; i++) ...[
                if (i > 0) const DividerLine(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          sites[i],
                          style: OxideTypography.settingTitle,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove ${sites[i]}',
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          final notifier = ref.read(settingsProvider.notifier);
                          for (final spelling in byHost[sites[i]]!) {
                            notifier.removeNeverSaveSite(spelling);
                          }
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
