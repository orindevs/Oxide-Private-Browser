import 'dart:async';

import 'package:flutter/material.dart';

import '../services/diagnostic_console.dart';
import '../services/platform_service.dart';
import '../theme/oxide_typography.dart';

/// Live Overlay HUD: three lines of recent navigation and error events, drawn over the app while
/// testing. It never takes touches (IgnorePointer), and it polls the native log only while it is switched on.
/// Off by default. Mounted once, above the app's Navigator, in main.dart.
class DebugHudOverlay extends StatefulWidget {
  const DebugHudOverlay({super.key});

  @override
  State<DebugHudOverlay> createState() => _DebugHudOverlayState();
}

class _DebugHudOverlayState extends State<DebugHudOverlay> {
  static const int _rows = 3;
  Timer? _timer;
  List<String> _lines = const [];

  @override
  void initState() {
    super.initState();
    debugHudEnabled.addListener(_onToggle);
    if (debugHudEnabled.value) _start();
  }

  @override
  void dispose() {
    debugHudEnabled.removeListener(_onToggle);
    _timer?.cancel();
    super.dispose();
  }

  void _onToggle() {
    _timer?.cancel();
    _timer = null;
    if (debugHudEnabled.value) {
      _start();
    } else if (mounted) {
      setState(() => _lines = const []);
    }
    if (mounted) setState(() {});
  }

  void _start() {
    unawaited(_poll());
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) => unawaited(_poll()));
  }

  Future<void> _poll() async {
    final r = await PlatformService.instance.getDebugLogs(limit: 200);
    final raw = r['lines'];
    final all = raw is List ? raw.map((e) => '$e').toList() : <String>[];
    if (!mounted || !debugHudEnabled.value) return;
    setState(() => _lines = hudLines(all, count: _rows));
  }

  @override
  Widget build(BuildContext context) {
    // Not a Positioned while off: an empty, non-hit-testing box. Positioned only when it shows.
    if (!debugHudEnabled.value) return const IgnorePointer(child: SizedBox.shrink());
    final rows = List<String>.generate(
      _rows,
      (i) => i < _lines.length ? _lines[i] : '',
    );
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 2,
      left: 6,
      right: 6,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xD9000000),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final line in rows)
                Text(
                  line.isEmpty ? ' ' : line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OxideTypography.monoSmall.copyWith(
                    fontSize: 10,
                    height: 1.3,
                    color: Colors.white,
                    decoration: TextDecoration.none,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
