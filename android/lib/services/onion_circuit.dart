import 'platform_service.dart';
import 'tor_ip.dart';

/// One relay on the onion circuit. [position] starts at 1.
class CircuitRelay {
  final int position;
  final String nick;
  final String ip;
  final String country; // two-letter code in lower case, or "??" when unknown

  const CircuitRelay({
    required this.position,
    required this.nick,
    required this.ip,
    required this.country,
  });

  String get countryLabel => country == '??' || country.length != 2
      ? 'Unknown'
      : country.toUpperCase();
}

/// Result of a circuit lookup. [reason] is null on success. Known reasons: tor_not_ready, no_onion_circuit, control_failed.
class OnionCircuit {
  final bool ok;
  final String? reason;
  final List<CircuitRelay> relays;

  /// True when this is the newest built circuit, not one known to carry
  /// the onion stream; label it approximate in the UI.
  final bool approximate;

  const OnionCircuit({
    required this.ok,
    this.reason,
    this.relays = const [],
    this.approximate = false,
  });

  static Future<OnionCircuit> load() async {
    try {
      final map = await PlatformService.instance.onionCircuit();
      final raw = (map['relays'] as List?) ?? const [];
      final relays = <CircuitRelay>[
        for (final r in raw)
          if (r is Map)
            CircuitRelay(
              position: (r['position'] as num?)?.toInt() ?? 0,
              nick: (r['nick'] as String?) ?? '',
              ip: cleanTorIp(r['ip']) ?? '',
              country: cleanCountryCode(r['country']),
            ),
      ];
      return OnionCircuit(
        ok: map['ok'] == true,
        reason: map['reason'] as String?,
        relays: relays,
        approximate: map['approximate'] == true,
      );
    } catch (_) {
      return const OnionCircuit(ok: false, reason: 'control_failed');
    }
  }
}
