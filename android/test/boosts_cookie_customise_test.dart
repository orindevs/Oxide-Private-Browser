// Boosts + element zapper storage, cookie-consent auto-reject rules, and
// customisable toolbar/menu layout (local only, no network).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/customise_screen.dart';
import 'package:oxide_browser/services/cookie_consent.dart';
import 'package:oxide_browser/services/customise_layout.dart';
import 'package:oxide_browser/services/site_boosts.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

void main() {
  group('Site boosts storage', () {
    test('round-trips and drops empty/invalid entries', () {
      final raw = siteBoostSet(
        '{}',
        'Example.COM',
        const SiteBoost(darken: true, fontPct: 125, hidden: ['.banner']),
      );
      final boost = siteBoostFor(
        SettingsState(siteBoostsJson: raw),
        'example.com',
      );
      expect(boost.darken, isTrue);
      expect(boost.fontPct, 125);
      expect(boost.hidden, ['.banner']);
      // Clearing back to empty removes the host entirely.
      expect(siteBoostSet(raw, 'example.com', const SiteBoost()), '{}');
      // Malformed JSON and out-of-range font are dropped, not thrown.
      expect(parseSiteBoosts('not json'), isEmpty);
      expect(parseSiteBoosts('{"a.com":{"fontPct":999}}'), isEmpty);
    });

    test('parent domain applies, public suffix never does', () {
      final raw = siteBoostSet(
        '{}',
        'example.co.uk',
        const SiteBoost(widen: true),
      );
      final s = SettingsState(siteBoostsJson: raw);
      expect(siteBoostFor(s, 'www.example.co.uk').widen, isTrue);
      expect(siteBoostFor(s, 'other.co.uk').widen, isFalse);
      final suffixRaw = siteBoostSet(
        '{}',
        'co.uk',
        const SiteBoost(widen: true),
      );
      final s2 = SettingsState(siteBoostsJson: suffixRaw);
      expect(siteBoostFor(s2, 'example.co.uk').widen, isFalse);
    });

    test('zapper selectors are sanitised and capped', () {
      expect(cleanBoostSelector('#promo > div.banner'), '#promo > div.banner');
      expect(cleanBoostSelector('div:nth-of-type(2)'), isNotNull);
      // CSS injection attempts are refused.
      expect(cleanBoostSelector('div{display:none}'), isNull);
      expect(cleanBoostSelector('a; background:url(x)'), isNull);
      expect(cleanBoostSelector('@import "evil"'), isNull);
      expect(cleanBoostSelector(''), isNull);
      var raw = '{}';
      raw = siteBoostAddHidden(raw, 'a.com', '.ad');
      raw = siteBoostAddHidden(raw, 'a.com', '.ad'); // duplicate: no-op
      raw = siteBoostAddHidden(raw, 'a.com', 'x{y:z}'); // unsafe: no-op
      expect(parseSiteBoosts(raw)['a.com']!.hidden, ['.ad']);
      raw = siteBoostRemoveHidden(raw, 'a.com', '.ad');
      expect(parseSiteBoosts(raw), isEmpty);
    });

    test('CSS covers darken/widen/images/font/hidden', () {
      final css = siteBoostCss(
        const SiteBoost(
          darken: true,
          widen: true,
          hideImages: true,
          fontPct: 110,
          hidden: ['.promo'],
        ),
      );
      expect(css, contains('invert(1)'));
      expect(css, contains('max-width:100%'));
      expect(css, contains('visibility:hidden'));
      expect(css, contains('font-size:110%'));
      expect(css, contains('.promo{display:none !important}'));
    });

    test('script is empty with no boosts, host-scoped otherwise', () {
      expect(siteBoostScript(const SettingsState()), '');
      final raw = siteBoostSet(
        '{}',
        'example.com',
        const SiteBoost(hideSticky: true, darken: true),
      );
      final script = siteBoostScript(SettingsState(siteBoostsJson: raw));
      expect(script, contains('example.com'));
      expect(script, contains('oxide-boost'));
      expect(script, contains('data-oxide-sticky'));
    });
  });

  group('Cookie-consent auto-reject', () {
    test('global toggle and per-site exception/force', () {
      const on = SettingsState();
      expect(on.cookieAutoReject, isTrue);
      expect(cookieAutoRejectFor(on, 'example.com'), isTrue);
      final exception = SettingsState(
        siteOverridesJson: siteOverrideSet(
          '{}',
          'example.com',
          'cookieConsent',
          'allow',
        ),
      );
      expect(cookieAutoRejectFor(exception, 'example.com'), isFalse);
      expect(cookieAutoRejectFor(exception, 'www.example.com'), isFalse);
      expect(cookieAutoRejectFor(exception, 'other.com'), isTrue);
      final forced = SettingsState(
        cookieAutoReject: false,
        siteOverridesJson: siteOverrideSet(
          '{}',
          'example.com',
          'cookieConsent',
          'block',
        ),
      );
      expect(cookieAutoRejectFor(forced, 'example.com'), isTrue);
      expect(cookieAutoRejectFor(forced, 'other.com'), isFalse);
    });

    test('script never targets accept controls', () {
      final script = cookieConsentScript(const SettingsState());
      expect(script, contains('#onetrust-reject-all-handler'));
      expect(script, contains('reject all'));
      expect(script, contains('only necessary'));
      // No accept-all selector is ever clicked: accept words only appear
      // in the refusal list.
      for (final sel in kCookieRejectSelectors) {
        expect(sel.toLowerCase(), isNot(contains('accept')));
        // 'disagree' is a reject control; a plain agree/consent one is not.
        expect(
          sel
              .toLowerCase()
              .replaceAll('disagree', '')
              .replaceAll('without-agreeing', ''),
          isNot(contains('agree')),
        );
      }
      expect(kCookieRejectLabels, isNot(contains('accept all')));
      // Off globally with no forced site: no script at all.
      expect(
        cookieConsentScript(const SettingsState(cookieAutoReject: false)),
        '',
      );
    });

    test('cookieConsent override survives override parsing', () {
      final raw = siteOverrideSet('{}', 'a.com', 'cookieConsent', 'allow');
      expect(siteOverrideValue(raw, 'a.com', 'cookieConsent'), 'allow');
    });
  });

  group('Customise layout', () {
    test('defaults, sanitising, protected ids', () {
      expect(parseCustomiseLayout('{}').isDefault, isTrue);
      expect(parseCustomiseLayout('junk').isDefault, isTrue);
      final layout = parseCustomiseLayout(
        '{"menuOrder":["downloads","bogus","settings"],'
        '"menuHidden":["settings","history"],'
        '"toolbarHidden":["menu","burn"],'
        '"toolbarOrder":["menu","search"]}',
      );
      expect(layout.menuOrder.first, 'downloads');
      expect(layout.menuOrder, containsAll(kMenuItemIds));
      expect(layout.menuHidden, {'history'}); // settings protected
      expect(layout.toolbarHidden, {'burn'}); // menu protected
      expect(layout.visibleToolbar.first, 'menu');
      expect(layout.visibleToolbar, isNot(contains('burn')));
      // Share-as-QR row removed (20 Dec 2026): a stored layout naming it
      // drops the id from order and hidden instead of resurrecting it.
      expect(kMenuItemIds, isNot(contains('shareQr')));
      expect(kMenuItemLabels.containsKey('shareQr'), isFalse);
      final stale = parseCustomiseLayout(
        '{"menuOrder":["shareQr","settings"],'
        '"menuHidden":["shareQr"]}',
      );
      expect(stale.menuOrder, isNot(contains('shareQr')));
      expect(stale.menuHidden, isNot(contains('shareQr')));
    });

    test('movedOrder follows ReorderableListView index convention', () {
      expect(movedOrder(['a', 'b', 'c'], 0, 3), ['b', 'c', 'a']);
      expect(movedOrder(['a', 'b', 'c'], 2, 0), ['c', 'a', 'b']);
      expect(movedOrder(['a', 'b', 'c'], 1, 1), ['a', 'b', 'c']);
    });

    test('settings JSON round-trips the new fields', () {
      const s = SettingsState(
        cookieAutoReject: false,
        siteBoostsJson: '{"a.com":{"darken":true}}',
        customiseLayoutJson: '{"menuHidden":["history"]}',
      );
      final back = settingsStateFromJson(s.toJson(), const SettingsState());
      expect(back.cookieAutoReject, isFalse);
      expect(back.siteBoostsJson, s.siteBoostsJson);
      expect(back.customiseLayoutJson, s.customiseLayoutJson);
    });
  });

  group('Menu and toolbar honour the layout', () {
    Widget menuHost(CustomiseLayout layout) => MaterialApp(
      home: Scaffold(
        body: OverflowMenuSheet(
          anchorRect: const Rect.fromLTWH(340, 780, 40, 40),
          bottomClearance: 56,
          layout: layout,
          onOpenSettings: () {},
          onNewTab: () {},
          onNewPrivateTab: () {},
          onOpenBookmarks: () {},
          onOpenHistory: () {},
          onOpenDownloads: () {},
          onFindInPage: () {},
          onToggleReader: () {},
          onToggleDesktop: () {},
          onOpenShields: () {},
          onForward: () {},
          onBookmark: () {},
          onSaveOffline: () {},
          onShareClean: () {},
        ),
      ),
    );

    testWidgets('hidden menu rows are gone, order is honoured', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final layout = parseCustomiseLayout(
        '{"menuOrder":["downloads","settings"],'
        '"menuHidden":["history","bookmarks"]}',
      );
      await tester.pumpWidget(menuHost(layout));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('History'), findsNothing);
      expect(find.text('Bookmarks'), findsNothing);
      expect(find.text('Downloads'), findsWidgets);
      expect(
        tester.getTopLeft(find.text('Downloads').first).dy,
        lessThan(tester.getTopLeft(find.text('Settings')).dy),
      );
      // Site controls (unified boosts/cookie entry) still present by default.
      expect(find.text('Site controls'), findsOneWidget);
    });

    testWidgets('hidden toolbar buttons are gone, menu stays', (tester) async {
      final layout = parseCustomiseLayout(
        '{"toolbarHidden":["burn","search","menu"],'
        '"toolbarOrder":["tabs","newTab","menu","search","burn","shortcut"]}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FloatingNavDock(
              tabCount: 3,
              layout: layout,
              onSearch: () {},
              onNewTab: () {},
              onNewPrivateTab: () {},
              onNewOnionTab: () {},
              onTabs: () {},
              onBurn: () {},
              onMore: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      Finder icon(String name) =>
          find.byWidgetPredicate((w) => w is OxideIcon && w.name == name);
      expect(icon('burn_flame'), findsNothing);
      expect(icon('search'), findsNothing);
      expect(icon('more_vert'), findsOneWidget);
    });

    testWidgets('customise screen lists toolbar and menu sections', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith((ref) => SettingsNotifier()),
          ],
          child: const MaterialApp(home: CustomiseScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('Customise toolbar & menu'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('TOOLBAR'), findsOneWidget);
      expect(find.text('Search'), findsOneWidget);
      expect(find.text('Always shown'), findsWidgets);
    });
  });
}
