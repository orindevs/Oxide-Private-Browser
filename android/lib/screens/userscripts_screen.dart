// Userscripts (.user.js) install from a file on the phone.
// Moved out of settings_screen.dart on so the Extensions & Add-ons screen can open it.
import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../state/webview_provider.dart';
import '../services/userscripts.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

// 8.9 / 8.10 Userscripts (file only)
class UserscriptsScreen extends ConsumerStatefulWidget {
  const UserscriptsScreen({super.key});
  @override
  ConsumerState<UserscriptsScreen> createState() => _UserscriptsScreenState();
}

class _UserscriptsScreenState extends ConsumerState<UserscriptsScreen> {
  // One install at a time, claimed before the picker opens.
  bool _installing = false;

  static String _reasonText(String code) => switch (code) {
    'no_header' =>
      'This file has no userscript header (a // ==UserScript== block).',
    'no_name' => 'The header has no @name line.',
    'no_match' => 'The header has no @match or @include line, so the script would never run.',
    'too_large' => 'That script is larger than 512 KB.',
    'too_many' => 'You can keep up to 20 userscripts. Remove one first.',
    // An @exclude/@exclude-match the engine cannot register.
    'bad_exclude' => 'A @exclude or @exclude-match line in this script is not a pattern Oxide can use, so it was not installed.',
    _ => 'Could not install that script.',
  };

  /// Registered scripts cannot be injected into pages that are
  /// already open, so offer to reload them instead of implying it is live.
  void _appliesOnReload(String message) {
    final tabs = ref
        .read(browserProvider)
        .tabs
        .where(
          (t) => t.url.startsWith('http://') || t.url.startsWith('https://'),
        )
        .toList();
    if (tabs.isEmpty) {
      OxideToast.show(context, message);
      return;
    }
    OxideToast.show(
      context,
      '$message Applies on reload.',
      actionLabel: 'Reload tabs',
      onAction: () {
        final manager = ref.read(webViewManagerProvider);
        for (final t in tabs) {
          manager.reload(t.id).ignore();
        }
      },
    );
  }

  Future<void> _install() async {
    if (_installing) return;
    setState(() => _installing = true);
    try {
      await _installOnce();
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _installOnce() async {
    final pick = await PlatformService.instance.pickDestination(
      'open',
      mimeType: '*/*',
    );
    if (pick['ok'] != true || pick['uri'] is! String || !mounted) return;
    final read = await PlatformService.instance.readTextFromUri(
      pick['uri'] as String,
    );
    if (!mounted) return;
    if (read['ok'] != true || read['text'] is! String) {
      OxideToast.show(
        context,
        read['reason'] == 'too_large'
            ? 'That file is larger than 5 MB.'
            : 'Could not read that file.',
      );
      return;
    }
    final code = read['text'] as String;
    final UserscriptHeader header;
    try {
      header = UserscriptHeader.parse(code);
    } on FormatException catch (e) {
      OxideToast.show(context, _reasonText(e.message));
      return;
    }
    if (code.length > UserscriptMatch.maxBytes) {
      OxideToast.show(context, _reasonText('too_large'));
      return;
    }
    final allPatterns = [...header.matches, ...header.includes];
    final runsOn = allPatterns.join('\n');
    final broad = allPatterns.any(
      (p) =>
          p.contains('*://*') ||
          p.contains('://*/') ||
          p == '<all_urls>' ||
          p.startsWith('*'),
    );
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Install {0}?'.trf([header.name]),
          style: OxideTypography.screenHeader,
        ),
        content: SingleChildScrollView(
          child: Text(
            [
              if (header.version.isNotEmpty)
                'Version {0}'.trf([header.version]),
              'Runs on {0} site pattern(s):'.trf([allPatterns.length]),
              runsOn,
              if (broad)
                'Warning: this script can run on many or all websites.'.tr,
              'Userscripts run inside web pages and can read what they show. Install only scripts you trust. They never run on private or onion tabs.'
                  .tr,
            ].join('\n\n'),
            style: OxideTypography.settingSubtitle,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Install'.tr),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final err = await UserscriptStore.install(
      code,
      id: DateTime.now().microsecondsSinceEpoch,
    );
    if (!mounted) return;
    if (err != null) {
      OxideToast.show(context, _reasonText(err));
      return;
    }
    ref.read(webViewManagerProvider).applyUserscripts();
    setState(() {});
    _appliesOnReload('Installed ${header.name}.');
  }

  @override
  Widget build(BuildContext context) {
    final scripts = UserscriptStore.current;
    return SubScreen(
      title: 'Userscripts',
      subtitle: 'Small add-on files for web pages. Only from a file you pick.',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title: _installing ? 'Installing…' : 'Install From File',
              subtitle: 'Pick a .user.js file on this phone',
              iconName: 'plus',
              onTap: () => _install(),
            ),
          ],
        ),
        if (scripts.isEmpty) ...[
          const SizedBox(height: 16),
          const CardBlock(
            children: [
              OxideEmptyState(
                compact: true,
                icon: 'code',
                title: 'No userscripts installed',
                message:
                    'Install a .user.js file above. Scripts run '
                    'only on the sites they match.',
              ),
            ],
          ),
        ] else ...[
          const GroupLabel('Installed'),
          CardBlock(
            children: [
              for (final (i, sc) in scripts.indexed) ...[
                if (i > 0) const DividerLine(),
                ToggleRow(
                  title: sc.name,
                  subtitle: [
                    if (sc.version.isNotEmpty) 'v${sc.version}',
                    if ((sc.matches.isNotEmpty ? sc.matches : sc.includes)
                        .isNotEmpty)
                      (sc.matches.isNotEmpty ? sc.matches : sc.includes).first,
                  ].join(' · '),
                  value: sc.enabled,
                  onChanged: (v) async {
                    await UserscriptStore.setEnabled(sc.id, v);
                    ref.read(webViewManagerProvider).applyUserscripts();
                    if (mounted) {
                      setState(() {});
                      _appliesOnReload('${sc.name} ${v ? 'on' : 'off'}.');
                    }
                  },
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Remove ${sc.name}',
                  titleColor: OxideColors.statusBurn,
                  iconName: 'trash',
                  onTap: () async {
                    await UserscriptStore.remove(sc.id);
                    ref.read(webViewManagerProvider).applyUserscripts();
                    if (mounted) {
                      setState(() {});
                      _appliesOnReload('Removed ${sc.name}.');
                    }
                  },
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}
