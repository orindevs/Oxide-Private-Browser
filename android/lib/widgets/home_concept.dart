import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';

/// Home concept v2 pieces: ember-sunset wallpaper scenes, the big thin
/// clock/greeting/date header, and a staggered reveal for Home sections.
/// Pure local paint — no image assets, no network, no fake data.

class _Scene {
  final List<Color> sky;
  final List<double> stops;
  final Color glow;
  final Color sun;
  final List<Color> hills;
  const _Scene(this.sky, this.stops, this.glow, this.sun, this.hills);
}

const _scenes = <String, _Scene>{
  'ember': _Scene(
    [
      Color(0xFF0D0C12),
      Color(0xFF1D1220),
      Color(0xFF3D1C1E),
      Color(0xFF7A3418),
      Color(0xFFC65A1E),
      Color(0xFF180D09),
    ],
    [0, .26, .44, .60, .72, 1],
    Color(0xFFFF8C3C),
    Color(0xFFFFB066),
    [
      Color(0xFF46241A),
      Color(0xFF331811),
      Color(0xFF22100B),
      Color(0xFF140A07),
    ],
  ),
  'dusk': _Scene(
    [
      Color(0xFF141017),
      Color(0xFF241722),
      Color(0xFF3A1F22),
      Color(0xFF6E3320),
      Color(0xFF1C1214),
    ],
    [0, .30, .55, .78, 1],
    Color(0xFFFF6B2B),
    Color(0xFFFF9A5C),
    [
      Color(0xFF4A2733),
      Color(0xFF38202B),
      Color(0xFF271820),
      Color(0xFF171014),
    ],
  ),
  'midnight': _Scene(
    [Color(0xFF121214), Color(0xFF151517), Color(0xFF101012)],
    [0, .55, 1],
    Color(0xFFFF6B2B),
    Color(0x00000000),
    [
      Color(0xFF1D1D20),
      Color(0xFF18181B),
      Color(0xFF141416),
      Color(0xFF101012),
    ],
  ),
  'dawn': _Scene(
    [
      Color(0xFF241A20),
      Color(0xFF4A2A24),
      Color(0xFF8A4A26),
      Color(0xFFC97A34),
      Color(0xFF2E1C14),
    ],
    [0, .34, .62, .82, 1],
    Color(0xFFFFB45A),
    Color(0xFFFFD9A0),
    [
      Color(0xFF8A5130),
      Color(0xFF6B3C22),
      Color(0xFF4A2917),
      Color(0xFF2E1A0F),
    ],
  ),
};

/// Painted ember sunset: dark OLED sky, fiery horizon glow, low sun and
/// layered hill silhouettes — the concept wallpaper without a photo.
/// 'plain' is flat #121214 matte.
class EmberWallpaper extends StatelessWidget {
  final String preset;
  const EmberWallpaper({super.key, required this.preset});

  @override
  Widget build(BuildContext context) {
    if (preset == 'plain') return const ColoredBox(color: Color(0xFF121214));
    return CustomPaint(
      painter: _EmberPainter(_scenes[preset] ?? _scenes['ember']!),
      child: const SizedBox.expand(),
    );
  }
}

