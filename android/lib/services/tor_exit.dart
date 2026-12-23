import 'onion_circuit.dart';
import 'platform_service.dart';
import 'tor_ip.dart';

/// The exit relay of the standard Tor circuit: its IP and country. [hops] lists the whole
/// circuit in path order (guard, middle, exit) for the Tor Home route card.
/// Read from the local Tor control connection only. No request leaves the phone.
class TorExit {
  final bool ok;
  final String? reason; // tor_not_ready | no_circuit | control_failed
  final String nick;
  final String ip; // empty when hidden
  final String country; // two letters, lower case, or '??' when unknown
  final List<CircuitRelay> hops;

  /// True when no stream was attached to a circuit, so this is the newest
  /// built circuit rather than the one carrying traffic. The UI
  /// should label it approximate instead of presenting it as exact.
  final bool approximate;

  const TorExit({
    required this.ok,
    this.reason,
    this.nick = '',
    this.ip = '',
    this.country = '??',
    this.hops = const [],
    this.approximate = false,
  });

  String get countryLabel => country == '??' || country.length != 2
      ? 'Unknown country'
      : country.toUpperCase();

  String get message => switch (reason) {
    'tor_not_ready' => 'Tor is not connected yet.',
    'no_circuit' =>
      'No standard circuit is open yet. Load a page to build one.',
    _ => 'Could not read the exit right now.',
  };

  factory TorExit.fromMap(Map<String, dynamic> m) {
    final raw = (m['hops'] as List?) ?? const [];
    final hops = <CircuitRelay>[
      for (final r in raw)
        if (r is Map)
          CircuitRelay(
            position: (r['position'] as num?)?.toInt() ?? 0,
            nick: (r['nick'] as String?) ?? '',
            ip: cleanTorIp(r['ip']) ?? '',
            country: cleanCountryCode(r['country']),
          ),
    ];
    return TorExit(
      ok: m['ok'] == true,
      reason: m['reason'] as String?,
      nick: (m['nick'] as String?) ?? '',
      ip: cleanTorIp(m['ip']) ?? '',
      country: cleanCountryCode(m['country']),
      hops: hops,
      approximate: m['approximate'] == true,
    );
  }

  static Future<TorExit> load() async {
    try {
      return TorExit.fromMap(await PlatformService.instance.exitCircuit());
    } catch (_) {
      return const TorExit(ok: false, reason: 'control_failed');
    }
  }
}
