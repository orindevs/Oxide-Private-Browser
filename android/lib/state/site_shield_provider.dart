import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Hosts where the user turned Shields off. Shared so every open tab and the Settings
/// screen agree. The native engine is updated separately (PlatformService.setSiteShield).
final siteShieldOffProvider = StateProvider<Set<String>>((ref) => <String>{});
