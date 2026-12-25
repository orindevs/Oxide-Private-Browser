import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/browser_provider.dart';
import 'state/private_session.dart';
import 'state/settings_provider.dart';
import 'widgets/private_lock_overlay.dart';
import 'theme/oxide_colors.dart';
import 'theme/oxide_motion.dart';
import 'widgets/oxide_glass.dart';
import 'theme/oxide_route.dart';
import 'theme/oxide_palette.dart';
import 'theme/oxide_typography.dart';
import 'screens/onboarding_screen.dart';
import 'screens/browser_shell.dart';
import 'brand/oxide_mark.dart';
import 'services/boot_log.dart'; // BOOT_DEBUG (temporary): boot log. Remove before release.
import 'services/diagnostic_console.dart';
import 'services/platform_service.dart';
import 'services/app_language.dart';
import 'services/media_foreground.dart';
import 'widgets/debug_hud.dart';
import 'widgets/oxide_layout.dart';
import 'widgets/error_recovery_panel.dart';
import 'widgets/permission_prompt.dart';
import 'services/data_store.dart';
import 'services/favicon_store.dart';
import 'services/profiles.dart';
import 'services/gecko_engine.dart';
import 'state/system_accent_provider.dart';

void main() {
  // BOOT_DEBUG (temporary): boot log. The zone catches async errors that no other hook sees.
  bootLog('main() start', tag: 'main');
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    // One native event listener for the whole app, opened at install.
    GeckoPageChannel.installEventHub();
    _installFlutterErrorHooks();
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: OxideColors.bgCanvas,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
    // Prefer edge-to-edge for the immersive browser chrome.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    // Site icons for speed dials and history. Non-critical, so it starts after the first frame.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(FaviconStore.load()),
    );
    // Phase-1 encrypted local store: migrate legacy plaintext
    // history/bookmarks to Keystore envelopes. Runs after the first
    // frame, under DataStore's per-key locks, and never blocks or
    // fails start-up; settings migrate inside their own load.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(DataStore.migrateProtectedStores()),
    );
    // A widget that fails to build shows a readable recovery panel, not the default red box.
    // BOOT_DEBUG: the panel sits under a dark-red header with the error text (not black).
    ErrorWidget.builder = (details) => Directionality(
      textDirection: TextDirection.ltr,
      child: _bootErrorWidget(details),
    );
    bootLog('runApp called', tag: 'main'); // BOOT_DEBUG
    // Profiles: load active id before first DataStore read. Bounded: a
    // stalled SharedPreferences read must never hold the splash forever
    // (Burn Now -> stuck splash report); start with defaults after 3 s.
    var started = false;
    void startOnce() {
      if (started) return;
      started = true;
      _startApp();
    }

    Profiles.load()
        .timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            // Pin routing to the default profile: a late load must
            // not flip namespaces under already-loaded state.
            Profiles.pinStartupToDefault();
            return const OxideProfile(
              id: Profiles.defaultId,
              name: Profiles.defaultName,
              createdAt: 0,
            );
          },
        )
        .whenComplete(startOnce);
  }, (error, stack) => bootLogError(error, stack, where: 'zone'));
}

/// The error widget is dark red (#2A0B0B), never black. The panel draws the error in white
/// monospace text and keeps its three actions. Its colours live in error_recovery_panel.dart.
Widget _bootErrorWidget(FlutterErrorDetails details) =>
    ErrorRecoveryPanel(details: details, onReload: _startApp);

/// Bumped on every (re)start. A fresh key on the root ProviderScope forces Flutter to unmount
/// the whole tree — providers, OxideApp state, and the Navigator — instead of reconciling the identical
/// widget types and keeping the very state the recovery panel is trying to escape. Settings then reload
/// from disk (so "Reset settings + Reload" actually applies the reset).
int _appGeneration = 0;

