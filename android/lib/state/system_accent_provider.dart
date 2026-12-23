import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';

/// Android 12+ wallpaper colours for the Material You accent.
/// `[primary, accent2, accent3, light primary]`, or null when the phone cannot provide them.
/// Read once at start-up and again when the app resumes (the wallpaper may have changed).
final systemAccentProvider = FutureProvider<List<Color>?>((ref) async {
  final res = await PlatformService.instance.systemAccentColors();
  if (res['ok'] != true) return null;
  final raw = res['colors'];
  if (raw is! List) return null;
  final colors = [for (final v in raw) if (v is int) Color(v)];
  return colors.length >= 4 ? colors : null;
});
