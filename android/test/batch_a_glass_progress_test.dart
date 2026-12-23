import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';
import 'package:oxide_browser/widgets/oxide_layout.dart';
import 'package:oxide_browser/widgets/oxide_progress.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

String _src(String path) => File(path).readAsStringSync();

void main() {
  tearDown(() {
    OxideGlass.apply(GlassStyle.subtle);
    OxideGlass.applySystemSolid(false);
  });

  group('auto-solid glass', () {
    testWidgets('Battery Saver flag forces solid, then restores choice', (
      tester,
    ) async {
      OxideGlass.apply(GlassStyle.vivid);
      await tester.pumpWidget(
        _wrap(const OxideGlassSheet(child: Text('sheet'))),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);

      OxideGlass.applySystemSolid(true);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(OxideGlass.style, GlassStyle.vivid, reason: 'choice untouched');

      OxideGlass.applySystemSolid(false);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('solid sheet variant never blurs (Private/Tor)', (
      tester,
    ) async {
      OxideGlass.apply(GlassStyle.vivid);
      await tester.pumpWidget(
        _wrap(const OxideGlassSheet(solid: true, child: Text('private'))),
      );
      expect(find.byType(BackdropFilter), findsNothing);
    });

    test('native feeds power-save + reduce-transparency', () {
      final kt = _src(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      expect(kt, contains('ACTION_POWER_SAVE_MODE_CHANGED'));
      expect(kt, contains('isPowerSaveMode'));
      expect(kt, contains('reduce_transparency'));
      expect(kt, contains('getGlassSystemState'));
      final dart = _src('lib/main.dart');
      expect(dart, contains('glassSystemState'));
      expect(dart, contains('applySystemSolid'));
    });
  });

  group('glass sheet sweep', () {
    test('converted sheets use OxideGlassSheet', () {
      const files = [
        'lib/widgets/link_actions_sheet.dart',
        'lib/widgets/recently_closed_sheet.dart',
        'lib/widgets/address_bar_menu.dart',
        'lib/widgets/download_media_sheet.dart',
        'lib/widgets/spaces_switcher.dart',
        'lib/widgets/command_palette_sheet.dart',
        'lib/widgets/addon_install_sheet.dart',
        'lib/widgets/page_context_sheet.dart',
        'lib/widgets/settings_kit.dart',
        'lib/widgets/floating_nav_dock.dart',
        'lib/widgets/peek_preview.dart',
        'lib/screens/container_sheets.dart',
        'lib/screens/tab_grid_screen.dart',
        'lib/screens/notes_screen.dart',
        'lib/screens/browser_shell.dart',
        'lib/screens/home_screen.dart',
        'lib/screens/extensions_screen.dart',
        'lib/screens/browser_screen.dart',
      ];
      for (final f in files) {
        expect(_src(f), contains('OxideGlassSheet'), reason: f);
      }
    });

    test('Reader/vault/Private/Tor/error surfaces stay solid', () {
      // No glass sheet in these files at all.
      for (final f in [
        'lib/screens/reader_view.dart',
        'lib/widgets/onion_circuit_sheet.dart',
        'lib/widgets/load_error_card.dart',
        'lib/screens/password_generator_sheet.dart',
      ]) {
        expect(_src(f), isNot(contains('OxideGlassSheet')), reason: f);
      }
      // Vault pickers in browser_screen keep the opaque surface.
      final browser = _src('lib/screens/browser_screen.dart');
      expect(browser, contains('showModalBottomSheet<VaultEntry>'));
      final vault = browser.substring(
        browser.indexOf('showModalBottomSheet<VaultEntry>'),
      );
      expect(
        vault.substring(0, 400),
        contains('backgroundColor: OxideColors.surfaceElevated'),
      );
      // Private/Tor variants of converted sheets force solid.
      expect(
        _src('lib/widgets/link_actions_sheet.dart'),
        contains('solid: source != TabKind.standard'),
      );
      expect(
        _src('lib/widgets/page_context_sheet.dart'),
        contains('solid: widget.source != TabKind.standard'),
      );
      expect(
        _src('lib/widgets/peek_preview.dart'),
        contains('solid: data.source != TabKind.standard'),
      );
    });
  });

  group('honest progress', () {
    testWidgets('determinate shows matching percent and cancel', (
      tester,
    ) async {
      var cancelled = false;
      await tester.pumpWidget(
        _wrap(
          OxideProgress(
            label: 'Updating…',
            fraction: 0.42,
            detail: 'List 2 of 5',
            onCancel: () => cancelled = true,
          ),
        ),
      );
      expect(find.text('42%'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, 0.42);
      final cancel = find.widgetWithText(TextButton, 'Cancel');
      expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
      await tester.tap(cancel);
      expect(cancelled, isTrue);
    });

    testWidgets('unknown total invents no percent', (tester) async {
      await tester.pumpWidget(
        _wrap(const OxideProgress(label: 'Installing…', detail: 'Stage 1')),
      );
      expect(find.textContaining('%'), findsNothing);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull);
      expect(OxideProgress.percentOf(null), isNull);
      expect(OxideProgress.percentOf(1.4), 100);
    });

    test('filter download reports progress and cancels natively', () {
      final kt = _src(
        'android/app/src/main/kotlin/org/oxide/browser/FilterDownloader.kt',
      );
      expect(kt, contains('cancelDownload'));
      expect(kt, contains('onProgress'));
      expect(kt, contains('"cancelled" to true'));
      final settings = _src('lib/screens/settings_screen.dart');
      expect(settings, contains('filterUpdateProgress'));
      expect(settings, contains('cancelFilterDownload'));
      expect(settings, contains('Update cancelled'));
    });

    test('NAS upload/download report real bytes and cancel', () {
      final nas = _src('lib/services/nas_backup.dart');
      expect(nas, contains('onProgress'));
      expect(nas, contains('cancelActive'));
      expect(nas, contains('NasErrorKind.cancelled'));
      final screen = _src('lib/screens/nas_backup_screen.dart');
      expect(screen, contains('OxideProgress'));
      expect(screen, contains('cancelActive'));
    });

    test('extension install names its stage, no fake percent', () {
      final ext = _src('lib/screens/extensions_screen.dart');
      expect(ext, contains('Downloading and installing extension…'));
      // Honest progress: a stage name with an ellipsis, never a percent.
      expect(ext, isNot(contains('Downloading and installing extension:')));
    });

    test('media download shows percent bar and cancel', () {
      final p2 = _src('lib/screens/p2_screens.dart');
      expect(p2, contains('Downloading for offline'));
      expect(p2, contains('_cancelDownload'));
      final downloads = _src('lib/screens/downloads_screen.dart');
      expect(downloads, contains('}% · '));
    });
  });

  group('empty/loading/error triad', () {
    testWidgets('loading is labelled, error retries at 44dp', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: [
              const OxideLoadingState(compact: true, label: 'Loading notes…'),
              OxideErrorState(
                compact: true,
                title: 'Could not load notes',
                message: 'Still on this device.',
                onRetry: () => retried = true,
              ),
              const OxideEmptyState(
                compact: true,
                icon: 'file_text',
                title: 'No notes yet',
                message: 'Write one.',
              ),
            ],
          ),
        ),
      );
      expect(find.text('Loading notes…'), findsOneWidget);
      expect(find.text('Could not load notes'), findsOneWidget);
      expect(find.text('No notes yet'), findsOneWidget);
      final retry = find.widgetWithText(FilledButton, 'Retry');
      expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
      await tester.tap(retry);
      expect(retried, isTrue);
    });

    test('newest surfaces wire the triad', () {
      for (final f in [
        'lib/screens/extensions_screen.dart',
        'lib/screens/notes_screen.dart',
        'lib/screens/profiles_screen.dart',
        'lib/screens/nas_backup_screen.dart',
      ]) {
        final s = _src(f);
        expect(s, contains('OxideLoadingState'), reason: f);
        expect(s, contains('OxideErrorState'), reason: f);
      }
      expect(
        _src('lib/screens/nas_backup_screen.dart'),
        contains('OxideEmptyState'),
      );
    });
  });

  group('44dp targets', () {
    test('theme minimums and no compact/shrink-wrap targets', () {
      final main = _src('lib/main.dart');
      expect(main, contains('minimumSize: const Size(44, 44)'));
      expect(main, contains('iconButtonTheme'));
      expect(main, contains('minTileHeight: 44'));
      for (final dir in ['lib/screens', 'lib/widgets']) {
        for (final f in Directory(dir).listSync().whereType<File>()) {
          if (!f.path.endsWith('.dart')) continue;
          final s = f.readAsStringSync();
          expect(s, isNot(contains('VisualDensity.compact')), reason: f.path);
          expect(
            s,
            isNot(contains('MaterialTapTargetSize.shrinkWrap')),
            reason: f.path,
          );
        }
      }
    });
  });
}
