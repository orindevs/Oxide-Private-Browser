import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/checksum.dart';
import 'package:oxide_browser/services/userscripts.dart';
import 'package:oxide_browser/services/web_extensions.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sha = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'; // SHA-256 of empty input

const _script = '''
// ==UserScript==
// @name        Test Tool
// @version     1.2
// @match       https://example.com/*
// @include     *.example.org/page*
// @exclude     https://example.com/private*
// @run-at      document-end
// ==/UserScript==
console.log('hi');
''';

void main() {
  group('Checksum (8.7)', () {
    test('accepts upper case, spaces and colons between pairs', () {
      final spaced = _sha.toUpperCase().replaceAllMapped(
        RegExp(r'(..)'),
        (m) => '${m.group(1)}:',
      );
      expect(Checksum.normalize(spaced.substring(0, spaced.length - 1)), _sha);
      expect(Checksum.normalize('  ${_sha.toUpperCase()}\n'), _sha);
    });

    test('rejects anything that is not 64 hex characters', () {
      expect(Checksum.normalize('abc'), isNull);
      expect(Checksum.normalize('${_sha}0'), isNull);
      expect(Checksum.normalize('z' * 64), isNull);
    });

    test('matches compares the computed hash with the pasted one', () {
      expect(Checksum.matches(_sha, _sha.toUpperCase()), isTrue);
      expect(Checksum.matches(_sha, 'f' * 64), isFalse);
      expect(Checksum.matches(_sha, 'nope'), isFalse);
    });
  });

  group('Text zoom and accessibility (8.12, 8.13, 8.15)', () {
    test('settings scale maps to a percentage clamped to 80-200', () {
      expect(textZoomPercentFor(1.0), 100);
      expect(textZoomPercentFor(0.5), 80);
      expect(textZoomPercentFor(2.0), 200);
      expect(textZoomPercentFor(3.0), 200);
    });

    test('force zoom and focus ring scripts appear only when switched on', () {
      expect(
        accessibilityScript(forceZoom: false, highContrast: false),
        isEmpty,
      );
      final on = accessibilityScript(forceZoom: true, highContrast: true);
      expect(on, contains('user-scalable'));
      expect(on, contains('oxide-focus'));
    });
  });

  group('Built-in extensions (8.8)', () {
    test('all off gives an empty script', () {
      expect(
        builtInExtensionsScript(
          darkMode: false,
          sponsorBlock: false,
          cookieDismiss: false,
          paywallBypass: false,
        ),
        isEmpty,
      );
    });

    test('cookie hider hides banners and never clicks', () {
      final js = builtInExtensionsScript(
        darkMode: false,
        sponsorBlock: false,
        cookieDismiss: true,
        paywallBypass: false,
      );
      expect(js, contains('display:none'));
      expect(js, isNot(contains('.click()')));
    });

    test(
      'SponsorBlock only asks for a 4-character hash prefix, on youtube.com',
      () {
        final js = builtInExtensionsScript(
          darkMode: false,
          sponsorBlock: true,
          cookieDismiss: false,
          paywallBypass: false,
        );
        expect(js, contains('skipSegments/'));
        expect(js, contains('.slice(0, 4)'));
        // OX-055: the host test is anchored, so look-alike hosts
        // (notyoutube.com, youtube.com.evil.example) never activate
        // SponsorBlock or receive the hash prefix; youtube-nocookie and
        // subdomains still match. Segments are keyed to their video.
        expect(js, contains(r'/(^|\.)youtube(-nocookie)?\.com$/'));
        expect(js, isNot(contains("indexOf('youtube.com')")));
        expect(js, contains('segmentsFor !== current'));
        expect(js, contains('id !== current'));
      },
    );
  });

  group('Userscript header (8.9)', () {
    test('reads name, version, match, include, exclude and run-at', () {
      final h = UserscriptHeader.parse(_script);
      expect(h.name, 'Test Tool');
      expect(h.version, '1.2');
      expect(h.matches, ['https://example.com/*']);
      expect(h.includes, ['*.example.org/page*']);
      expect(h.excludes, ['https://example.com/private*']);
      expect(h.documentEnd, isTrue);
    });

    test('reports short reason codes for bad files', () {
      expect(() => UserscriptHeader.parse('alert(1)'), throwsFormatException);
      expect(
        () => UserscriptHeader.parse(
          '// ==UserScript==\n// @match *://a/*\n// ==/UserScript==',
        ),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', 'no_name'),
        ),
      );
      expect(
        () => UserscriptHeader.parse(
          '// ==UserScript==\n// @name x\n// ==/UserScript==',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'no_match',
          ),
        ),
      );
    });
  });

  group('Userscript patterns (8.10)', () {
    test('@match converts to an anchored regex', () {
      final rx = UserscriptMatch.fromMatch('https://example.com/*')!;
      expect(RegExp(rx).hasMatch('https://example.com/a/b'), isTrue);
      expect(RegExp(rx).hasMatch('https://example.com.evil.net/'), isFalse);
      expect(RegExp(rx).hasMatch('http://example.com/a'), isFalse);
    });

    test('wildcard subdomain and all-urls patterns', () {
      final sub = UserscriptMatch.fromMatch('*://*.example.org/*')!;
      expect(RegExp(sub).hasMatch('https://www.example.org/x'), isTrue);
      expect(RegExp(sub).hasMatch('https://notexample.org/x'), isFalse);
      expect(
        RegExp(UserscriptMatch.fromMatch('<all_urls>')!)
            .hasMatch('https://anything.test/'),
        isTrue,
      );
    });

    test('regex /.../ includes are not supported; globs are', () {
      expect(UserscriptMatch.fromInclude('/.*foo/'), isNull);
      expect(
        RegExp(UserscriptMatch.fromInclude('*.example.org/page*')!)
            .hasMatch('a.example.org/page2'),
        isTrue,
      );
    });

    test('invalid @match is dropped', () {
      expect(UserscriptMatch.fromMatch('not a pattern'), isNull);
    });
  });

  group('Userscript bundle and store (8.10)', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await UserscriptStore.load(); // clears the in-memory list between tests
    });

    test('bundle is empty with no enabled scripts', () {
      expect(UserscriptBundle.build(const []), isEmpty);
    });

    test(
      'bundle wraps each script in new Function so one failure stays local',
      () {
        final s = Userscript(
          id: '1',
          name: 'Test Tool',
          version: '1.2',
          matches: const ['https://example.com/*'],
          includes: const [],
          excludes: const [],
          documentEnd: false,
          code: "console.log('hi');",
        );
        final js = UserscriptBundle.build([s]);
        expect(js, contains('new Function'));
        expect(js, contains('try {'));
        expect(UserscriptBundle.build([s.copyWith(enabled: false)]), isEmpty);
      },
    );

    test('install validates, stores, and replaces by name', () async {
      expect(await UserscriptStore.install('nothing here', id: 1), 'no_header');
      expect(await UserscriptStore.install(_script, id: 2), isNull);
      expect(UserscriptStore.current.length, 1);
      expect(
        await UserscriptStore.install(_script.replaceAll('1.2', '1.3'), id: 3),
        isNull,
      );
      expect(UserscriptStore.current.length, 1);
      expect(UserscriptStore.current.first.version, '1.3');
      await UserscriptStore.load();
      expect(UserscriptStore.current.first.name, 'Test Tool');
    });

    test('install refuses more than 20 scripts', () async {
      for (var i = 0; i < 20; i++) {
        final code = _script.replaceAll('Test Tool', 'Tool $i');
        expect(await UserscriptStore.install(code, id: 100 + i), isNull);
      }
      final extra = _script.replaceAll('Test Tool', 'Tool extra');
      expect(await UserscriptStore.install(extra, id: 999), 'too_many');
    });
  });
}
