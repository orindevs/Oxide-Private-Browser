import 'dart:async';
import 'dart:math' as math;

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../main.dart' show OxideApp;
import '../models/settings_model.dart';
import '../services/engine_icons.dart';
import '../services/favicon_fetcher.dart';
import '../services/platform_service.dart';
import '../services/identity_shield.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_palette.dart';
import '../theme/oxide_typography.dart';
import '../widgets/engine_mark.dart';
import '../widgets/oxide_glass.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_layout.dart';
import '../widgets/oxide_toast.dart';
import 'browser_shell.dart';

/// Four-screen onboarding: Welcome, Choose your shield, Make it yours,
/// You're protected. Swipe or use the button; Skip is available on the
/// first three screens. Every choice applies immediately (and is re-applied
/// on finish), so skipping never loses a choice already made.
/// Oxide Shield's built-in adblocking protects from the first page.
/// uBlock Origin is on by default: native installs and enables it in the
/// background after onboarding (never blocking it or Home; offline it
/// retries later), and the user can turn it off in Settings -> Extensions,
/// which is then respected. Finishing asks once for notification
/// permission so background-audio controls can show.
const int _kPageCount = 4;

enum _ShieldChoice { standard, strict }

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen>
    with TickerProviderStateMixin {
  final PageController _pageController = PageController();
  int _page = 0;
  bool _finishing = false;

  late _ShieldChoice _shield;
  late SearchEngineId _engine;
  late GlassStyle _glass;
  late AccentColorSetting _accent;

  late final AnimationController _markController;
  late final AnimationController _orbitController;
  late final AnimationController _checkController;

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _shield = s.shieldLevel == ShieldLevel.aggressive
        ? _ShieldChoice.strict
        : _ShieldChoice.standard;
    _engine = s.defaultEngine;
    _glass = s.glassStyle;
    _accent =
        s.accentColor == AccentColorSetting.custom ||
            s.accentColor == AccentColorSetting.materialYou
        ? AccentColorSetting.oxideEmber
        : s.accentColor;
    _markController = AnimationController(
      vsync: this,
      duration: OxideMotion.d(const Duration(milliseconds: 1100)),
    );
    _orbitController = AnimationController(
      vsync: this,
      duration: OxideMotion.d(const Duration(seconds: 9)),
    );
    _checkController = AnimationController(
      vsync: this,
      duration: OxideMotion.d(const Duration(milliseconds: 1200)),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (OxideMotion.reducedIn(context)) {
        _markController.value = 1;
        _checkController.value = 1;
      } else {
        _markController.forward();
        _orbitController.repeat();
      }
      final phase = ref.read(torProvider).phase;
      FaviconFetcher.allowed = phase == TorPhase.off;
      EngineIcons.ensureAll(kSearchEngines, torOn: phase != TorPhase.off);
    });
  }

  @override
  void dispose() {
    _markController.dispose();
    _orbitController.dispose();
    _checkController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _goTo(int page) {
    if (_finishing) return;
    HapticFeedback.lightImpact();
    _pageController.animateToPage(
      page.clamp(0, _kPageCount - 1),
      duration: OxideMotion.medium,
      curve: OxideMotion.emphasizedDecelerate,
    );
  }

  void _onPageChanged(int i) {
    setState(() => _page = i);
    if (i == _kPageCount - 1 && !OxideMotion.reducedIn(context)) {
      _checkController.forward(from: 0);
    }
  }

  void _applyShield(_ShieldChoice choice) {
    setState(() => _shield = choice);
    HapticFeedback.selectionClick();
    final n = ref.read(settingsProvider.notifier);
    if (choice == _ShieldChoice.strict) {
      unawaited(n.setShieldLevel(ShieldLevel.aggressive));
      n.setHttpsMode(HttpsMode.strict);
      n.setIdentityPreset(IdentityPreset.maximum);
      n.setCookieAutoReject(true);
    } else {
      unawaited(n.setShieldLevel(ShieldLevel.standard));
      n.setHttpsMode(HttpsMode.balanced);
      n.setIdentityPreset(IdentityPreset.balanced);
      n.setCookieAutoReject(true);
    }
  }

  Future<void> _finish({bool requestDefault = false}) async {
    if (_finishing) return;
    _finishing = true;
    if (mounted) setState(() {});
    var completed = false;
    try {
      HapticFeedback.mediumImpact();
      final n = ref.read(settingsProvider.notifier);
      // Re-apply every choice so Skip and Open Home land the same state.
      _applyShield(_shield);
      await n.setDefaultEngine(_engine);
      if (!mounted) return;
      n.setGlassStyle(_glass);
      n.setAccentColor(_accent);
      // Background audio, downloads and the private-tab notice all need
      // Android notification permission. Ask once here, at the end of
      // onboarding, instead of surprising the user mid-video. Denial is
      // fine: Oxide still works, controls just cannot be shown.
      if (!ref.read(settingsProvider).notificationPermissionAsked) {
        n.markNotificationPermissionAsked();
        await PlatformService.instance.requestNotificationPermission();
        if (!mounted) return;
      }
      if (requestDefault) {
        final r = await PlatformService.instance.requestDefaultBrowserRole();
        if (!mounted) return;
        final msg = r['alreadyDefault'] == true
            ? 'Oxide is already your default browser.'
            : r['ok'] == true
            ? 'Choose Oxide in the system dialog to make it your default browser.'
            : r['reason'] == 'requires_api_29'
            ? 'Default browser needs Android 10 or newer.'
            : 'This device does not offer a default-browser role.';
        OxideToast.show(context, msg);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (!mounted) return;
      }
      final insideOxideApp =
          context.findAncestorWidgetOfExactType<OxideApp>() != null;
      completed = true;
      await n.completeOnboarding();
      if (!mounted || insideOxideApp) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          transitionDuration: OxideMotion.large,
          pageBuilder: (context, anim, sec) => const BrowserShell(),
          transitionsBuilder: (context, anim, sec, child) => FadeTransition(
            opacity: CurvedAnimation(
              parent: anim,
              curve: OxideMotion.emphasizedDecelerate,
            ),
            child: child,
          ),
        ),
      );
    } finally {
      if (mounted && !completed) setState(() => _finishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _page == 0 && !_finishing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _finishing) return;
        if (_page > 0) _goTo(_page - 1);
      },
      child: Scaffold(
        backgroundColor: OxideColors.bgCanvas,
        body: SafeArea(
          child: OxideContentWidth(
            maxWidth: 640,
            child: Column(
              children: [
                _header(),
                Expanded(
                  child: PageView(
                    controller: _pageController,
                    onPageChanged: _onPageChanged,
                    children: [
                      _parallax(0, _scrollable(_welcome())),
                      _parallax(1, _scrollable(_chooseShield())),
                      _parallax(2, _scrollable(_makeYours())),
                      _parallax(3, _scrollable(_protected())),
                    ],
                  ),
                ),
                _bottomBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          const SizedBox(width: 8),
          if (_page == 0)
            const SizedBox(width: 48, height: 48)
          else
            IconButton(
              tooltip: 'Back'.tr,
              onPressed: _finishing ? null : () => _goTo(_page - 1),
              icon: OxideIcon('back', size: 22, color: OxideColors.textPrimary),
            ),
          const Spacer(),
          if (_page < _kPageCount - 1)
            TextButton(
              key: const ValueKey('onboarding-skip'),
              onPressed: _finishing ? null : () => _finish(),
              child: Text(
                'Skip'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontFamilyFallback: OxideTypography.uiFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: OxideColors.textSecondary,
                ),
              ),
            ),
          const SizedBox(width: 12),
        ],
      ),
    );
  }

  Widget _parallax(int index, Widget child) {
    return AnimatedBuilder(
      animation: _pageController,
      child: child,
      builder: (context, child) {
        if (OxideMotion.reducedIn(context)) return child!;
        var page = _page.toDouble();
        if (_pageController.hasClients) page = _pageController.page ?? page;
        final delta = (index - page).clamp(-1.0, 1.0).toDouble();
        return Opacity(
          opacity: (1 - delta.abs() * 0.55).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(delta * MediaQuery.sizeOf(context).width * 0.14, 0),
            child: child,
          ),
        );
      },
    );
  }

  Widget _scrollable(Widget page) {
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: IntrinsicHeight(child: page),
        ),
      ),
    );
  }

  Widget _stepLabel(int step) {
    return Center(
      child: Text(
        'STEP {0} OF {1}'.trf([step, _kPageCount]),
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontFamilyFallback: OxideTypography.uiFallback,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.4,
          color: OxideGlass.onGlassAccent,
        ),
      ),
    );
  }

  Widget _headline(String text) {
    return Semantics(
      header: true,
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: OxideTypography.onboardingHeadline,
        ),
      ),
    );
  }

  Widget _sub(String text) {
    return Center(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontFamilyFallback: OxideTypography.uiFallback,
          fontSize: 13.5,
          height: 1.45,
          color: OxideColors.textSecondary,
        ),
      ),
    );
  }

  // -------------------- 1: Welcome --------------------
  Widget _welcome() {
    final reduced = OxideMotion.reducedIn(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        children: [
          const SizedBox(height: 18),
          _stepLabel(1),
          const Spacer(),
          Semantics(
            label: 'Oxide Browser mark'.tr,
            child: SizedBox(
              width: 216,
              height: 216,
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  _markController,
                  _orbitController,
                ]),
                builder: (context, _) {
                  final t = reduced
                      ? 1.0
                      : Curves.easeOutCubic.transform(_markController.value);
                  return CustomPaint(
                    painter: _MarkPainter(
                      draw: t,
                      orbit: reduced ? 0.25 : _orbitController.value,
                      particles: !reduced,
                    ),
                    child: Center(
                      child: Opacity(
                        opacity: t.clamp(0.0, 1.0),
                        child: Transform.scale(
                          scale: 0.82 + 0.18 * t,
                          child: Container(
                            width: 116,
                            height: 116,
                            decoration: OxideGlass.decoration(
                              context,
                              radius: 58,
                              active: true,
                            ),
                            child: Center(
                              child: SvgPicture.asset(
                                'assets/icons/ic_oxide_logo.svg',
                                width: 58,
                                height: 58,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const Spacer(),
          _headline('Your browser,\nyour rules.'.tr),
          const SizedBox(height: 14),
          _sub(
            ('Oxide blocks trackers and ads on your phone. '
                    'Your history stays on it unless you choose otherwise.')
                .tr,
          ),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: OxideGlass.decoration(context, radius: 999),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'No account  ·  No tracking  ·  No AI'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontFamilyFallback: OxideTypography.uiFallback,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: OxideGlass.onGlassPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Made in Love with Pineapple 🍍'.tr,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontFamilyFallback: OxideTypography.uiFallback,
              fontSize: 12.5,
              color: OxideColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '© 2026 Orin Developers'.tr,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontFamilyFallback: OxideTypography.uiFallback,
              fontSize: 11.5,
              color: OxideColors.textMuted,
            ),
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  // -------------------- 2: Choose your shield --------------------
  Widget _chooseShield() {
    final strict = _shield == _ShieldChoice.strict;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 10),
          _stepLabel(2),
          const SizedBox(height: 14),
          _headline('Choose your shield'.tr),
          const SizedBox(height: 10),
          _sub(
            'Protection is on either way. Change it any time in Settings.'.tr,
          ),
          const SizedBox(height: 20),
          _shieldCard(
            choice: _ShieldChoice.standard,
            title: 'Standard',
            tagline: 'Fast and balanced',
            points: const [
              'Ads & trackers blocked',
              'HTTPS upgraded where possible',
              'Cookie banners auto-rejected',
            ],
          ),
          const SizedBox(height: 12),
          _shieldCard(
            choice: _ShieldChoice.strict,
            title: 'Strict',
            tagline: 'Maximum protection',
            points: const [
              'Strong tracker & fingerprinting protection',
              'HTTPS-only, no exceptions',
              'Cookie banners auto-rejected',
            ],
          ),
          const SizedBox(height: 18),
          // Live demo counter: illustrative, labelled as a demo.
          Semantics(
            liveRegion: true,
            label: 'Demo: {0} trackers stopped on a sample page with {1} shield'
                .trf([strict ? 214 : 128, (strict ? 'Strict' : 'Standard').tr]),
            child: ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: OxideGlass.decoration(context, radius: 16),
                child: Row(
                  children: [
                    OxideIcon(
                      'oxide_shield',
                      size: 22,
                      color: OxideGlass.onGlassAccent,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Demo · trackers stopped on a sample page'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontFamilyFallback: OxideTypography.uiFallback,
                          fontSize: 12.5,
                          color: OxideGlass.onGlassSecondary,
                        ),
                      ),
                    ),
                    TweenAnimationBuilder<int>(
                      key: ValueKey(_shield),
                      tween: IntTween(begin: 0, end: strict ? 214 : 128),
                      duration: OxideMotion.dIn(
                        context,
                        const Duration(milliseconds: 700),
                      ),
                      curve: OxideMotion.emphasizedDecelerate,
                      builder: (context, value, _) => Text(
                        '$value',
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontFamilyFallback: OxideTypography.uiFallback,
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: OxideGlass.onGlassPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _shieldCard({
    required _ShieldChoice choice,
    required String title,
    required String tagline,
    required List<String> points,
  }) {
    final selected = _shield == choice;
    return Semantics(
      button: true,
      selected: selected,
      label: '{0} shield, {1}. {2}'.trf([
        title.tr,
        tagline.tr,
        points.map((p) => p.tr).join('. '),
      ]),
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: OxideMotion.short,
          curve: OxideMotion.standard,
          decoration: OxideGlass.decoration(
            context,
            radius: 18,
            active: selected,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => _applyShield(choice),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        title.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontFamilyFallback: OxideTypography.uiFallback,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: OxideGlass.onGlassPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          tagline.tr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontFamilyFallback: OxideTypography.uiFallback,
                            fontSize: 12.5,
                            color: OxideGlass.onGlassSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AnimatedOpacity(
                        opacity: selected ? 1 : 0,
                        duration: OxideMotion.short,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: OxideColors.accentPrimary,
                          ),
                          child: Center(
                            child: OxideIcon(
                              'check',
                              size: 12,
                              color: OxideColors.onAccent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final p in points)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Row(
                        children: [
                          OxideIcon(
                            'check',
                            size: 13,
                            color: OxideGlass.onGlassAccent,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              p.tr,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontFamilyFallback: OxideTypography.uiFallback,
                                fontSize: 13,
                                color: OxideGlass.onGlassSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // -------------------- 3: Make it yours --------------------
  Widget _makeYours() {
    const engines = [
      SearchEngineId.duckduckgo,
      SearchEngineId.startpage,
      SearchEngineId.qwant,
      SearchEngineId.mojeek,
      SearchEngineId.ecosia,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 10),
          _stepLabel(3),
          const SizedBox(height: 14),
          _headline('Make it yours'.tr),
          const SizedBox(height: 10),
          _sub(
            'Search, glass and accent — previewed live, applied at once.'.tr,
          ),
          const SizedBox(height: 18),
          _sectionLabel('Search engine'.tr),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final id in engines) _engineChip(id)],
          ),
          const SizedBox(height: 6),
          Text(
            'More engines in Settings.'.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontFamilyFallback: OxideTypography.uiFallback,
              fontSize: 11.5,
              color: OxideColors.textSecondary,
            ),
          ),
          const SizedBox(height: 18),
          _sectionLabel('Ember glass'.tr),
          const SizedBox(height: 8),
          _glassPreview(),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final g in GlassStyle.values) ...[
                Expanded(child: _glassChip(g)),
                if (g != GlassStyle.values.last) const SizedBox(width: 8),
              ],
            ],
          ),
          const SizedBox(height: 18),
          _sectionLabel('Accent'.tr),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final a in const [
                AccentColorSetting.oxideEmber,
                AccentColorSetting.torViolet,
                AccentColorSetting.cobaltBlue,
                AccentColorSetting.emerald,
                AccentColorSetting.monochrome,
              ]) ...[_accentSwatch(a), const SizedBox(width: 12)],
            ],
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontFamilyFallback: OxideTypography.uiFallback,
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: OxideColors.textPrimary,
        ),
      ),
    );
  }

  Widget _engineChip(SearchEngineId id) {
    final engine = kSearchEngines.firstWhere((e) => e.id == id);
    final selected = _engine == id;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Search with {0}'.trf([engine.name]),
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: OxideMotion.short,
          decoration: OxideGlass.decoration(
            context,
            radius: 999,
            active: selected,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _engine = id);
              unawaited(
                ref.read(settingsProvider.notifier).setDefaultEngine(id),
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  EngineMark(engine: engine, size: 18),
                  const SizedBox(width: 7),
                  Text(
                    engine.name,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontFamilyFallback: OxideTypography.uiFallback,
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: OxideGlass.onGlassPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Mini browser chrome preview rendered in the chosen glass style.
  Widget _glassPreview() {
    return Semantics(
      label: 'Preview of {0} glass'.trf([_glassLabel(_glass).tr]),
      child: ExcludeSemantics(
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: OxideGlass.decoration(
            context,
            radius: 999,
            override: _glass,
            active: true,
          ),
          child: Row(
            children: [
              OxideIcon('lock', size: 16, color: OxideGlass.onGlassAccent),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  'oxide.browser',
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontFamilyFallback: OxideTypography.uiFallback,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: OxideGlass.onGlassPrimary,
                  ),
                ),
              ),
              OxideIcon(
                'oxide_shield',
                size: 18,
                color: OxideGlass.onGlassAccent,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _glassLabel(GlassStyle g) => switch (g) {
    GlassStyle.solid => 'Solid',
    GlassStyle.subtle => 'Subtle',
    GlassStyle.vivid => 'Vivid',
  };

  Widget _glassChip(GlassStyle g) {
    final selected = _glass == g;
    final label = _glassLabel(g);
    return Semantics(
      button: true,
      selected: selected,
      label: '{0} glass'.trf([label.tr]),
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: OxideMotion.short,
          decoration: OxideGlass.decoration(
            context,
            radius: 12,
            active: selected,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _glass = g);
              ref.read(settingsProvider.notifier).setGlassStyle(g);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Center(
                child: Text(
                  label.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontFamilyFallback: OxideTypography.uiFallback,
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: OxideGlass.onGlassPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _accentSwatch(AccentColorSetting a) {
    final selected = _accent == a;
    final label = switch (a) {
      AccentColorSetting.oxideEmber => 'Oxide Ember',
      AccentColorSetting.torViolet => 'Tor Violet',
      AccentColorSetting.cobaltBlue => 'Cobalt Blue',
      AccentColorSetting.emerald => 'Emerald',
      AccentColorSetting.monochrome => 'Monochrome',
      _ => 'Accent',
    };
    return Semantics(
      button: true,
      selected: selected,
      label: '{0} accent'.trf([label.tr]),
      child: ExcludeSemantics(
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _accent = a);
            ref.read(settingsProvider.notifier).setAccentColor(a);
          },
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: OxideMotion.short,
                width: selected ? 34 : 28,
                height: selected ? 34 : 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accentSwatchColor(a),
                  border: Border.all(
                    color: selected
                        ? OxideColors.textPrimary
                        : OxideColors.borderSubtle,
                    width: selected ? 2 : 1,
                  ),
                ),
                child: selected
                    ? const Center(
                        child: OxideIcon(
                          'check',
                          size: 15,
                          color: Colors.white,
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // -------------------- 4: You're protected --------------------
  Widget _protected() {
    final engine = kSearchEngines.firstWhere(
      (e) => e.id == _engine,
      orElse: () => kSearchEngines.first,
    );
    final strict = _shield == _ShieldChoice.strict;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          _stepLabel(4),
          const SizedBox(height: 8),
          Center(
            child: SizedBox(
              width: 84,
              height: 84,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: OxideGlass.decoration(
                      context,
                      radius: 30,
                      active: true,
                    ),
                    child: Center(
                      child: OxideIcon(
                        'oxide_shield',
                        size: 30,
                        color: OxideGlass.onGlassAccent,
                      ),
                    ),
                  ),
                  CustomPaint(
                    size: const Size(84, 84),
                    painter: _CheckBurstPainter(animation: _checkController),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          _headline("You're protected.".tr),
          const SizedBox(height: 6),
          _sub(
            'Your choices are set. Everything can change later in Settings.'.tr,
          ),
          const SizedBox(height: 12),
          _summaryRow(
            leading: EngineMark(engine: engine, size: 22),
            title: 'Search with {0}'.trf([engine.name]),
            subtitle: 'Your default search engine'.tr,
          ),
          const SizedBox(height: 10),
          _summaryRow(
            icon: 'oxide_shield',
            title: '{0} shield'.trf([(strict ? 'Strict' : 'Standard').tr]),
            subtitle:
                (strict
                        ? 'Aggressive blocking, HTTPS-only'
                        : 'Balanced blocking, HTTPS upgraded')
                    .tr,
          ),
          const SizedBox(height: 10),
          _summaryRow(
            icon: 'oxide_shield',
            title: 'Oxide Shield built in'.tr,
            subtitle:
                ('Ads and trackers blocked. uBlock Origin is on by '
                        'default; turn it off anytime in Extensions.')
                    .tr,
          ),
          const SizedBox(height: 10),
          _summaryRow(
            icon: 'bell',
            title: 'Background audio controls'.tr,
            subtitle:
                ('Notification permission for play, pause and skip '
                        'controls while you listen.')
                    .tr,
          ),
          const Spacer(),
          TextButton(
            onPressed: _finishing ? null : () => _finish(requestDefault: true),
            child: Text(
              'Set as Default Browser'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontFamilyFallback: OxideTypography.uiFallback,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _summaryRow({
    String? icon,
    Widget? leading,
    required String title,
    required String subtitle,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: OxideGlass.decoration(context, radius: 16),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: OxideColors.accentTint,
              shape: BoxShape.circle,
            ),
            child: Center(
              child:
                  leading ??
                  OxideIcon(
                    icon ?? 'oxide_shield',
                    size: 18,
                    color: OxideGlass.onGlassAccent,
                  ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontFamilyFallback: OxideTypography.uiFallback,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: OxideGlass.onGlassPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontFamilyFallback: OxideTypography.uiFallback,
                    fontSize: 12,
                    color: OxideGlass.onGlassSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // -------------------- Bottom bar --------------------
  Widget _bottomBar() {
    final isLast = _page == _kPageCount - 1;
    final label = _page == 0
        ? 'Get Started'
        : isLast
        ? 'Open Home'
        : 'Continue';
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            label: 'Step {0} of {1}'.trf([_page + 1, _kPageCount]),
            child: ExcludeSemantics(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(_kPageCount, (i) {
                  final active = i == _page;
                  return AnimatedContainer(
                    duration: OxideMotion.exit,
                    curve: OxideMotion.standard,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: active ? 22 : 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: active
                          ? OxideColors.accentPrimary
                          : const Color(0xFF3A3A40),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  );
                }),
              ),
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              key: const ValueKey('onboarding-primary'),
              style: ElevatedButton.styleFrom(
                backgroundColor: OxideColors.accentPrimary,
                foregroundColor: OxideColors.onAccent,
                disabledBackgroundColor: OxideColors.accentPrimary.withValues(
                  alpha: 0.5,
                ),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _finishing
                  ? null
                  : () => isLast ? _finish() : _goTo(_page + 1),
              child: AnimatedSwitcher(
                duration: OxideMotion.short,
                child: Text(
                  label.tr,
                  key: ValueKey(label),
                  style: const TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontFamilyFallback: OxideTypography.uiFallback,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Welcome mark: an ember ring draws itself around the logo while tracker
/// particles drift in and dissolve on contact. Static under reduced motion.
class _MarkPainter extends CustomPainter {
  _MarkPainter({
    required this.draw,
    required this.orbit,
    required this.particles,
  });

  final double draw;
  final double orbit;
  final bool particles;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width * 0.46;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = OxideColors.borderSubtle
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final arcPaint = Paint()
      ..shader = SweepGradient(
        colors: [
          OxideColors.accentPrimary.withValues(alpha: 0),
          OxideColors.accentPrimary,
          OxideColors.accentPrimary.withValues(alpha: 0),
        ],
        stops: const [0, 0.5, 1],
      ).createShader(Rect.fromCircle(center: center, radius: radius))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final start = -math.pi / 2 + orbit * math.pi * 2;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      start,
      math.pi * 1.4 * draw.clamp(0.0, 1.0),
      false,
      arcPaint,
    );
    if (!particles) return;
    const count = 9;
    const contact = 0.8;
    final fill = Paint()..style = PaintingStyle.fill;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (var i = 0; i < count; i++) {
      final seed = i / count;
      final life = (orbit * 2 + seed) % 1.0;
      final angle = seed * math.pi * 2 + math.sin(life * math.pi) * 0.25;
      final dir = Offset(math.cos(angle), math.sin(angle));
      if (life < contact) {
        final p = Curves.easeIn.transform(life / contact);
        final r = radius * (1.3 - 0.3 * p);
        fill.color = OxideColors.textMuted.withValues(alpha: 0.25 + 0.5 * p);
        canvas.drawCircle(center + dir * r, 2.2, fill);
      } else {
        final s = (life - contact) / (1 - contact);
        final pos = center + dir * radius;
        ring.color = OxideColors.accentPrimary.withValues(alpha: (1 - s) * 0.6);
        canvas.drawCircle(pos, 2 + 9 * s, ring);
        fill.color = OxideColors.accentPrimary.withValues(alpha: 1 - s);
        canvas.drawCircle(pos, 2.2 * (1 - s) + 0.4, fill);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MarkPainter old) =>
      old.draw != draw || old.orbit != orbit || old.particles != particles;
}

/// Protected screen: check badge draws on, ember particles burst out.
class _CheckBurstPainter extends CustomPainter {
  _CheckBurstPainter({required this.animation}) : super(repaint: animation);

  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final t = animation.value;
    final c = Offset(size.width / 2 + 28, size.height / 2 + 28);
    canvas.drawCircle(c, 13, Paint()..color = OxideColors.statusSuccess);
    final drawT = Curves.easeOut.transform((t / 0.6).clamp(0.0, 1.0));
    final path = Path()
      ..moveTo(c.dx - 6, c.dy)
      ..lineTo(c.dx - 1.5, c.dy + 4.5)
      ..lineTo(c.dx + 6, c.dy - 4.5);
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * drawT),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    if (t > 0.35) {
      final b = ((t - 0.35) / 0.65).clamp(0.0, 1.0);
      final eased = Curves.easeOutCubic.transform(b);
      for (var i = 0; i < 12; i++) {
        final a = i / 12 * math.pi * 2;
        final dir = Offset(math.cos(a), math.sin(a));
        final p = c + dir * (14 + 30 * eased);
        canvas.drawCircle(
          p,
          2.2 * (1 - b) + 0.6,
          Paint()
            ..color =
                (i.isEven
                        ? OxideColors.accentPrimary
                        : OxideColors.statusSuccess)
                    .withValues(alpha: 1 - b),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CheckBurstPainter old) => false;
}
