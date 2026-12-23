// Downloads manager: the settings that used to sit at the top of the Downloads page.
// Opened from the ⚙️ button on the Downloads screen and from Settings > Downloads.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/settings_kit.dart';

class DownloadSettingsScreen extends ConsumerWidget {
  const DownloadSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final custom = s.downloadLocation.startsWith('content://');
    return SubScreen(
      title: 'Download Settings',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title: 'Download Location',
              subtitle: custom
                  ? 'Custom folder (SAF)'
                  : 'Downloads/Oxide (default)',
              iconName: 'folder',
              onTap: () async {
                final res = await PlatformService.instance.pickDestination(
                  'tree',
                );
                if (!context.mounted) return;
                if (res['ok'] == true && res['uri'] is String) {
                  n.setDownloadLocation(res['uri'] as String);
                }
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Ask Where to Save Each File',
              value: s.askWhereToSave,
              onChanged: n.setAskWhereToSave,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Strip EXIF & GPS Metadata from Downloaded Images',
              value: s.stripExif,
              onChanged: n.setStripExif,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Wi-Fi Only for Large Downloads (>50 MB)',
              // Unknown-size downloads wait too (their size cannot be
              // proven small), and losing Wi-Fi mid-download pauses into the
              // same waiting state instead of continuing on mobile data.
              subtitle:
                  'Downloads over 50 MB, and downloads whose size is unknown, '
                  'wait for Wi-Fi. If Wi-Fi is lost mid-download, it pauses and '
                  'waits for Wi-Fi instead of using mobile data.',
              value: s.wifiOnlyLargeDownloads,
              onChanged: n.setWifiOnlyLargeDownloads,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Parallel Multi-Segment Downloader',
              value: s.parallelDownloader,
              onChanged: n.setParallelDownloader,
            ),
          ],
        ),
        const SizedBox(height: 16),
        CardBlock(
          children: [
            ToggleRow(
              iconName: 'shield_check',
              title: 'Check Downloads with VirusTotal',
              subtitle:
                  'Off by default. Finished downloads are held back '
                  'and only the file fingerprint (SHA-256) is '
                  'sent to VirusTotal with your own API key — never the '
                  'file itself. Clean files save automatically, malicious '
                  'files are blocked and deleted, and unknown or '
                  'suspicious files ask before saving. Skipped for Tor '
                  'downloads.',
              value: s.virusTotalEnabled,
              onChanged: n.setVirusTotalEnabled,
            ),
            const DividerLine(),
            ActionRow(
              title: 'VirusTotal API Key',
              subtitle: s.virusTotalApiKey.isEmpty
                  ? 'Not set. Free key from virustotal.com'
                  : 'Set (stored on this phone only)',
              iconName: 'key',
              onTap: () async {
                final ctrl = TextEditingController(text: s.virusTotalApiKey);
                final v = await showDialog<String>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    backgroundColor: OxideColors.surfaceElevated,
                    shape: oxideDialogShape,
                    title: Text(
                      'VirusTotal API key',
                      style: OxideTypography.screenHeader,
                    ),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Only the SHA-256 fingerprint of each download '
                          'is sent to VirusTotal, with this key — never '
                          'the file itself. The key is stored on this '
                          'phone only.',
                          style: OxideTypography.settingSubtitle,
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: ctrl,
                          obscureText: true,
                          autofocus: true,
                          style: TextStyle(
                            color: OxideColors.textPrimary,
                            fontFamily: OxideTypography.ui,
                            fontSize: 14,
                          ),
                          decoration: dialogDeco('Paste your API key'),
                        ),
                      ],
                    ),
                    actions: [
                      dialogCancelButton(ctx),
                      dialogActionButton(
                        'Save',
                        () => Navigator.pop(ctx, ctrl.text),
                      ),
                    ],
                  ),
                );
                if (v != null) n.setVirusTotalApiKey(v);
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Route Tor Tab Downloads Through Tor Proxy',
              subtitle: s.downloadViaTor
                  ? 'Downloads from Tor tabs use Tor. Your real IP is never used.'
                  : 'Off: downloads from Tor tabs are refused. They never go direct.',
              value: s.downloadViaTor,
              onChanged: n.setDownloadViaTor,
            ),
          ],
        ),
      ],
    );
  }
}
