import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/addon_service.dart';

void main() {
  group('store page links (D14)', () {
    test('a locale page link gives the add-on name', () {
      expect(AddonService.storePageSlug('https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/'), 'ublock-origin');
    });
    test('a page link without a locale gives the name', () {
      expect(AddonService.storePageSlug('https://addons.mozilla.org/firefox/addon/ublock-origin'), 'ublock-origin');
    });
    test('a page link with a sub-page still gives the name', () {
      expect(AddonService.storePageSlug('https://addons.mozilla.org/en-GB/firefox/addon/ublock-origin/reviews/?x=1'), 'ublock-origin');
    });
    test('a direct file link is not a page link', () {
      expect(AddonService.storePageSlug('https://addons.mozilla.org/firefox/downloads/file/123/ublock-origin-1.77.4.xpi'), isNull);
    });
    test('a non-store link is not a page link', () {
      expect(AddonService.storePageSlug('https://example.com/firefox/addon/x/'), isNull);
      expect(AddonService.storePageSlug('http://addons.mozilla.org/firefox/addon/x/'), isNull);
    });
    test('urlRefusal still accepts the store page', () {
      expect(AddonService.urlRefusal('https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/'), isNull);
    });
  });

  group('store reply (lookup by name)', () {
    test('the install file address is read from current_version.file.url', () {
      const body = '{"current_version":{"file":{"url":"https://addons.mozilla.org/firefox/downloads/file/1/x-1.0.xpi","status":"public"}}}';
      expect(AddonService.fileUrlFromApi(body), 'https://addons.mozilla.org/firefox/downloads/file/1/x-1.0.xpi');
    });
    test('a file on another host is refused', () {
      const body = '{"current_version":{"file":{"url":"https://evil.example/x.xpi"}}}';
      expect(AddonService.fileUrlFromApi(body), isNull);
    });
    test('a file that is not public is refused', () {
      const body = '{"current_version":{"file":{"url":"https://addons.mozilla.org/firefox/downloads/file/1/x.xpi","status":"disabled"}}}';
      expect(AddonService.fileUrlFromApi(body), isNull);
    });
    test('a reply with no version is refused', () {
      expect(AddonService.fileUrlFromApi('{"current_version":null}'), isNull);
      expect(AddonService.fileUrlFromApi('not json'), isNull);
    });
  });

  group('plain-English install errors', () {
    test('known codes have a plain reason', () {
      expect(AddonService.explain('not_found'), contains('No add-on with that name'));
      expect(AddonService.explain('network'), contains('Could not reach'));
      expect(AddonService.explain('no_file'), contains('no installable file'));
    });
    test('an unknown engine message stays off screen (plain text instead)', () {
      final msg = AddonService.explain('Add-on signature is invalid', detail: 'Add-on signature is invalid');
      expect(msg, isNot(contains('signature is invalid')));
      expect(msg, contains('Install failed'));
      expect(msg, contains('Nothing was changed'));
    });
    test('a bare install_failed says the engine could not install', () {
      expect(AddonService.explain('install_failed', detail: 'install_failed'), contains('could not install'));
    });
    test('a very long engine message is cut short', () {
      final long = 'x' * 400;
      expect(AddonService.explain(long).length, lessThan(220));
    });
  });
}
