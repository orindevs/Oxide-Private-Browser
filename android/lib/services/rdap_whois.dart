// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'dart:convert';
import 'dart:io';

import 'bounded_http.dart';
import 'host_classification.dart' show publicSuffixLabelCount;

/// RDAP domain lookup (the modern WHOIS). Privacy rules:
/// - Off by default (Settings switch); the site sheet asks first.
/// - Never from Private or Tor tabs: the query would send the domain
///   to rdap.org and the registry from the real IP, outside Tor.
/// - Only the registrable domain is sent, never the full URL/path.
bool rdapShouldLookup({
  required bool enabled,
  required bool isPrivate,
  required bool isOnion,
}) => enabled && !isPrivate && !isOnion;

/// Registrable domain for [host]: strips www/port/trailing dot and
/// subdomains, keeping public-suffix cases (example.co.uk) whole.
/// Null for IPs, onion names, and single labels.
String? rdapRegistrableDomain(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[')) return null;
  final colon = h.indexOf(':');
  if (colon > 0) h = h.substring(0, colon);
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.startsWith('www.')) h = h.substring(4);
  if (h.endsWith('.onion') || !h.contains('.')) return null;
  if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) return null;
  final labels = h.split('.').where((l) => l.isNotEmpty).toList();
  if (labels.length < 2) return null;
  final keep = publicSuffixLabelCount(labels) + 1;
  if (labels.length <= keep) return labels.join('.');
  return labels.sublist(labels.length - keep).join('.');
}

class RdapResult {
  const RdapResult({
    required this.domain,
    this.registrar = '',
    this.registered = '',
    this.expires = '',
    this.updated = '',
    this.status = const [],
    this.nameservers = const [],
    this.dnssec,
  });

  final String domain;
  final String registrar;
  final String registered;
  final String expires;
  final String updated;
  final List<String> status;
  final List<String> nameservers;
  final bool? dnssec;

  /// Plain lines for the site sheet, in display order.
  List<String> get lines => [
    if (registrar.isNotEmpty) 'Registrar: $registrar',
    if (registered.isNotEmpty) 'Registered: $registered',
    if (expires.isNotEmpty) 'Expires: $expires',
    if (updated.isNotEmpty) 'Last updated: $updated',
    if (status.isNotEmpty) 'Status: ${status.join(', ')}',
    if (nameservers.isNotEmpty)
      'Name servers: ${nameservers.take(4).join(', ')}',
    if (dnssec != null) 'DNSSEC: ${dnssec! ? 'signed' : 'not signed'}',
  ];
}

String _dateOnly(String iso) => iso.length >= 10 ? iso.substring(0, 10) : iso;

/// Parses an RDAP domain response. Null when it is not one.
RdapResult? parseRdap(String body, String domain) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    if (decoded['objectClassName'] != 'domain' && decoded['ldhName'] == null) {
      return null;
    }
    var registrar = '';
    final entities = decoded['entities'];
    if (entities is List) {
      for (final e in entities) {
        if (e is! Map) continue;
        final roles = e['roles'];
        if (roles is List && roles.contains('registrar')) {
          final vcard = e['vcardArray'];
          if (vcard is List && vcard.length > 1 && vcard[1] is List) {
            for (final row in vcard[1] as List) {
              if (row is List && row.length >= 4 && row[0] == 'fn') {
                registrar = '${row[3]}'.trim();
              }
            }
          }
          if (registrar.isEmpty) registrar = '${e['handle'] ?? ''}'.trim();
        }
      }
    }
    var registered = '', expires = '', updated = '';
    final events = decoded['events'];
    if (events is List) {
      for (final e in events) {
        if (e is! Map) continue;
        final date = _dateOnly('${e['eventDate'] ?? ''}');
        switch (e['eventAction']) {
          case 'registration':
            registered = date;
          case 'expiration':
            expires = date;
          case 'last changed':
            updated = date;
        }
      }
    }
    final status = <String>[
      if (decoded['status'] is List)
        for (final s in decoded['status'] as List) '$s',
    ];
    final nameservers = <String>[
      if (decoded['nameservers'] is List)
        for (final n in decoded['nameservers'] as List)
          if (n is Map && '${n['ldhName'] ?? ''}'.isNotEmpty)
            '${n['ldhName']}'.toLowerCase(),
    ];
    final secureDns = decoded['secureDNS'];
    return RdapResult(
      domain: '${decoded['ldhName'] ?? domain}'.toLowerCase(),
      registrar: registrar,
      registered: registered,
      expires: expires,
      updated: updated,
      status: status,
      nameservers: nameservers,
      dnssec: secureDns is Map ? secureDns['delegationSigned'] == true : null,
    );
  } catch (_) {
    return null;
  }
}

typedef RdapFetcher = Future<({int status, String body})> Function(Uri uri);

Future<({int status, String body})> _httpFetch(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await client.getUrl(uri);
    req.headers.set('accept', 'application/rdap+json, application/json');
    // Generic UA: the registry learns the domain and IP (unavoidable
    // for RDAP), not the browser build or anything about the page.
    req.headers.set('user-agent', 'Oxide');
    final res = await req.close().timeout(const Duration(seconds: 15));
    final body = utf8.decode(
      await readBoundedBody(
        res,
        maxBytes: 512 * 1024,
        timeout: const Duration(seconds: 15),
      ),
      allowMalformed: true,
    );
    return (status: res.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

/// Looks up [host]'s registrable domain via rdap.org (which redirects
/// to the registry). Null on any failure; never throws.
Future<RdapResult?> rdapLookup(
  String host, {
  RdapFetcher fetch = _httpFetch,
}) async {
  final domain = rdapRegistrableDomain(host);
  if (domain == null) return null;
  try {
    final res = await fetch(
      Uri.parse('https://rdap.org/domain/${Uri.encodeComponent(domain)}'),
    );
    if (res.status != 200) return null;
    return parseRdap(res.body, domain);
  } catch (_) {
    return null;
  }
}
