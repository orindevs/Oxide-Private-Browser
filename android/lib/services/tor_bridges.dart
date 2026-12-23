import '../models/settings_model.dart';

/// Custom Tor bridge lines.
/// Only plain ("vanilla") bridges are accepted: `IP:port` with an optional 40-hex fingerprint.
/// Pluggable transports (obfs4, Snowflake, meek, webtunnel) need helper binaries that this
/// build does not ship, so lines that name one are rejected with a clear message.
/// True when the selected bridge needs a transport this build does not ship.
/// Tor must not start in that case, so nothing connects directly by accident.
bool torBridgeUnavailable(TorBridge b) =>
    b == TorBridge.obfs4 || b == TorBridge.snowflake;

/// Message shown when Tor is blocked by an unavailable bridge transport.
String torBridgeUnavailableMessage(TorBridge b) =>
    '${b == TorBridge.snowflake ? 'Snowflake' : 'obfs4'} is not available in this build. '
    'Choose None or Custom Bridge Lines in Settings to use Tor.';

class BridgeLines {
  static const int maxLines = 20;
  static const int maxLineLength = 200;

  /// Normalized lines, without the leading "Bridge" keyword. Duplicates removed.
  final List<String> lines;

  /// One message per problem, prefixed with the 1-based line number.
  final List<String> errors;

  const BridgeLines(this.lines, this.errors);

  bool get isValid => errors.isEmpty && lines.isNotEmpty;

  static final RegExp _bridgeKeyword = RegExp(
    r'^bridge\s+',
    caseSensitive: false,
  );
  static final RegExp _ipv4 = RegExp(
    r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$',
  );
  static final RegExp _ipv6Bracketed = RegExp(r'^\[([0-9A-Fa-f:.]+)\]$');
  static final RegExp _port = RegExp(r'^\d+$');
  static final RegExp _hexGroup = RegExp(r'^[0-9A-Fa-f]{1,4}$');
  static final RegExp _fingerprint = RegExp(r'^[0-9A-Fa-f]{40}$');
  static const Set<String> _knownTransports = {
    'obfs2',
    'obfs3',
    'obfs4',
    'scramblesuit',
    'fte',
    'meek',
    'meek_lite',
    'meek-lite',
    'snowflake',
    'webtunnel',
    'conjure',
    'marionette',
  };

  /// Parses a multi-line text box. Blank lines and lines starting with `#` are ignored.
  static BridgeLines parse(String text) {
    final lines = <String>[];
    final errors = <String>[];
    final seen = <String>{};
    final rawLines = text.split(RegExp(r'\r?\n'));
    var number = 0;
    for (final raw in rawLines) {
      number++;
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (lines.length >= maxLines) {
        errors.add('At most $maxLines bridge lines are allowed.');
        break;
      }
      final problem = _check(line);
      if (problem != null) {
        errors.add('Line $number: $problem');
        continue;
      }
      final normalized = _normalize(line);
      if (seen.add(normalized)) lines.add(normalized);
    }
    return BridgeLines(lines, errors);
  }

  static String _normalize(String line) => line
      .replaceFirst(_bridgeKeyword, '')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  /// Returns a message when the line is not a usable vanilla bridge, or null when it is.
  static String? _check(String line) {
    if (line.length > maxLineLength) {
      return 'longer than $maxLineLength characters.';
    }
    final body = line.replaceFirst(_bridgeKeyword, '').trim();
    final tokens = body.split(RegExp(r'\s+'));
    final address = tokens.first;

    if (_knownTransports.contains(address.toLowerCase())) {
      return 'pluggable transports such as obfs4, Snowflake, meek and webtunnel are not available in this build. Use a plain IP:port bridge.';
    }
    final endpoint = _splitEndpoint(address);
    if (endpoint == null) {
      return 'expected IP:port, for example 192.0.2.10:443.';
    }
    final extraOk =
        tokens.length == 1 ||
        (tokens.length == 2 && _fingerprint.hasMatch(tokens[1]));
    if (!extraOk) {
      return 'only an address and an optional 40-character hex fingerprint are allowed. Options such as cert= or iat-mode= belong to transports that this build does not support.';
    }
    return null;
  }

  /// Returns true when [address] is `IPv4:port` or `[IPv6]:port` with a valid
  /// port, in the exact form Tor accepts. The line is stored verbatim, so
  /// anything Tor would reject must be rejected here: a signed port
  /// (`192.0.2.10:+443`, which int.tryParse happily reads), leading-zero IPv4
  /// octets (`010.0.0.1`, read as octal by some parsers), and bracketed text
  /// that merely uses IPv6 characters (`[:::]:443`, `[1:2:3:4:5:6:7:8:9]:443`).
  static bool? _splitEndpoint(String address) {
    final colon = address.lastIndexOf(':');
    if (colon <= 0) return null;
    final host = address.substring(0, colon);
    final portText = address.substring(colon + 1);
    if (!_port.hasMatch(portText)) return null;
    final port = int.tryParse(portText);
    if (port == null || port < 1 || port > 65535) return null;
    final v4 = _ipv4.firstMatch(host);
    if (v4 != null) {
      for (var i = 1; i <= 4; i++) {
        final octet = v4.group(i)!;
        if (octet.length > 1 && octet.startsWith('0')) return null;
        if (int.parse(octet) > 255) return null;
      }
      return true;
    }
    final v6 = _ipv6Bracketed.firstMatch(host);
    if (v6 != null && _isValidIpv6(v6.group(1)!)) return true;
    return null;
  }

  /// Structural IPv6 check: at most one `::`, 1-4 hex digits per group, an
  /// optional trailing embedded IPv4 address (counting as two groups, no
  /// leading-zero octets), and exactly eight groups once `::` is expanded.
  static bool _isValidIpv6(String address) {
    var text = address;
    var embeddedGroups = 0;
    if (text.contains('.')) {
      final colon = text.lastIndexOf(':');
      if (colon < 0) return false;
      final v4 = _ipv4.firstMatch(text.substring(colon + 1));
      if (v4 == null) return false;
      for (var i = 1; i <= 4; i++) {
        final octet = v4.group(i)!;
        if (octet.length > 1 && octet.startsWith('0')) return false;
        if (int.parse(octet) > 255) return false;
      }
      embeddedGroups = 2;
      text = text.substring(0, colon);
      // ":ffff:192.0.2.1" leaves ":ffff"; "1:2..:192.0.2.1" leaves the
      // groups before it. A trailing single colon here means the embedded
      // address directly followed ":" (":192.0.2.1" leaves ":").
      if (text.endsWith(':') && !text.endsWith('::')) text = '${text}:';
    }
    final halves = text.split('::');
    if (halves.length > 2) return false;
    List<String> groupsOf(String half) =>
        half.isEmpty ? const [] : half.split(':');
    final groups = [
      ...groupsOf(halves.first),
      if (halves.length == 2) ...groupsOf(halves[1]),
    ];
    if (!groups.every(_hexGroup.hasMatch)) return false;
    final total = groups.length + embeddedGroups;
    // Without ":" the address must be complete; with it, ":" must stand
    // for at least one group of zeros.
    return halves.length == 2 ? total < 8 : total == 8;
  }
}
