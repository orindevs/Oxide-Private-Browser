// Security audit 2026-12-24: screens/widgets/state/models fixes.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/batch_b_models.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/models/reading_item.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_group.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/widgets/addon_install_sheet.dart';
import 'package:oxide_browser/widgets/error_recovery_panel.dart';
import 'package:oxide_browser/widgets/permission_prompt.dart';
import 'package:oxide_browser/widgets/site_info_sheet.dart';

void main() {
  group('onion host guard', () {
    test('trailing dots and case do not slip past', () {
      expect(isOnionHost('abc.onion.'), isTrue);
      expect(isOnionHost('ABC.ONION..'), isTrue);
      expect(isOnionHost('example.com'), isFalse);
      expect(isOnionAddress('http://abc.onion./x'), isTrue);
      expect(isArchivableUrl('http://abc.onion./x'), isFalse);
      expect(ReadingItem.isSaveableUrl('http://abc.onion./x'), isFalse);
      expect(
        SavedGroupTab.tryFromJson({'url': 'http://abc.onion./', 'at': 1}),
        isNull,
      );
      expect(
        SavedGroupTab.tryFromJson({'url': 'https://example.com/', 'at': 1}),
        isNotNull,
      );
    });
  });

  test('download names strip bidi and zero-width controls', () {
    expect(sanitizeDownloadFileName('photo\u202Egnp.exe'), 'photognp.exe');
    expect(sanitizeDownloadFileName('a\u200Bb\u2066c\uFEFF.pdf'), 'abc.pdf');
    expect(renamedDownloadName('x.pdf', 'a\u202Eb'), 'a_b.pdf');
  });

  test('local-network blocking is on by default', () {
    expect(const SettingsState().blockLocalNetworkAccess, isTrue);
  });

  group('speed dials from storage', () {
    Map<String, dynamic> dial(String url) => {
      'id': 'd1',
      'title': 'Site',
      'url': url,
      'initial': 'S',
      'color': 0xFF112233,
    };
    test('only plain web addresses are accepted', () {
      expect(
        SpeedDial.fromJson(dial('https://example.com')).url,
        'https://example.com',
      );
      for (final bad in [
        'oxide://settings',
        'javascript:alert(1)',
        'https://user@example.com',
        'http://abc.onion./',
        '@command',
      ]) {
        expect(
          () => SpeedDial.fromJson(dial(bad)),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  test('site-info override walk stops at the public suffix', () {
    final all = {
      'github.io': {'camera': 'allow'},
      'example.com': {'camera': 'block'},
    };
    expect(
      SiteInfoRules.effectiveOverride(all, 'foo.github.io', 'camera').value,
      isNull,
    );
    expect(
      SiteInfoRules.effectiveOverride(all, 'www.example.com', 'camera').value,
      'block',
    );
  });

  test('error report redacts hosts and urls', () {
    final report = ErrorRecoveryPanel.reportFor(
      FlutterErrorDetails(
        exception: Exception('failed https://secret.example.com/path?x=1'),
      ),
    );
    expect(report, isNot(contains('secret.example.com')));
    expect(report, isNot(contains('https://')));
  });

  test('permission prompt bounds and known kinds', () {
    expect(PermissionPromptListener.maxQueued, 5);
    expect(PermissionPromptListener.knownKinds, contains('camera'));
    expect(PermissionPromptListener.knownKinds, isNot(contains('usb')));
  });

  test('addon summary can list every requested site', () {
    final summary = summarizeAddonPermissions(const [], [
      for (var i = 0; i < 8; i++) 'https://site$i.example.com/*',
    ], maxSites: 100000);
    expect(summary.sites, hasLength(8));
    expect(summary.extraSites, 0);
  });

  test('tab cap is bounded', () {
    expect(kMaxTabs, 100);
  });
}
