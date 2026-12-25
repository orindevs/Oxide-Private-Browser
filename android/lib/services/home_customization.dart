import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which Home widgets are shown (Customize Home).
/// Local SharedPreferences only, like the wallpaper choice: layout taste
/// never enters sync or encrypted backup. Shortcuts / Shield stats /
/// Top Sites / Jump back in keep their existing SettingsState toggles;
/// this covers the concept widgets that had no toggle before. Clock
/// visibility stays in HomeWallpaper (its original home); greeting is
/// separate here so the clock can show without the greeting line.
class HomeCustomization {
  HomeCustomization._();

  static const _kGreeting = 'home_show_greeting_v1';
  static const _kWeather = 'home_show_weather_v1';
  static const _kNowPlaying = 'home_show_now_playing_v1';
  static const _kFocus = 'home_show_focus_v1';
  static const _kDragRearrange = 'home_drag_rearrange_v1';

  static final ValueNotifier<
    ({
      bool showGreeting,
      bool showWeather,
      bool showNowPlaying,
      bool showFocus,
      bool dragRearrange,
    })
  >
  state = ValueNotifier((
    showGreeting: true,
    showWeather: true,
    showNowPlaying: true,
    showFocus: true,
    dragRearrange: false,
  ));

  static bool _loaded = false;

  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      state.value = (
        showGreeting: prefs.getBool(_kGreeting) ?? true,
        showWeather: prefs.getBool(_kWeather) ?? true,
        showNowPlaying: prefs.getBool(_kNowPlaying) ?? true,
        showFocus: prefs.getBool(_kFocus) ?? true,
        // Off by default: Home stays clean, no grip handles on the
        // cards, until the user turns rearranging on in Customize.
        dragRearrange: prefs.getBool(_kDragRearrange) ?? false,
      );
    } catch (_) {
      // Defaults (everything shown) are always a safe state.
    }
  }

  static Future<void> _set(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }

  static Future<void> setShowGreeting(bool v) async {
    await _set(_kGreeting, v);
    final s = state.value;
    state.value = (
      showGreeting: v,
      showWeather: s.showWeather,
      showNowPlaying: s.showNowPlaying,
      showFocus: s.showFocus,
      dragRearrange: s.dragRearrange,
    );
  }

  static Future<void> setShowWeather(bool v) async {
    await _set(_kWeather, v);
    final s = state.value;
    state.value = (
      showGreeting: s.showGreeting,
      showWeather: v,
      showNowPlaying: s.showNowPlaying,
      showFocus: s.showFocus,
      dragRearrange: s.dragRearrange,
    );
  }

  static Future<void> setShowNowPlaying(bool v) async {
    await _set(_kNowPlaying, v);
    final s = state.value;
    state.value = (
      showGreeting: s.showGreeting,
      showWeather: s.showWeather,
      showNowPlaying: v,
      showFocus: s.showFocus,
      dragRearrange: s.dragRearrange,
    );
  }

  static Future<void> setShowFocus(bool v) async {
    await _set(_kFocus, v);
    final s = state.value;
    state.value = (
      showGreeting: s.showGreeting,
      showWeather: s.showWeather,
      showNowPlaying: s.showNowPlaying,
      showFocus: v,
      dragRearrange: s.dragRearrange,
    );
  }

  static Future<void> setDragRearrange(bool v) async {
    await _set(_kDragRearrange, v);
    final s = state.value;
    state.value = (
      showGreeting: s.showGreeting,
      showWeather: s.showWeather,
      showNowPlaying: s.showNowPlaying,
      showFocus: s.showFocus,
      dragRearrange: v,
    );
  }

  @visibleForTesting
  static void resetForTest() {
    _loaded = false;
    state.value = (
      showGreeting: true,
      showWeather: true,
      showNowPlaying: true,
      showFocus: true,
      dragRearrange: false,
    );
  }
}
