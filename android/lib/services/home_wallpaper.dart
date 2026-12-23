// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_service.dart';

/// Local Home wallpaper (theme lite).
/// The picked image is copied by native code into app-private storage
/// (`filesDir/home_wallpaper.img`); only that path is kept here, in
/// SharedPreferences — deliberately NOT in SettingsState, so the image and
/// its path never enter sync or encrypted backup. Standard Home only:
/// Private and Tor Home keep their flat canvases. Nothing is uploaded.
class HomeWallpaper {
  HomeWallpaper._();

  static const _kPath = 'home_wallpaper_path_v1';
  static const _kDim = 'home_wallpaper_dim_v1';
  static const _kPreset = 'home_wallpaper_preset_v1';
  static const _kShowClock = 'home_show_clock_v1';

  /// Built-in calm wallpapers, used when no photo is picked. Every
  /// scene is generated for Oxide (no stock or copyrighted photos)
  /// and ships as a JPEG to keep the APK lean.
  static const List<String> presets = [
    'ember',
    'misty_lake',
    'ocean_twilight',
    'lavender_valley',
    'desert_stars',
    'forest_dawn',
    'aurora_lake',
    'bamboo_rain',
    'rose_clouds',
  ];
  static String presetLabel(String v) => switch (v) {
    'misty_lake' => 'Misty Lake',
    'ocean_twilight' => 'Ocean Twilight',
    'lavender_valley' => 'Lavender Valley',
    'desert_stars' => 'Desert Stars',
    'forest_dawn' => 'Forest Dawn',
    'aurora_lake' => 'Aurora Lake',
    'bamboo_rain' => 'Bamboo Rain',
    'rose_clouds' => 'Rose Clouds',
    _ => 'Ember Hills',
  };

  /// Bundled asset for a built-in preset (clamped, so legacy painted
  /// scene ids from before fall back to Ember Hills).
  static String presetAsset(String v) => switch (clampPreset(v)) {
    'misty_lake' => 'assets/home/wallpaper_misty_lake.jpg',
    'ocean_twilight' => 'assets/home/wallpaper_ocean_twilight.jpg',
    'lavender_valley' => 'assets/home/wallpaper_lavender_valley.jpg',
    'desert_stars' => 'assets/home/wallpaper_desert_stars.jpg',
    'forest_dawn' => 'assets/home/wallpaper_forest_dawn.jpg',
    'aurora_lake' => 'assets/home/wallpaper_aurora_lake.jpg',
    'bamboo_rain' => 'assets/home/wallpaper_bamboo_rain.jpg',
    'rose_clouds' => 'assets/home/wallpaper_rose_clouds.jpg',
    _ => 'assets/home/ember_wallpaper.jpg',
  };
  static String clampPreset(String? v) => presets.contains(v) ? v! : 'ember';

  /// Dim strength choices shown in Appearance (scrim alpha over the image).
  static const List<double> dimChoices = [0.35, 0.55, 0.75];
  static const double defaultDim = 0.55;

  /// Current wallpaper file path (null = none) + dim, for Home/Appearance.
  static final ValueNotifier<
    ({String? path, double dim, String preset, bool showClock})
  >
  state = ValueNotifier((
    path: null,
    dim: defaultDim,
    preset: 'ember',
    showClock: true,
  ));

  static bool _loaded = false;

  static double clampDim(double v) => dimChoices.contains(v) ? v : defaultDim;

  static String dimLabel(double v) => switch (clampDim(v)) {
    0.35 => 'Subtle dim',
    0.75 => 'Strong dim',
    _ => 'Balanced dim',
  };

  /// Loads the saved path/dim once. A path whose file is gone (cleared
  /// storage, restore on a new phone) is dropped, never shown broken.
  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final path = prefs.getString(_kPath);
      final dim = clampDim(prefs.getDouble(_kDim) ?? defaultDim);
      final preset = clampPreset(prefs.getString(_kPreset));
      final showClock = prefs.getBool(_kShowClock) ?? true;
      if (path != null && path.isNotEmpty && await File(path).exists()) {
        state.value = (
          path: path,
          dim: dim,
          preset: preset,
          showClock: showClock,
        );
      } else {
        if (path != null) await prefs.remove(_kPath);
        state.value = (
          path: null,
          dim: dim,
          preset: preset,
          showClock: showClock,
        );
      }
    } catch (_) {
      // No wallpaper is always a safe state.
    }
  }

  /// Picks an image with the system picker and copies it in. Returns an
  /// error message to show, or null on success/cancel.
  static Future<String?> pickAndSet() async {
    final pick = await PlatformService.instance.pickDestination(
      'open',
      mimeType: 'image/*',
    );
    if (pick['ok'] != true) {
      return pick['reason'] == 'cancelled' ? null : 'No image was picked.';
    }
    final uri = pick['uri'] as String?;
    if (uri == null || uri.isEmpty) return 'No image was picked.';
    final res = await PlatformService.instance.setHomeWallpaper(uri);
    if (res['ok'] != true || res['path'] is! String) {
      return switch (res['reason']) {
        'too_large' => 'That image is too large (8 MB max).',
        'not_image' => 'That file is not a readable image.',
        _ => 'Could not use that image as wallpaper.',
      };
    }
    final path = res['path'] as String;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPath, path);
    } catch (_) {}
    state.value = (
      path: path,
      dim: state.value.dim,
      preset: state.value.preset,
      showClock: state.value.showClock,
    );
    return null;
  }

  static Future<void> clear() async {
    await PlatformService.instance.clearHomeWallpaper();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPath);
    } catch (_) {}
    state.value = (
      path: null,
      dim: state.value.dim,
      preset: state.value.preset,
      showClock: state.value.showClock,
    );
  }

  /// Remove any custom photo and return to the default Ember Hills.
  static Future<void> resetToDefault() async {
    if (state.value.path != null) await clear();
    await setPreset('ember');
  }

  static Future<void> setDim(double dim) async {
    final v = clampDim(dim);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kDim, v);
    } catch (_) {}
    state.value = (
      path: state.value.path,
      dim: v,
      preset: state.value.preset,
      showClock: state.value.showClock,
    );
  }

  static Future<void> setPreset(String preset) async {
    final v = clampPreset(preset);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPreset, v);
    } catch (_) {}
    state.value = (
      path: state.value.path,
      dim: state.value.dim,
      preset: v,
      showClock: state.value.showClock,
    );
  }

  static Future<void> setShowClock(bool show) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kShowClock, show);
    } catch (_) {}
    state.value = (
      path: state.value.path,
      dim: state.value.dim,
      preset: state.value.preset,
      showClock: show,
    );
  }

  /// Test seam: reset the one-time load latch.
  @visibleForTesting
  static void resetForTest() {
    _loaded = false;
    state.value = (
      path: null,
      dim: defaultDim,
      preset: 'ember',
      showClock: true,
    );
  }
}