/// Starts (or restarts) the app from the root. The recovery panel's Reload uses it too.
void _startApp() {
  // First-frame signal for the native startup watchdog: registered
  // after runApp below, so it only fires for a real rendered frame —
  // a dead surface on second launch must trip the watchdog recovery.
  _appGeneration++;
  _bootPathLogged =
      false; // BOOT_DEBUG: log the boot path again after a restart
  runApp(ProviderScope(key: ValueKey(_appGeneration), child: const OxideApp()));
  WidgetsBinding.instance.addPostFrameCallback((_) => bootFirstFrame());
}

bool _bootPathLogged =
    false; // BOOT_DEBUG (temporary): the path is logged once per process

/// BOOT_DEBUG (temporary): picks the first screen and logs the choice. Same widgets as before.
Widget _bootHome(bool onboardingDone) {
  if (!_bootPathLogged) {
    _bootPathLogged = true;
    bootLog('path=${onboardingDone ? 'normal' : 'onboarding'}', tag: 'main');
  }
  return onboardingDone ? const BrowserShell() : const OnboardingScreen();
}

/// Dart errors also go to the native diagnostic log, under tag "flutter", next to the native lines.
/// The default handling stays: the console output still happens, and an unhandled error is still reported as before.
void _installFlutterErrorHooks() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    previous?.call(details);
    bootLogError(
      details.exception,
      details.stack,
      where: 'flutter',
    ); // BOOT_DEBUG
    _forwardToNativeLog(
      details.exception,
      details.stack,
      context: details.context?.toDescription(),
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    bootLogError(error, stack, where: 'platform'); // BOOT_DEBUG
    _forwardToNativeLog(error, stack);
    return false; // not handled here: the engine's own reporting goes on
  };
}

void _forwardToNativeLog(Object error, StackTrace? stack, {String? context}) {
  try {
    unawaited(
      PlatformService.instance
          .logFlutter(formatFlutterError(error, stack, context: context))
          .catchError((Object _) => <String, dynamic>{}),
    );
  } catch (_) {
    // Logging must never raise a second error.
  }
}

class OxideApp extends ConsumerStatefulWidget {
  const OxideApp({super.key});

  @override
  ConsumerState<OxideApp> createState() => _OxideAppState();
}

