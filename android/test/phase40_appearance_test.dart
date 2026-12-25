// Phase 40 (15 Dec 2026): Appearance & Themes redesign.
// Covers the Default Page Text Size clamp (80–200% since 16 Dec 2026), the
// Material You accent with its Ember fallback, the swatch and address-bar widgets, and the
// live mini-browser preview.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_palette.dart';
import 'package:oxide_browser/widgets/appearance_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _ember = Color(0xFFFF6B2B);
const _wallpaper = Color(0xFF3DDC97);

Widget _host(Widget child) => ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(padding: const EdgeInsets.all(16), child: child),
          ),
        ),
      ),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Default Page Text Size (15 Dec 2026)', () {
    // 16 Dec 2026: the range is 80% to 200% (Accessibility). This replaces the 15 Dec 85–150% range.
    test('range is 80% to 200%', () {
      expect(kPageTextScaleMin, 0.80);
      expect(kPageTextScaleMax, 2.00);
    });

    test('out-of-range values are clamped to 80% and 200%', () {
      expect(clampPageTextScale(0.5), 0.80);
      expect(clampPageTextScale(2.0), 2.0);
      expect(clampPageTextScale(3.0), 2.0);
      expect(clampPageTextScale(1.0), 1.0);
      expect(clampPageTextScale(double.nan), 1.0);
    });

    test('setTextScale stores a clamped value', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.read(settingsProvider.notifier).setTextScale(3.0);
      expect(c.read(settingsProvider).textScale, 2.0);
      c.read(settingsProvider.notifier).setTextScale(0.2);
      expect(c.read(settingsProvider).textScale, 0.80);
    });

    test('the default stays 100%', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(settingsProvider).textScale, 1.0);
    });

    testWidgets('the slider shows the percentage and offers a reset', (tester) async {
      double? changed;
      await tester.pumpWidget(_host(PageTextSizeControl(value: 1.25, onChanged: (v) => changed = v)));
      expect(find.text('125%'), findsOneWidget);
      expect(find.text('Reset'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      expect(changed, 1.0);
    });

    testWidgets('no reset button at the default 100%', (tester) async {
      await tester.pumpWidget(_host(PageTextSizeControl(value: 1.0, onChanged: (_) {})));
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Reset'), findsNothing);
    });
  });

  group('Material You accent (15 Dec 2026)', () {
    tearDown(() => applyAppearance(ThemeModeSetting.oledDark, AccentColorSetting.oxideEmber, systemDark: true));

    test('the enum includes materialYou and it round-trips through settings JSON', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final s = settingsStateFromJson({'accentColor': 'materialYou'}, c.read(settingsProvider));
      expect(s.accentColor, AccentColorSetting.materialYou);
    });

    test('uses the wallpaper seed when Android provides one', () {
      applyAppearance(ThemeModeSetting.oledDark, AccentColorSetting.materialYou,
          systemDark: true, systemAccent: _wallpaper);
      expect(OxideColors.accentPrimary, _wallpaper);
      expect(accentSwatchColor(AccentColorSetting.materialYou, systemAccent: _wallpaper), _wallpaper);
    });

    test('falls back to Oxide Ember below Android 12', () {
      applyAppearance(ThemeModeSetting.oledDark, AccentColorSetting.materialYou, systemDark: true);
      expect(OxideColors.accentPrimary, _ember);
      expect(accentAvailable(AccentColorSetting.materialYou), isFalse);
      expect(accentAvailable(AccentColorSetting.materialYou, systemAccent: _wallpaper), isTrue);
      expect(accentAvailable(AccentColorSetting.torViolet), isTrue);
    });

    test('the fixed accents keep their original primary colours', () {
      expect(accentSwatchColor(AccentColorSetting.oxideEmber), _ember);
      expect(accentSwatchColor(AccentColorSetting.torViolet), const Color(0xFFA855F7));
      expect(accentSwatchColor(AccentColorSetting.cobaltBlue), const Color(0xFF3B82F6));
      expect(accentSwatchColor(AccentColorSetting.emerald), const Color(0xFF22C55E));
    });

    test('labels match the spec names', () {
      expect(accentLabel(AccentColorSetting.oxideEmber), 'Oxide Ember');
      expect(accentLabel(AccentColorSetting.torViolet), 'Tor Violet');
      expect(accentLabel(AccentColorSetting.cobaltBlue), 'Cobalt Blue');
      expect(accentLabel(AccentColorSetting.emerald), 'Emerald');
      expect(accentLabel(AccentColorSetting.monochrome), 'Monochrome');
      expect(accentLabel(AccentColorSetting.materialYou), 'Material You');
      expect(themeModeLabel(ThemeModeSetting.system), 'System Follow');
    });

    testWidgets('the section label shows the active accent name', (tester) async {
      await tester.pumpWidget(_host(const AccentSectionLabel(name: 'Tor Violet')));
      expect(find.textContaining('ACCENT COLOR'), findsOneWidget);
      expect(find.textContaining('Tor Violet'), findsOneWidget);
    });

    testWidgets('tapping Material You without Android 12 explains and keeps the choice', (tester) async {
      final semantics = tester.ensureSemantics();
      AccentColorSetting? picked;
      await tester.pumpWidget(_host(AccentSwatchRow(
        selected: AccentColorSetting.oxideEmber,
        onChanged: (a) => picked = a,
      )));
      await tester.tap(find.bySemanticsLabel('Material You accent, needs Android 12 or newer'));
      await tester.pump();
      expect(picked, isNull);
      expect(find.text('Material You needs Android 12 or newer.'), findsOneWidget);
      // Clear the toast timer, so no timer is left pending.
      await tester.pump(const Duration(seconds: 3));
      semantics.dispose();
    });

    testWidgets('tapping a fixed swatch selects it', (tester) async {
      final semantics = tester.ensureSemantics();
      AccentColorSetting? picked;
      await tester.pumpWidget(_host(AccentSwatchRow(
        selected: AccentColorSetting.oxideEmber,
        onChanged: (a) => picked = a,
      )));
      await tester.tap(find.bySemanticsLabel('Emerald accent'));
      await tester.pump();
      expect(picked, AccentColorSetting.emerald);
      semantics.dispose();
    });
  });

  group('Address bar wireframe cards (15 Dec 2026)', () {
    testWidgets('both cards are shown and tapping Bottom selects it', (tester) async {
      final semantics = tester.ensureSemantics();
      AddressBarPosition? picked;
      await tester.pumpWidget(_host(AddressBarChoice(
        value: AddressBarPosition.top,
        onChanged: (p) => picked = p,
      )));
      expect(find.text('Top'), findsOneWidget);
      expect(find.text('Bottom'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      await tester.tap(find.text('Bottom'));
      expect(picked, AddressBarPosition.bottom);
      semantics.dispose();
    });
  });

  group('Live mini-browser preview (15 Dec 2026)', () {
    testWidgets('the address pill moves to the bottom when the bar is at the bottom', (tester) async {
      Future<AnimatedPositioned> pill(bool bottom) async {
        await tester.pumpWidget(_host(MiniBrowser(
          barAtBottom: bottom,
          compactDock: false,
          textScale: 1.0,
          accent: _ember,
          dialInitials: const ['G', 'W'],
        )));
        await tester.pumpAndSettle();
        return tester.widget<AnimatedPositioned>(find.byKey(const ValueKey('preview-address-bar')));
      }

      final top = await pill(false);
      expect(top.top, isNotNull);
      expect(top.bottom, isNull);

      final bottom = await pill(true);
      expect(bottom.bottom, isNotNull);
      expect(bottom.top, isNull);
    });

    testWidgets('the preview renders in the compact dock mode without overflow', (tester) async {
      await tester.pumpWidget(_host(const MiniBrowser(
        barAtBottom: true,
        compactDock: true,
        textScale: 1.5,
        accent: _ember,
        dialInitials: ['A', 'B', 'C', 'D'],
      )));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Bottom bar style (21 Dec 2026)', () {
    test('dockStyle defaults to floating and round-trips through settings JSON', () {
      expect(const SettingsState().dockStyle, DockStyle.floating);
      final docked = const SettingsState().copyWith(dockStyle: DockStyle.docked);
      expect(docked.dockStyle, DockStyle.docked);
      final json = docked.toJson();
      expect(json['dockStyle'], 'docked');
      final back = settingsStateFromJson(json, const SettingsState());
      expect(back.dockStyle, DockStyle.docked);
      expect(const SettingsState().toJson()['dockStyle'], 'floating');
    });

    test('an unknown or wrong-typed dockStyle falls back to floating', () {
      expect(settingsStateFromJson({'dockStyle': 'sideways'}, const SettingsState()).dockStyle, DockStyle.floating);
      expect(settingsStateFromJson({'dockStyle': 7}, const SettingsState()).dockStyle, DockStyle.floating);
    });

    test('a damaged settings payload keeps the defaults instead of failing startup', () async {
      SharedPreferences.setMockInitialValues({'settings_v1': 'this is not json'});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(settingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final s = container.read(settingsProvider);
      expect(s.dockStyle, DockStyle.floating);
      expect(s.dockMode, const SettingsState().dockMode);
    });

    test('a payload that is valid JSON but not an object keeps the defaults', () async {
      SharedPreferences.setMockInitialValues({'settings_v1': '[1,2,3]'});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(settingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(container.read(settingsProvider).dockStyle, DockStyle.floating);
    });

    test('setDockStyle stores the choice', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(settingsProvider.notifier).setDockStyle(DockStyle.docked);
      expect(container.read(settingsProvider).dockStyle, DockStyle.docked);
    });

    testWidgets('the picker shows both cards with the spec subtitles', (tester) async {
      await tester.pumpWidget(_host(DockStylePicker(value: DockStyle.floating, onChanged: (_) {})));
      expect(find.text('Floating Pill'), findsOneWidget);
      expect(find.text('Floating \u00B7 Hides on scroll'), findsOneWidget);
      expect(find.text('Full-Width Bar'), findsOneWidget);
      expect(find.text('Edge-to-edge \u00B7 Zero overlap'), findsOneWidget);
    });

    testWidgets('tapping a card toggles settingsProvider.dockStyle', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) {
              final s = ref.watch(settingsProvider);
              return DockStylePicker(
                value: s.dockStyle,
                onChanged: ref.read(settingsProvider.notifier).setDockStyle,
              );
            }),
          ),
        ),
      ));
      expect(container.read(settingsProvider).dockStyle, DockStyle.floating);
      await tester.tap(find.text('Full-Width Bar'));
      await tester.pump();
      expect(container.read(settingsProvider).dockStyle, DockStyle.docked);
      await tester.tap(find.text('Floating Pill'));
      await tester.pump();
      expect(container.read(settingsProvider).dockStyle, DockStyle.floating);
    });

    testWidgets('the selected card shows the corner checkmark and the accent border', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_host(DockStylePicker(value: DockStyle.docked, onChanged: (_) {})));
      await tester.pumpAndSettle();
      final selected = find.bySemanticsLabel(RegExp('Full-Width Bar.*selected'));
      expect(selected, findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Floating Pill.*selected')), findsNothing);
      semantics.dispose();
    });
  });

  group('onAccent contrast (25 Dec 2026)', () {
    tearDown(() => applyAppearance(ThemeModeSetting.oledDark,
        AccentColorSetting.oxideEmber,
        systemDark: true));
    test('white/monochrome accents get dark ink, ember gets white', () {
      applyAppearance(ThemeModeSetting.oledDark, AccentColorSetting.white,
          systemDark: true);
      expect(OxideColors.accentPrimary, const Color(0xFFFFFFFF));
      expect(OxideColors.onAccent, isNot(OxideColors.white));
      // Switch thumb must not be white on the white track.
      final thumb = OxideColors.switchTheme.thumbColor!
          .resolve({WidgetState.selected});
      expect(thumb, OxideColors.onAccent);
      applyAppearance(
          ThemeModeSetting.oledDark, AccentColorSetting.monochrome,
          systemDark: true);
      expect(OxideColors.onAccent, isNot(OxideColors.white));
      applyAppearance(
          ThemeModeSetting.oledDark, AccentColorSetting.oxideEmber,
          systemDark: true);
      expect(OxideColors.onAccent, OxideColors.white);
    });
  });
}
