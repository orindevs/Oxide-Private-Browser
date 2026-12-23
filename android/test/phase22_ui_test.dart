import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/web_extensions.dart';

/// Phase 22: Add to Oxide, the store button label, and favicon host matching.
void main() {
  group('Add to Oxide: which links are add-on files', () {
    test('the store file link is an install link', () {
      expect(
        AddonService.isStoreInstallLink('https://addons.mozilla.org/firefox/downloads/file/4123456/ublock_origin-1.77.4.xpi'),
        isTrue,
      );
      expect(
        AddonService.isStoreInstallLink('https://addons.mozilla.org/firefox/downloads/file/4123456/ublock_origin'),
        isTrue,
      );
    });

    test('store page links and other sites are not install links', () {
      // The store page itself is handled by the lookup, not by the download intercept.
      expect(AddonService.isStoreInstallLink('https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/'), isFalse);
      expect(AddonService.isStoreInstallLink('https://example.com/downloads/file/1/ext.xpi'), isFalse);
      expect(AddonService.isStoreInstallLink('https://example.com/ext.xpi'), isFalse);
    });

    test('plain http is refused even on the store host', () {
      expect(AddonService.isStoreInstallLink('http://addons.mozilla.org/firefox/downloads/file/1/a.xpi'), isFalse);
    });
  });

  group('Store page button label (off until the owner approves)', () {
    test('the label is off by default', () {
      expect(addonStoreLabel, isFalse);
      expect(builtInExtensionsScript(darkMode: false, sponsorBlock: false, cookieDismiss: false, paywallBypass: false),
          isEmpty);
    });

    test('when on, the label script only changes the store host and its button text', () {
      expect(addonStoreLabelScript, contains('Add to Oxide'));
      expect(addonStoreLabelScript, contains("location.hostname !== 'addons.mozilla.org'"));
      expect(addonStoreLabelScript, contains("=== 'Add to Firefox'"));
      expect(addonStoreLabelScript, isNot(contains('href')));
    });
  });

  group('Favicons: matched by host', () {
    test('www and the bare host are the same key', () {
      expect(FaviconStore.keyFor('www.youtube.com'), FaviconStore.keyFor('youtube.com'));
      expect(FaviconStore.keyFor('WWW.YouTube.com'), 'youtube.com');
    });
  });
}
