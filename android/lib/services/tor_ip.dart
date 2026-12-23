// Tor relay and exit addresses. Only a real address is ever shown. 00:00:00.0.0:, empty
// strings and malformed values are rejected here, as a second line of defence after the native parser (TorRelayIp.kt).
import 'dart:io';

/// The address, trimmed, when it is a real IPv4 address (not 0.0.0.0) or a real non-zero IPv6 address. Otherwise null.
String? cleanTorIp(Object? raw) {
  if (raw is! String) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(s)) {
    final octets = s.split('.').map(int.parse).toList();
    if (octets.any((o) => o > 255)) return null;
    if (octets.every((o) => o == 0)) return null;
    return s;
  }
  if (!s.contains(':')) return null;
  final addr = InternetAddress.tryParse(s);
  if (addr == null || addr.type != InternetAddressType.IPv6) return null;
  if (addr.rawAddress.every((b) => b == 0)) return null;
  return s;
}

/// A two-letter lower-case country code, or '??' when the value is not one.
String cleanCountryCode(Object? raw) {
  if (raw is! String) return '??';
  final s = raw.trim().toLowerCase();
  return RegExp(r'^[a-z]{2}$').hasMatch(s) ? s : '??';
}
