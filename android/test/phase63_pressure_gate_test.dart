// Phase 63 (19 Dec 2026): source pins for the three cold-start and pressure fixes.
// These are source pins. They do not prove device behaviour; see AUDIT.md Phase 63 for the device checks.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  const kotlin = 'android/app/src/main/kotlin/org/oxide/browser';

  group('memory pressure (TabManager)', () {
    final tabs = _read('$kotlin/TabManager.kt');

    // 19 Dec 2026 (round 2): trim only at RUNNING_CRITICAL (15) or at BACKGROUND (40) and above. UI_HIDDEN (20) never trims.
    test('UI hidden (20) never trims: the gate returns before any session is released', () {
      final start = tabs.indexOf('fun onMemoryPressure(level: Int)');
      expect(start, greaterThan(-1));
      final end = tabs.indexOf('fun onLowMemory', start);
      final body = tabs.substring(start, end);
      final gate = body.indexOf(
        'val trims = level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL || level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND',
      );
      final release = body.indexOf('releaseBackground(keep)');
      expect(gate, greaterThan(-1));
      expect(
        release,
        greaterThan(gate),
        reason: 'the gate must come before any release',
      );
      expect(body.substring(gate, release), contains('return'));
      expect(body, isNot(contains('TRIM_MEMORY_UI_HIDDEN')));
    });

    test('MODERATE (60) and above release every inactive background session, lower trims keep one', () {
      expect(
        tabs,
        contains(
          'val keep = if (level >= ComponentCallbacks2.TRIM_MEMORY_MODERATE) 0 else 1',
        ),
      );
    });

    test('the shown tab is never a release candidate', () {
      // Split view: isShown covers both panes (shownId and secondaryId), so
      // neither visible tab is a release candidate.
      expect(tabs, contains('it.page != null && !isShown(it.id) &&'));
      expect(
        tabs,
        contains(
          'fun isShown(id: String): Boolean = id == shownId || id == secondaryId',
        ),
      );
    });
  });

  group('uBlock and page gate (UBlockExtension, PageScriptExtension)', () {
    final ublock = _read('$kotlin/UBlockExtension.kt');
    final pse = _read('$kotlin/PageScriptExtension.kt');

    test('startup reuses uBlock found by list(); a missing one installs by default in the background', () {
      expect(ublock, isNot(contains('ensureBuiltIn(')));
      expect(ublock, contains('webExtensionController.list()'));
      expect(
        ublock,
        contains('webExtensionController.install(STORE_URL, method)'),
      );
    });

    test('page loads wait for the page-script steps, never for uBlock (restored gating)', () {
      expect(pse, contains('rules.whenReady(step)'));
      expect(pse, contains('tweaks.whenReady(step)'));
      expect(pse, isNot(contains('UBlockExtension.whenReady')));
    });
  });
}
