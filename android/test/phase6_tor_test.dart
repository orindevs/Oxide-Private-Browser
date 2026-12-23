import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/tor_bridges.dart';
import 'package:oxide_browser/services/anti_fingerprint.dart';
import 'package:oxide_browser/state/tor_provider.dart';

void main() {
  group('Onion timezone spoofing (5.22)', () {
    const off = AntiFingerprintConfig(enabled: false);
    const on = AntiFingerprintConfig();

    test('onion tabs spoof UTC even when the master toggle is off', () {
      final script = off.documentScriptFor(onion: true, webrtcPolicy: 'Default', pullToRefresh: false);
      expect(script, contains("o.timeZone = 'UTC'"));
      expect(script, isNot(contains('getImageData')), reason: 'only the timezone part runs');
    });

    test('standard tabs get no fingerprint script when the master toggle is off', () {
      final script = off.documentScriptFor(onion: false, webrtcPolicy: 'Default', pullToRefresh: false);
      expect(script, isEmpty);
    });

    test('master on keeps every enabled section, including the onion UTC rule', () {
      final script = on.documentScriptFor(onion: true, webrtcPolicy: 'Default', pullToRefresh: false);
      expect(script, contains('getImageData'));
      expect(script, contains("o.timeZone = 'UTC'"));
    });
  });

  group('Tor status text (6.3)', () {
    test('maps native error codes to readable text', () {
      expect(torErrorText('bootstrap_timeout'), contains('too long'));
      expect(torErrorText('bridge_config_failed'), contains('Custom bridges'));
      expect(torErrorText('tor_stopped'), contains('stopped'));
      expect(torErrorText('something_new'), contains('could not start'));
      expect(torErrorText(null), contains('could not start'));
    });

    test('passes full sentences through unchanged', () {
      final msg = torBridgeUnavailableMessage(TorBridge.obfs4);
      expect(torErrorText(msg), msg);
    });
  });

  group('Unavailable transports block Tor (6.6)', () {
    test('obfs4 and Snowflake are unavailable; none and custom are not', () {
      expect(torBridgeUnavailable(TorBridge.obfs4), isTrue);
      expect(torBridgeUnavailable(TorBridge.snowflake), isTrue);
      expect(torBridgeUnavailable(TorBridge.none), isFalse);
      expect(torBridgeUnavailable(TorBridge.custom), isFalse);
    });

    test('the message names the transport and the way out', () {
      final msg = torBridgeUnavailableMessage(TorBridge.obfs4);
      expect(msg, contains('obfs4 is not available'));
      expect(msg, contains('Custom Bridge Lines'));
      expect(torBridgeUnavailableMessage(TorBridge.snowflake), contains('Snowflake'));
    });
  });

  group('Custom bridge lines (6.6)', () {
    test('accepts plain IPv4 bridges with and without a fingerprint', () {
      const fp = '0123456789ABCDEF0123456789ABCDEF01234567';
      final r = BridgeLines.parse('192.0.2.10:443\n198.51.100.7:9001 $fp\n');
      expect(r.errors, isEmpty);
      expect(r.lines, ['192.0.2.10:443', '198.51.100.7:9001 $fp']);
      expect(r.isValid, isTrue);
    });

    test('strips a leading Bridge keyword and ignores blanks and comments', () {
      final r = BridgeLines.parse('  Bridge 192.0.2.10:443\n\n# a note\nbridge 192.0.2.11:80\n');
      expect(r.errors, isEmpty);
      expect(r.lines, ['192.0.2.10:443', '192.0.2.11:80']);
    });

    test('accepts bracketed IPv6 with a port', () {
      final r = BridgeLines.parse('[2001:db8::1]:443');
      expect(r.errors, isEmpty);
      expect(r.lines, ['[2001:db8::1]:443']);
    });

    test('rejects pluggable transports with a clear message', () {
      for (final line in [
        'obfs4 192.0.2.10:443 0123456789ABCDEF0123456789ABCDEF01234567 cert=abc iat-mode=0',
        'snowflake 192.0.2.10:443',
        'meek 192.0.2.10:443',
      ]) {
        final r = BridgeLines.parse(line);
        expect(r.isValid, isFalse, reason: line);
        expect(r.errors.single, contains('not available in this build'), reason: line);
      }
    });

    test('rejects options that only transports use', () {
      final r = BridgeLines.parse('192.0.2.10:443 cert=abc');
      expect(r.isValid, isFalse);
      expect(r.errors.single, contains('only an address and an optional 40-character hex fingerprint'));
    });

    test('rejects bad addresses, ports, octets, and fingerprints with line numbers', () {
      final r = BridgeLines.parse(
        'example.com:443\n'
        '192.0.2.10\n'
        '192.0.2.10:0\n'
        '192.0.2.10:70000\n'
        '999.0.2.10:443\n'
        '192.0.2.10:443 NOTHEX\n',
      );
      expect(r.lines, isEmpty);
      expect(r.errors.length, 6);
      expect(r.errors.first, startsWith('Line 1:'));
      expect(r.errors.last, startsWith('Line 6:'));
    });

    test('removes duplicates and caps the number of lines', () {
      final dup = BridgeLines.parse('192.0.2.10:443\n192.0.2.10:443');
      expect(dup.lines, ['192.0.2.10:443']);

      final many = List.generate(25, (i) => '192.0.2.${i + 1}:443').join('\n');
      final r = BridgeLines.parse(many);
      expect(r.lines.length, BridgeLines.maxLines);
      expect(r.errors.single, contains('At most ${BridgeLines.maxLines}'));
    });

    test('empty input is valid but has no lines to use', () {
      final r = BridgeLines.parse('   \n# nothing');
      expect(r.errors, isEmpty);
      expect(r.lines, isEmpty);
      expect(r.isValid, isFalse);
    });
  });
}
