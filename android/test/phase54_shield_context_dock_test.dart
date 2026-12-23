// Phase 54 (17 Dec 2026): Shield site chips, the page long-press menu, and the dock shortcuts.
// Pure-logic checks. The widgets are covered by phase21 (ShieldPopover) and phase19/27 (FloatingNavDock).

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/services/location_privacy.dart';
import 'package:oxide_browser/services/page_context.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/widgets/page_context_sheet.dart';

void main() {
  group('per-site overrides', () {
    test('a JavaScript override for a host applies to its subdomains', () {
      final json = siteOverrideSet('{}', 'example.com', 'javascript', 'block');
      expect(siteOverrideValue(json, 'example.com', 'javascript'), 'block');
      expect(siteOverrideValue(json, 'news.example.com', 'javascript'), 'block');
      expect(siteOverrideValue(json, 'other.org', 'javascript'), isNull);
    });

    test('clearing the last key removes the host entry', () {
      final set = siteOverrideSet('{}', 'example.com', 'location', 'spoof');
      final cleared = siteOverrideSet(set, 'example.com', 'location', null);
      expect(cleared, '{}');
    });

    test('JavaScript falls back to the global setting when there is no override', () {
      const on = SettingsState(siteJavaScript: true);
      const off = SettingsState(siteJavaScript: false);
      expect(siteJavaScriptAllowed(on, 'example.com'), isTrue);
      expect(siteJavaScriptAllowed(off, 'example.com'), isFalse);
      final allowed = SettingsState(
        siteJavaScript: false,
        siteOverridesJson: siteOverrideSet('{}', 'example.com', 'javascript', 'allow'),
      );
      expect(siteJavaScriptAllowed(allowed, 'example.com'), isTrue);
      expect(siteJavaScriptAllowed(allowed, 'other.org'), isFalse);
    });

    test('location choice: per-site override first, then the global mode', () {
      const global = SettingsState(locationMode: LocationMode.blockAll);
      expect(siteLocationChoice(global, 'example.com'), 'block');
      final mocked = SettingsState(
        locationMode: LocationMode.blockAll,
        siteOverridesJson: siteOverrideSet('{}', 'example.com', 'location', 'spoof'),
      );
      expect(siteLocationChoice(mocked, 'example.com'), 'spoof');
      expect(siteLocationChoice(mocked, 'other.org'), 'block');
    });

    test('mock hosts feed the location script config', () {
      final raw = siteOverrideSet('{}', 'maps.example.com', 'location', 'spoof');
      expect(siteMockHosts(raw), ['maps.example.com']);
      final cfg = LocationPrivacyConfig.fromSettings(SettingsState(siteOverridesJson: raw));
      expect(cfg.mockHosts, ['maps.example.com']);
      expect(cfg.spoofsLocation, isTrue);
    });

    test('siteHostOf returns the lower-case host, or empty', () {
      expect(siteHostOf('https://News.Example.com/a?b=1'), 'news.example.com');
      expect(siteHostOf('oxide://home'), '');
      expect(siteHostOf(''), '');
    });
  });

  group('page long-press actions', () {
    test('a standard-tab link gets the full set in order', () {
      expect(
        pageActionsFor(TabKind.standard, hasLink: true, hasImage: false),
        [
          PageAction.openNewTab,
          PageAction.openPrivateTab,
          PageAction.openTorTab,
          PageAction.openContainer,
          PageAction.copyCleanLink,
          PageAction.downloadLink,
          PageAction.shareLink,
        ],
      );
    });

    test('a private tab gets no container and no download', () {
      final actions = pageActionsFor(TabKind.privateTab, hasLink: true, hasImage: true);
      expect(actions, isNot(contains(PageAction.openContainer)));
      expect(actions, isNot(contains(PageAction.downloadLink)));
      expect(actions, isNot(contains(PageAction.saveImage)));
      expect(actions, contains(PageAction.openImageNewTab));
      expect(actions, contains(PageAction.shareImage));
    });

    test('an image gets the image actions, and Save Image is kept on standard tabs', () {
      expect(
        pageActionsFor(TabKind.standard, hasLink: false, hasImage: true),
        [PageAction.openImageNewTab, PageAction.saveImage, PageAction.shareImage],
      );
    });

    test('labels match the spec', () {
      expect(pageActionLabel(PageAction.openTorTab), 'Open in Tor Tab');
      expect(pageActionLabel(PageAction.openContainer), 'Open in Container...');
      expect(pageActionLabel(PageAction.saveImage), 'Save Image');
    });

    test('tracking parameters are removed from the clean link', () {
      final cleaned = cleanPageUrl('https://example.com/post?id=2&si=abc123');
      expect(cleaned, contains('id=2'));
      expect(cleaned, isNot(contains('si=')));
    });
  });

  group('PageContextTarget', () {
    test('maps an image-link longpress event', () {
      final e = GeckoPageEvent.fromRaw({
        'tabId': 't1',
        'type': 'longpress',
        'url': 'https://example.com/page',
        'src': 'https://cdn.example.com/a.jpg',
        'title': 'A title',
        'alt': 'Alt text',
        'kind': 'image',
      });
      final t = PageContextTarget.fromEvent(e);
      expect(t.hasLink, isTrue);
      expect(t.hasImage, isTrue);
      expect(t.srcUrl, 'https://cdn.example.com/a.jpg');
      expect(t.altText, 'Alt text');
      expect(t.type, PageContextType.image);
    });

    test('a plain link has no image', () {
      final t = PageContextTarget.fromEvent(GeckoPageEvent.fromRaw({
        'tabId': 't1',
        'type': 'longpress',
        'url': 'https://example.com/',
        'kind': 'none',
      }));
      expect(t.hasLink, isTrue);
      expect(t.hasImage, isFalse);
      expect(t.type, PageContextType.none);
    });

    test('an unknown kind is treated as none', () {
      final t = PageContextTarget.fromEvent(GeckoPageEvent.fromRaw({
        'tabId': 't1',
        'type': 'longpress',
        'url': '',
        'src': 'https://x.test/a.png',
        'kind': 'weird',
      }));
      expect(t.type, PageContextType.none);
      expect(t.hasImage, isFalse);
    });
  });
}
