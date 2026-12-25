import 'dart:convert';
import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/batch_b_models.dart';
import '../models/tab_model.dart';
import '../services/batch_b_logic.dart';
import '../services/identity_shield.dart';
import '../services/data_store.dart';
import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/webview_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

String _ago(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

Widget _searchBox(
  BuildContext context,
  TextEditingController controller,
  String hint,
  VoidCallback onChanged,
) {
  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: OxideGlass.cardDecoration(context, radius: 12),
    child: Row(
      children: [
        OxideIcon('search', size: 18, color: OxideColors.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: controller,
            onChanged: (_) => onChanged(),
            style: TextStyle(
              color: OxideColors.textPrimary,
              fontSize: 14,
              fontFamily: OxideTypography.ui,
            ),
            decoration: InputDecoration(
              border: InputBorder.none,
              hintText: hint,
              hintStyle: TextStyle(color: OxideColors.textMuted),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Archived tabs: standard tabs the user archived from the tab
/// grid. Search, restore (opens a fresh standard tab, in its container),
/// delete, or clear all. Stored only on this device.
class ArchivedTabsScreen extends ConsumerStatefulWidget {
  const ArchivedTabsScreen({super.key, this.onRestored});

  /// Called after a restore, so the tab grid underneath can close.
  final VoidCallback? onRestored;

  @override
  ConsumerState<ArchivedTabsScreen> createState() => _ArchivedTabsScreenState();
}

class _ArchivedTabsScreenState extends ConsumerState<ArchivedTabsScreen> {
  List<ArchivedTab> _items = const [];
  bool _loaded = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final items = await DataStore.archivedTabs();
    if (!mounted) return;
    setState(() {
      _items = items;
      _loaded = true;
    });
  }

  Future<void> _restore(ArchivedTab item) async {
    final removed = await DataStore.removeArchivedTab(item.url);
    if (!mounted) return;
    if (!removed) {
      OxideToast.show(context, 'Could not restore that tab.');
      return;
    }
    ref
        .read(browserProvider.notifier)
        .createTab(
          kind: TabKind.standard,
          url: item.url,
          containerSlot: item.containerSlot,
        );
    Navigator.of(context).pop();
    widget.onRestored?.call();
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim();
    final visible = [
      for (final i in _items)
        if (i.matches(q)) i,
    ];
    return SubScreen(
      title: 'Archived Tabs',
      subtitle: 'Closed tabs kept on this device. Tap to reopen.',
      children: [
        _searchBox(
          context,
          _search,
          'Search archived tabs',
          () => setState(() {}),
        ),
        if (!_loaded)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (visible.isEmpty)
          CardBlock(
            children: [
              OxideEmptyState(
                compact: true,
                icon: _items.isEmpty ? 'archive' : 'search',
                title: _items.isEmpty
                    ? 'No archived tabs'
                    : 'No archived tabs match your search.',
                message: _items.isEmpty
                    ? 'Long-press a tab in the tab grid and choose '
                          'Archive tab, or archive inactive tabs.'
                    : 'Try a different search, or clear it to see '
                          'every archived tab.',
                actionLabel: _items.isEmpty ? null : 'Clear search',
                onAction: _items.isEmpty ? null : () => setState(_search.clear),
              ),
            ],
          )
        else
          CardBlock(
            children: [
              for (var i = 0; i < visible.length; i++) ...[
                if (i > 0) const DividerLine(),
                _row(visible[i]),
              ],
            ],
          ),
        if (_items.isNotEmpty) ...[
          const SizedBox(height: 16),
          CardBlock(
            children: [
              ActionRow(
                title: 'Delete all archived tabs',
                subtitle: '${_items.length} tabs',
                iconName: 'trash',
                titleColor: OxideColors.statusBurn,
                onTap: () async {
                  final ok = await DataStore.clearArchivedTabs();
                  await _reload();
                  if (mounted && !ok) {
                    OxideToast.show(context, 'Could not delete archived tabs.');
                  }
                },
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _row(ArchivedTab item) {
    return InkWell(
      onTap: () => _restore(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            OxideIcon('archive', size: 20, color: OxideColors.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title.isEmpty ? item.url : item.title,
                    style: OxideTypography.settingTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${item.host} · archived ${_ago(item.archivedAt)}',
                    style: OxideTypography.settingSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Delete archived tab'.tr,
              onPressed: () async {
                await DataStore.removeArchivedTab(item.url);
                await _reload();
              },
              icon: OxideIcon('close', size: 18, color: OxideColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

/// One local page archive: the saved text, shown as text only.
/// The stored HTML is never rendered (that would re-run the page and
/// re-contact trackers); it can be exported to a file instead.
class PageArchiveDetailScreen extends ConsumerWidget {
  const PageArchiveDetailScreen({super.key, required this.archive});

  final PageArchive archive;

  Future<void> _export(BuildContext context) async {
    final name = (archive.title.trim().isEmpty ? archive.host : archive.title)
        .replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]+'), ' ')
        .trim();
    final pick = await PlatformService.instance.pickDestination(
      'create',
      suggestedName: '${name.isEmpty ? 'page' : name}.html',
      mimeType: 'text/html',
    );
    if (pick['ok'] != true || pick['uri'] is! String) return;
    final res = await PlatformService.instance.writeTextToUri(
      pick['uri'] as String,
      archive.html,
    );
    if (context.mounted) {
      OxideToast.show(
        context,
        res['ok'] == true ? 'Archive exported.' : 'Export failed.',
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SubScreen(
      title: archive.title.isEmpty ? archive.host : archive.title,
      subtitle:
          '${archive.url}\nSaved ${_ago(archive.savedAt)} · on this device only',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title: 'Open original page',
              iconName: 'external_link',
              onTap: () {
                ref
                    .read(browserProvider.notifier)
                    .createTab(kind: TabKind.standard, url: archive.url);
                Navigator.of(context).popUntil((r) => r.isFirst);
              },
            ),
            const DividerLine(),
            ActionRow(
              title: 'Export saved HTML',
              subtitle: 'Scripts were stripped when this was saved',
              iconName: 'share',
              onTap: () => _export(context),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Delete archive',
              iconName: 'trash',
              titleColor: OxideColors.statusBurn,
              onTap: () async {
                final ok = await DataStore.removePageArchive(archive.id);
                if (!context.mounted) return;
                if (ok) {
                  Navigator.of(context).pop();
                } else {
                  OxideToast.show(context, 'Could not delete that archive.');
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: SelectableText(
            archive.text.isEmpty
                ? '(No text was saved for this page.)'
                : archive.text,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 14,
              height: 1.6,
              color: OxideColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Identity self-test: probes what a website can see, on the current
/// standard tab, and judges it against Identity Shield. Everything
/// runs and stays on this device.
class FingerprintSelfTestScreen extends ConsumerStatefulWidget {
  const FingerprintSelfTestScreen({super.key});

  @override
  ConsumerState<FingerprintSelfTestScreen> createState() =>
      _FingerprintSelfTestScreenState();
}

class _FingerprintSelfTestScreenState
    extends ConsumerState<FingerprintSelfTestScreen> {
  bool _running = false;
  String? _error;
  List<FpResult>? _results;
  String _testedHost = '';

  TabModel? get _testTab {
    final state = ref.read(browserProvider);
    final id = state.activeStandardTabId;
    for (final t in state.visibleStandardTabs) {
      if (t.id == id &&
          (t.url.startsWith('http://') || t.url.startsWith('https://'))) {
        return t;
      }
    }
    // Any open standard web tab will do; the probe reads page-visible values.
    for (final t in state.visibleStandardTabs) {
      if (t.url.startsWith('http://') || t.url.startsWith('https://')) return t;
    }
    return null;
  }

  Future<void> _run() async {
    final tab = _testTab;
    if (tab == null) return;
    setState(() {
      _running = true;
      _error = null;
      _results = null;
      _testedHost = tab.displayHost;
    });
    var raw = await ref
        .read(webViewManagerProvider)
        .runPageAction(tab.id, 'fingerprintProbe');
    if (raw == null) {
      // One retry: the content port may have been re-registering after
      // the page was covered by Settings.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (!mounted) return;
      raw = await ref
          .read(webViewManagerProvider)
          .runPageAction(tab.id, 'fingerprintProbe');
      if (!mounted) return;
    }
    if (!mounted) return;
    Map<String, String>? probe;
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          probe = {
            for (final e in decoded.entries) '${e.key}': '${e.value ?? ''}',
          };
        }
      } catch (_) {}
    }
    if (probe == null) {
      setState(() {
        _running = false;
        _error =
            'The probe could not run on ${tab.displayHost}. Reload the page '
            'and try again, or open a simple page such as example.com.';
      });
      return;
    }
    final s = ref.read(settingsProvider);
    final device = identityDeviceById(s.identityDeviceId);
    final screenW = s.identityScreenWidth > 0
        ? s.identityScreenWidth
        : device.screenWidth;
    final screenH = s.identityScreenHeight > 0
        ? s.identityScreenHeight
        : device.screenHeight;
    final dpr = s.identityScreenDpr > 0
        ? s.identityScreenDpr
        : device.devicePixelRatio;
    setState(() {
      _running = false;
      _results = evaluateFingerprintProbe(
        probe!,
        master: s.antiFingerprinting,
        canvas: s.fpCanvasNoise,
        webgl: s.fpWebglSpoof,
        fonts: s.fpFontProtection,
        hardware: s.fpHardwareNormalize,
        timezoneUtc: s.fpTimezoneUtc || s.fingerprintStrict,
        deviceModel: s.fpDeviceModel,
        expectedUserAgent: s.identityUaStyle == 'chrome'
            ? device.chromeUserAgent(kIdentityChromeVersion)
            : device.firefoxUserAgent(kIdentityGeckoVersion),
        expectedRenderer: s.identityUaStyle == 'chrome'
            ? device.webglRenderer
            : device.firefoxWebglRenderer,
        expectedVendor: s.identityUaStyle == 'chrome'
            ? device.webglVendor
            : device.firefoxWebglVendor,
        expectedCores: s.fpDeviceModel ? device.cores : 4,
        expectedMemoryGb: s.fpDeviceModel ? device.bucketedMemoryGb : 4,
        screen: s.fpScreen,
        expectedScreen:
            '$screenW×$screenH @${dpr == dpr.roundToDouble() ? dpr.toInt() : dpr}x',
        language: s.fpLanguage,
        expectedLanguage: s.identityLanguage,
        battery: s.fpBattery,
        hideExtensions: s.fpHideExtensions,
        navigatorDetails: s.fpNavigator,
        mediaDevices: s.fpMediaDevices,
        speechVoices: s.fpSpeechVoices,
      );
    });
  }

  String get _report {
    final lines = ['Oxide identity self-test on $_testedHost'];
    for (final r in _results ?? const <FpResult>[]) {
      lines.add('${r.name}: ${r.value} (${r.verdict.name})');
    }
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final tab = _testTab;
    final results = _results;
    final protectedCount =
        results?.where((r) => r.verdict == FpVerdict.protected).length ?? 0;
    final exposedCount =
        results?.where((r) => r.verdict == FpVerdict.exposed).length ?? 0;
    return SubScreen(
      title: 'Identity Self-Test',
      subtitle:
          'What a website can see about this phone, checked on this device. '
          'Nothing is sent anywhere.',
      children: [
        CardBlock(
          children: [
            if (tab == null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Open a website in a standard tab first, then run the '
                      'test. It reads the same details a site would see.',
                      style: OxideTypography.settingSubtitle,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        ref
                            .read(browserProvider.notifier)
                            .createTab(
                              kind: TabKind.standard,
                              url: 'https://example.com',
                            );
                        Navigator.of(context).popUntil((r) => r.isFirst);
                      },
                      child:  Text('Open example.com'.tr),
                    ),
                  ],
                ),
              )
            else
              ActionRow(
                title: _running ? 'Running…' : 'Run test on ${tab.displayHost}',
                subtitle: 'Screen, graphics, fonts, device details, timezone and more',
                iconName: 'fingerprint',
                trailing: _running
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                onTap: _running ? () {} : _run,
              ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          CardBlock(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_error!, style: OxideTypography.settingSubtitle),
              ),
            ],
          ),
        ],
        if (results != null) ...[
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '$protectedCount protected · $exposedCount exposed · '
              '${results.length - protectedCount - exposedCount} info',
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: exposedCount == 0
                    ? OxideColors.accentPrimary
                    : OxideColors.statusBurn,
              ),
            ),
          ),
          const SizedBox(height: 10),
          CardBlock(
            children: [
              for (var i = 0; i < results.length; i++) ...[
                if (i > 0) const DividerLine(),
                _resultRow(results[i]),
              ],
            ],
          ),
          const SizedBox(height: 16),
          CardBlock(
            children: [
              ActionRow(
                title: 'Copy report',
                subtitle: 'Contains the fingerprint values above',
                iconName: 'copy',
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: _report));
                  if (mounted) OxideToast.show(context, 'Report copied.');
                },
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _resultRow(FpResult r) {
    final (icon, color) = switch (r.verdict) {
      FpVerdict.protected => ('shield_check', OxideColors.accentPrimary),
      FpVerdict.exposed => ('triangle_alert', OxideColors.statusBurn),
      FpVerdict.info => ('info', OxideColors.textMuted),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OxideIcon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.name, style: OxideTypography.settingTitle),
                const SizedBox(height: 2),
                Text(
                  r.value,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    color: OxideColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(r.note, style: OxideTypography.settingSubtitle),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
