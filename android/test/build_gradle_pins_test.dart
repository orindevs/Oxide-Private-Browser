// Build fixes (user report: manifest merger failure on ${applicationName}, and BuildConfig unresolved in BootLogger.kt).
// [source pin] Text checks on android/app/build.gradle. No device and no Gradle run in this test.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  final gradle = _read('android/app/build.gradle');
  final boot = _read('android/app/src/main/kotlin/org/oxide/browser/BootLogger.kt');

  group('manifest placeholders keep Flutter applicationName', () {
    test('[source pin] oxideImpeller is merged into the map, not assigned over it', () {
      expect(gradle, contains('manifestPlaceholders["oxideImpeller"] = (project.findProperty("oxideImpeller") ?: "true")'));
      // A plain assignment replaces the map and drops applicationName set by the Flutter plugin.
      expect(gradle, isNot(contains('manifestPlaceholders = [')));
    });

    test('[source pin] the app does not hardcode applicationName (Flutter supplies android.app.Application)', () {
      expect(gradle, isNot(contains('["applicationName"] =')));
      expect(gradle, isNot(contains('applicationName =')));
    });
  });

  group('BuildConfig is generated for BootLogger', () {
    test('[source pin] buildFeatures enables buildConfig inside android {}', () {
      final android = gradle.substring(gradle.indexOf('android {'), gradle.indexOf('flutter {'));
      expect(android, contains('buildFeatures {'));
      expect(android, contains('buildConfig = true'));
    });

    test('[source pin] BootLogger still gates on BuildConfig.DEBUG', () {
      expect(boot, contains('val enabled: Boolean = BuildConfig.DEBUG'));
    });
  });
}