class _EmberPainter extends CustomPainter {
  final _Scene scene;
  const _EmberPainter(this.scene);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: scene.sky,
          stops: scene.stops,
        ).createShader(rect),
    );
    // Horizon glow, right of centre like the concept.
    final glowCenter = Offset(size.width * .70, size.height * .62);
    final glowRadius = size.width * .75;
    canvas.drawCircle(
      glowCenter,
      glowRadius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            scene.glow.withValues(alpha: .42),
            scene.glow.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: glowCenter, radius: glowRadius)),
    );
    if (scene.sun.a > 0) {
      final sunCenter = Offset(size.width * .72, size.height * .64);
      canvas.drawCircle(
        sunCenter,
        size.width * .16,
        Paint()
          ..shader = RadialGradient(
            colors: [
              scene.sun.withValues(alpha: .35),
              scene.sun.withValues(alpha: 0),
            ],
          ).createShader(
            Rect.fromCircle(center: sunCenter, radius: size.width * .16),
          ),
      );
      canvas.drawCircle(
        sunCenter,
        size.width * .045,
        Paint()..color = scene.sun.withValues(alpha: .92),
      );
    }
    // Four hill ridges, darkest in front.
    const bases = [.60, .70, .80, .89];
    const amps = [.045, .04, .035, .03];
    const phases = [0.4, 2.1, 4.0, 1.2];
    for (var i = 0; i < 4; i++) {
      final path = Path()..moveTo(0, size.height);
      for (var x = 0.0; x <= size.width; x += 8) {
        final t = x / size.width;
        final y =
            size.height *
            (bases[i] -
                amps[i] * (0.5 + 0.5 * math.sin(t * 5.2 + phases[i])) -
                amps[i] * 0.6 * (0.5 + 0.5 * math.sin(t * 11.0 + phases[i] * 2)));
        path.lineTo(x, y);
      }
      path
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = scene.hills[i].withValues(alpha: .82 + i * .06),
      );
    }
  }

  @override
  bool shouldRepaint(_EmberPainter old) => old.scene != scene;
}

/// Big thin clock, greeting and date — concept header. Updates on the
/// minute; no name is invented, the tagline is Oxide's own.
class HomeClockHeader extends StatefulWidget {
  const HomeClockHeader({super.key});

  @override
  State<HomeClockHeader> createState() => _HomeClockHeaderState();
}

class _HomeClockHeaderState extends State<HomeClockHeader> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    _timer?.cancel();
    final now = DateTime.now();
    _timer = Timer(
      Duration(seconds: 60 - now.second, milliseconds: -now.millisecond),
      () {
        if (!mounted) return;
        setState(() => _now = DateTime.now());
        _arm();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _days = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  @override
  Widget build(BuildContext context) {
    final h = _now.hour;
    final greeting = h < 12
        ? 'Good morning'
        : h < 18
        ? 'Good afternoon'
        : 'Good evening';
    final hh = h % 12 == 0 ? 12 : h % 12;
    final mm = _now.minute.toString().padLeft(2, '0');
    final ampm = h < 12 ? 'AM' : 'PM';
    final date =
        '${_days[_now.weekday - 1]}, ${_months[_now.month - 1]} ${_now.day}';
    final shadow = [
      Shadow(color: Colors.black.withValues(alpha: .45), blurRadius: 18),
    ];
    return Semantics(
      label: '$hh:$mm $ampm. $greeting. $date.',
      child: ExcludeSemantics(
        child: Column(
          children: [
            Text(
              '$hh:$mm',
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 64,
                fontWeight: FontWeight.w200,
                height: 1.05,
                letterSpacing: .5,
                color: OxideColors.textPrimary,
                shadows: shadow,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              greeting,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 19,
                fontWeight: FontWeight.w500,
                color: OxideColors.textPrimary,
                shadows: shadow,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              '$date — your browser, your rules.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                color: OxideColors.textSecondary,
                shadows: shadow,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Staggered fade/slide reveal for Home sections. Instant when the OS
/// asks for reduced motion.
class HomeReveal extends StatelessWidget {
  final int index;
  final Widget child;
  const HomeReveal({super.key, required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 420 + index * 70),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0, 1),
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Frosted glass tile decoration for shortcut/top-site tiles over the
/// wallpaper (concept square glass tiles).
BoxDecoration homeGlassTile({double radius = 18}) => BoxDecoration(
  color: const Color(0xFF161113).withValues(alpha: .46),
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: const Color(0xFFFFBE91).withValues(alpha: .30)),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: .30),
      blurRadius: 18,
      offset: const Offset(0, 8),
    ),
  ],
);
