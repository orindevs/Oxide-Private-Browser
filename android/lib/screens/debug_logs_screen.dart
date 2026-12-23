import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../services/diagnostic_console.dart';
import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/settings_kit.dart';
import '../widgets/oxide_toast.dart';

/// Amber for slow and warning rows (OxideColors.statusSlow). Red for errors is OxideColors.statusBurn.

/// Diagnostic console (; expanded). The owner has no PC for adb, so the logs are read here,
/// copied, or shared as a .txt file. The top card shows the live engine snapshot, refreshed once a second.
/// Zero-PII: lines come from DebugLog, which removes URLs and host names. Private and Tor lines are kept in memory
/// only. Remove this screen, DebugLog.kt, DiagnosticSnapshot.kt, lib/services/diagnostic_console.dart
/// and the menu entry when no longer needed.
class DebugLogsScreen extends ConsumerStatefulWidget {
  const DebugLogsScreen({super.key});

  @override
  ConsumerState<DebugLogsScreen> createState() => _DebugLogsScreenState();
}

class _DebugLogsScreenState extends ConsumerState<DebugLogsScreen> {
  List<String> _lines = const [];
  Map<String, dynamic> _snap = const {};
  bool _loading = true;
  LogFilter _filter = LogFilter.all;
  String _query = '';
  bool _autoScroll = true;
  final TextEditingController _search = TextEditingController();
  final ScrollController _scroll = ScrollController();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final results = await Future.wait([
      PlatformService.instance.getDebugLogs(),
      PlatformService.instance.getDiagnosticSnapshot(),
    ]);
    if (!mounted) return;
    final raw = results[0]['lines'];
    setState(() {
      _lines = raw is List ? raw.map((e) => '$e').toList() : <String>[];
      _snap = results[1];
      _loading = false;
    });
    _followBottom();
  }

  /// Auto-scroll: after each change, the newest line is in view.
  void _followBottom() {
    if (!_autoScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _clear() async {
    await PlatformService.instance.clearDebugLogs();
    await _refresh();
  }

  String _report() {
    final tab = ref.read(browserProvider).activeTab;
    return buildReport(
      snapshot: _snap,
      lines: _lines,
      tabLoading: tab?.isLoading,
      tabProgress: tab?.progress,
    );
  }

  void _copyReport() {
    Clipboard.setData(ClipboardData(text: _report()));
    OxideToast.show(context, 'Report copied');
  }

  Future<void> _share() async {
    final bytes = Uint8List.fromList(utf8.encode(_report()));
    // XFile.fromData ignores its name off the web, so the file name is set with fileNameOverrides.
    await Share.shareXFiles(
      [XFile.fromData(bytes, mimeType: 'text/plain')],
      fileNameOverrides: const ['oxide-debug-logs.txt'],
      subject: 'Oxide debug logs',
    );
  }

  Widget _button(String label, VoidCallback? onTap) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: OxideColors.textPrimary,
        side: BorderSide(color: OxideColors.borderSubtle),
      ),
      child: Text(label, style: OxideTypography.button),
    );
  }

  Widget _snapshotCard() {
    final tab = ref.watch(browserProvider).activeTab;
    final rows = snapshotRows(
      _snap,
      tabLoading: tab?.isLoading,
      tabProgress: tab?.progress,
    );
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.all(10),
      decoration: OxideGlass.cardDecoration(context, radius: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Live snapshot', style: OxideTypography.settingTitle),
          const SizedBox(height: 4),
          // Two columns keep the card short, so the log list keeps most of the screen.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _rowColumn(rows.take(5))),
              const SizedBox(width: 10),
              Expanded(child: _rowColumn(rows.skip(5))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _rowColumn(Iterable<String> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final row in rows)
        Text(
          row,
          style: OxideTypography.monoSmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
    ],
  );

  Color _rowColor(LineSeverity severity) => switch (severity) {
    LineSeverity.error => OxideColors.statusBurn,
    LineSeverity.slow => OxideColors.statusSlow,
    LineSeverity.normal => OxideColors.textSecondary,
  };

  @override
  Widget build(BuildContext context) {
    final shown = filterLines(_lines, filter: _filter, query: _query);
    final tab = ref.watch(browserProvider).activeTab;
    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      body: SettingsGlassBackground(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
                child: OxideGlassBox(
                  radius: 20,
                  padding: const EdgeInsetsDirectional.fromSTEB(4, 2, 12, 2),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: OxideIcon(
                          'back',
                          color: OxideColors.textPrimary,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Debug logs',
                          style: OxideTypography.screenHeader,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // The fixed-height controls live in their own scrollable area between the
              // title and the log list, so with the keyboard open, in landscape, or at large
              // font scale they scroll instead of overflowing the Column and burying the
              // search field and logs. Flexible (loose) keeps the natural height when there
              // is room, leaving the rest to the log list.
              Flexible(
                flex: 5,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      // The CNAME check toggle for testing. Same setting as Settings > Oxide Shields.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                        child: ToggleRow(
                          title: 'CNAME check (debug)',
                          subtitle: 'Off by default. Skipped on Tor and Private tabs. Uses DoH when encrypted DNS is on. 300 ms cap, then allowed.',
                          value: ref.watch(settingsProvider).blockCnameCloaking,
                          onChanged: ref
                              .read(settingsProvider.notifier)
                              .setBlockCnameCloaking,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Temporary. Kept on this phone until you clear it. Keeps the last 100 lines. '
                            'Web addresses are never recorded. Private and Tor events stay in memory only. '
                            'Gecko lines (logcat warnings) are memory only, the newest 200.',
                            style: OxideTypography.settingSubtitle,
                          ),
                        ),
                      ),
                      _snapshotCard(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _button(
                              'Copy Full Report',
                              _lines.isEmpty ? null : _copyReport,
                            ),
                            _button(
                              'Share .txt',
                              _lines.isEmpty ? null : () => unawaited(_share()),
                            ),
                            _button(
                              'Clear',
                              _lines.isEmpty ? null : () => unawaited(_clear()),
                            ),
                            _button('Refresh', () => unawaited(_refresh())),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final f in LogFilter.values)
                              FilterChip(
                                label: Text(
                                  f.label,
                                  style: OxideTypography.caption,
                                ),
                                selected: _filter == f,
                                onSelected: (_) => setState(() {
                                  _filter = f;
                                  _followBottom();
                                }),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                        child: TextField(
                          controller: _search,
                          onChanged: (v) => setState(() => _query = v),
                          style: OxideTypography.body,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'Search logs',
                            prefixIcon: Padding(
                              padding: const EdgeInsets.all(12),
                              child: OxideIcon(
                                'search',
                                color: OxideColors.textSecondary,
                                size: 18,
                              ),
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: SwitchListTile.adaptive(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              title: Text(
                                'Auto-scroll',
                                style: OxideTypography.settingTitle,
                              ),
                              value: _autoScroll,
                              onChanged: (v) => setState(() {
                                _autoScroll = v;
                                _followBottom();
                              }),
                            ),
                          ),
                          Expanded(
                            child: ValueListenableBuilder<bool>(
                              valueListenable: debugHudEnabled,
                              builder: (context, on, _) =>
                                  SwitchListTile.adaptive(
                                    dense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    title: Text(
                                      'Live Overlay HUD',
                                      style: OxideTypography.settingTitle,
                                    ),
                                    subtitle: Text(
                                      '3 lines of nav and errors',
                                      style: OxideTypography.settingSubtitle,
                                    ),
                                    value: on,
                                    onChanged: (v) => debugHudEnabled.value = v,
                                  ),
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _loading
                                ? 'Loading...'
                                : '${_lines.length} lines, showing ${shown.length}'
                                      '${tab == null ? '' : ' · active tab ${tab.isLoading ? 'loading' : 'idle'}'}',
                            style: OxideTypography.caption,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Container(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  padding: const EdgeInsets.all(8),
                  width: double.infinity,
                  decoration: OxideGlass.cardDecoration(context, radius: 12),
                  child: shown.isEmpty
                      ? Center(
                          child: Text(
                            _loading
                                ? ''
                                : _lines.isEmpty
                                ? 'No log lines yet. Open a page to see its load time.'
                                : 'No lines match this filter.',
                            style: OxideTypography.body,
                            textAlign: TextAlign.center,
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          itemCount: shown.length,
                          itemBuilder: (context, i) {
                            final line = shown[i];
                            return SelectableText(
                              line,
                              style: OxideTypography.monoSmall.copyWith(
                                color: _rowColor(severityOf(line)),
                              ),
                            );
                          },
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