class _OxideAppState extends ConsumerState<OxideApp>
    with WidgetsBindingObserver {
  PermissionPromptListener? _prompts;
  StreamSubscription<Map<String, dynamic>>? _glassSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prompts = PermissionPromptListener();
    // Battery Saver / reduce-transparency forces solid glass.
    // Native pushes on change and on resume; also ask once at start in
    // case the first push raced the Dart handler registration.
    void applyGlass(Map<String, dynamic> s) {
      OxideGlass.applySystemSolid(
        s['powerSave'] == true || s['reduceTransparency'] == true,
      );
    }

    _glassSub = PlatformService.instance.glassSystemState.listen(applyGlass);
    unawaited(PlatformService.instance.glassSystemStateNow().then(applyGlass));
  }

  // Memory pressure is handled only by native TabManager (onTrimMemory). It releases background
  // sessions and keeps their addresses. Dart no longer closes background tabs (that dropped their back-stacks).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The wallpaper, and so the Material You accent, may have changed while away.
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(systemAccentProvider);
    }
  }

  @override
  void dispose() {
    _glassSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _prompts?.dispose();
    super.dispose();
  }

  /// Follows the phone's light/dark setting when Theme is "System Follow".
  @override
  void didChangePlatformBrightness() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    AppStrings.current = settings.appLanguage;
    final systemDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    // Material You: the wallpaper colour is null until read, then the accent updates.
    final systemAccent = ref.watch(systemAccentProvider).valueOrNull;
    applyAppearance(
      settings.themeMode,
      settings.accentColor,
      systemDark: systemDark,
      systemAccent: systemAccent?.first,
      customAccentHex: settings.customAccentHex,
    );
    // The OS "Remove animations" flag also forces reduced motion.
    final osReduce = WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;
    OxideGlass.apply(settings.glassStyle);
    OxideMotion.apply(
      settings.animationSpeed,
      reduceMotion: settings.reduceMotion,
      osReduce: osReduce,
    );
    final isDark = OxideColors.bgCanvas.computeLuminance() < 0.5;
    // System-bar icons follow the palette. The startup style in main() is dark-theme only;
    // without this, a light theme gets white status/nav icons on a light canvas.
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: OxideColors.bgCanvas,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarDividerColor: Colors.transparent,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: isDark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: OxideColors.bgCanvas,
      canvasColor: OxideColors.bgCanvas,
      colorScheme: ColorScheme(
        brightness: isDark ? Brightness.dark : Brightness.light,
        primary: OxideColors.accentPrimary,
        onPrimary: OxideColors.onAccent,
        secondary: OxideColors.accentPrimary,
        onSecondary: OxideColors.onAccent,
        error: OxideColors.statusBurn,
        onError: OxideColors.white,
        surface: OxideColors.surfaceCard,
        onSurface: OxideColors.textPrimary,
        outline: OxideColors.borderSubtle,
      ),
      fontFamily: OxideTypography.ui,
      splashFactory: InkSparkle.splashFactory,
      // Press feedback <100 ms: every InkWell/ListTile shows an
      // ember highlight on pointer-down, not only a sparkle on tap-up.
      splashColor: OxideColors.accentPrimary.withValues(alpha: 0.16),
      highlightColor: OxideColors.accentPrimary.withValues(alpha: 0.10),
      hoverColor: OxideColors.accentPrimary.withValues(alpha: 0.06),
      dividerColor: OxideColors.borderSubtle,
      // Android predictive-back preview for in-app screens (Settings, History, etc.).
      // Web page back steps stay native (GeckoView) and do not show this preview.
      // Shared Oxide transition (fade-forwards + predictive back) on the
      // motion tokens, so Fast/Reduced apply to routes as well.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {TargetPlatform.android: OxidePageTransitionsBuilder()},
      ),
      textTheme: TextTheme(
        bodyMedium: OxideTypography.body,
        bodySmall: OxideTypography.settingSubtitle,
        titleMedium: OxideTypography.settingTitle,
        titleLarge: OxideTypography.screenHeader,
      ),
      appBarTheme: AppBarTheme(
        systemOverlayStyle: overlayStyle,
        backgroundColor: OxideColors.bgCanvas,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: OxideColors.textPrimary,
        titleTextStyle: OxideTypography.screenHeader,
        iconTheme: IconThemeData(color: OxideColors.textPrimary),
      ),
      // UI consistency: Material widgets that a surface does not style
      // itself (dialogs, buttons, chips, checkboxes, list tiles, popup
      // menus, spinners) still land on the Oxide kit — elevated surface,
      // radius 16, hairline border, ember accent — instead of M3 defaults.
      // Explicit per-widget styling in the kit/screens still wins.
      dialogTheme: DialogThemeData(
        // Foldable/tablet: dialogs stay a focused card, not a slab.
        constraints: const BoxConstraints(maxWidth: kOxideSheetMaxWidth),
        backgroundColor: OxideColors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        titleTextStyle: OxideTypography.screenHeader,
        contentTextStyle: OxideTypography.settingSubtitle,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          overlayColor: OxideColors.white.withValues(alpha: 0.16),
          backgroundColor: OxideColors.accentPrimary,
          foregroundColor: OxideColors.onAccent,
          textStyle: OxideTypography.button.copyWith(
            color: OxideColors.onAccent,
          ),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          // 44dp minimum touch target.
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          overlayColor: OxideColors.accentPrimary.withValues(alpha: 0.12),
          foregroundColor: OxideColors.textPrimary,
          textStyle: OxideTypography.button,
          side: BorderSide(color: OxideColors.borderSubtle),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          overlayColor: OxideColors.accentPrimary.withValues(alpha: 0.12),
          foregroundColor: OxideColors.accentPrimary,
          textStyle: OxideTypography.button.copyWith(fontSize: 14),
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: OxideColors.surfaceCard,
        selectedColor: OxideColors.accentTint,
        checkmarkColor: OxideColors.accentPrimary,
        side: BorderSide(color: OxideColors.borderSubtle),
        labelStyle: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: OxideColors.textPrimary,
        ),
        shape: const StadiumBorder(),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? OxideColors.accentPrimary
              : Colors.transparent,
        ),
        checkColor: WidgetStateProperty.all(OxideColors.white),
        side: BorderSide(color: OxideColors.borderDashed, width: 1.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      listTileTheme: ListTileThemeData(
        minTileHeight: 44,
        iconColor: OxideColors.textSecondary,
        textColor: OxideColors.textPrimary,
        titleTextStyle: OxideTypography.settingTitle,
        subtitleTextStyle: OxideTypography.settingSubtitle,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: OxideColors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        textStyle: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 14,
          color: OxideColors.textPrimary,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        constraints: BoxConstraints(maxWidth: kOxideSheetMaxWidth),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: OxideColors.accentPrimary,
      ),
      // Shared token: toggles follow the chosen accent everywhere.
      switchTheme: OxideColors.switchTheme,
      // Cursor/selection follow the accent too (omnibox, dialogs):
      // never Material's default purple.
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: OxideColors.accentPrimary,
        selectionColor: OxideColors.accentPrimary.withValues(alpha: 0.35),
        selectionHandleColor: OxideColors.accentPrimary,
      ),
    );

    return MaterialApp(
      navigatorKey: oxideNavigatorKey,
      // Background Play: a full-screen route over the shell covers the
      // playing page, so its media controls appear at once.
      navigatorObservers: [mediaForegroundObserver],
      title: 'Oxide Browser',
      locale: settings.appLanguage.locale,
      supportedLocales: [for (final l in AppLanguage.values) l.locale],
      debugShowCheckedModeBanner: false,
      // The Live Overlay HUD sits above every screen (off by default, never takes touches).
      // The Biometric Tab Lock also lives here, above the root Navigator, so pushed routes and
      // dialogs cannot sit over it. While locked, everything under it takes no touches, focus, or
      // semantics. AnnotatedRegion re-applies the system-bar style for the current palette.
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: Consumer(
          builder: (context, ref, _) {
            // Once engaged, the lock holds until unlock/close — it
            // must not drop just because the setting was flipped elsewhere.
            final locked =
                ref.watch(privateLockedProvider) &&
                ref.watch(
                  browserProvider.select((s) => s.privateTabs.isNotEmpty),
                );
            return Directionality(
              textDirection: settings.appLanguage.direction,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (child != null)
                    ExcludeFocus(
                      excluding: locked,
                      child: IgnorePointer(
                        ignoring: locked,
                        child: ExcludeSemantics(
                          excluding: locked,
                          child: child,
                        ),
                      ),
                    ),
                  const DebugHudOverlay(),
                  if (locked)
                    const Positioned.fill(child: PrivateLockOverlay()),
                ],
              ),
            );
          },
        ),
      ),
      theme: base,
      // The first screen waits for the saved settings. Until then the canvas colour shows.
      home: ValueListenableBuilder<bool>(
        valueListenable: settingsReady,
        builder: (context, ready, _) => ready
            ? _bootHome(
                settings.hasCompletedOnboarding,
              ) // BOOT_DEBUG: logs which path was taken
            : const _StartupPlaceholder(),
      ),
    );
  }
}

/// Branded startup placeholder while settings load: never plain black
/// (second-launch report: no splash, straight to a black screen).
class _StartupPlaceholder extends StatelessWidget {
  const _StartupPlaceholder();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: OxideColors.bgCanvas,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const OxideMark(size: 72),
            const SizedBox(height: 20),
            Text(
              'Oxide Browser',
              style: TextStyle(
                color: OxideColors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: OxideColors.accentPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
