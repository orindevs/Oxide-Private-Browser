import 'dart:convert';

import 'page_guard.dart';

import 'dart:math' as math;

import '../models/settings_model.dart';
import 'site_policy.dart';

/// Location & Sensor Privacy.
/// Two protections, both delivered through the page-rules content script (oxide_pagerules), which runs
/// in the page's own JavaScript world at document start in every frame:
/// - Mock Location: getCurrentPosition, watchPosition and clearWatch answer with a spoofed position.
/// The real GPS is never asked, because the page never reaches the native permission in this mode.
/// Native geolocation is also denied for this mode (see GeckoEngine), as a second layer.
/// - Block Motion & Orientation Sensors: devicemotion and deviceorientation listeners never fire.
class MockLocationPreset {
  final String id;
  final String label;
  final String country;
  final double latitude;
  final double longitude;
  final String timezone;
  const MockLocationPreset({
    required this.id,
    required this.label,
    this.country = '',
    required this.latitude,
    required this.longitude,
    required this.timezone,
  });

  String get displayLabel => country.isEmpty ? label : '$label, $country';
}

/// Famous-city presets bundled offline. The compact pipe-separated table is
/// only a few kilobytes in the app: no location API, download or database.
/// Fields: id|city|country|latitude|longitude|IANA time zone. Coordinates
/// are city centres, rounded to four decimals.
const String _kMockLocationPresetTable = '''
abu_dhabi|Abu Dhabi|United Arab Emirates|24.4539|54.3773|Asia/Dubai
accra|Accra|Ghana|5.6037|-0.1870|Africa/Accra
addis_ababa|Addis Ababa|Ethiopia|9.0054|38.7636|Africa/Addis_Ababa
adelaide|Adelaide|Australia|-34.9285|138.6007|Australia/Adelaide
algiers|Algiers|Algeria|36.7538|3.0588|Africa/Algiers
amman|Amman|Jordan|31.9454|35.9284|Asia/Amman
amsterdam|Amsterdam|Netherlands|52.3676|4.9041|Europe/Amsterdam
anchorage|Anchorage|United States|61.2181|-149.9003|America/Anchorage
ankara|Ankara|Türkiye|39.9334|32.8597|Europe/Istanbul
asuncion|Asunción|Paraguay|-25.2637|-57.5759|America/Asuncion
athens|Athens|Greece|37.9838|23.7275|Europe/Athens
auckland|Auckland|New Zealand|-36.8485|174.7633|Pacific/Auckland
baghdad|Baghdad|Iraq|33.3152|44.3661|Asia/Baghdad
bangkok|Bangkok|Thailand|13.7563|100.5018|Asia/Bangkok
barcelona|Barcelona|Spain|41.3874|2.1686|Europe/Madrid
beijing|Beijing|China|39.9042|116.4074|Asia/Shanghai
beirut|Beirut|Lebanon|33.8938|35.5016|Asia/Beirut
bengaluru|Bengaluru|India|12.9716|77.5946|Asia/Kolkata
berlin|Berlin|Germany|52.5200|13.4050|Europe/Berlin
bogota|Bogotá|Colombia|4.7100|-74.0721|America/Bogota
brasilia|Brasília|Brazil|-15.8267|-47.9218|America/Sao_Paulo
brisbane|Brisbane|Australia|-27.4698|153.0251|Australia/Brisbane
brussels|Brussels|Belgium|50.8503|4.3517|Europe/Brussels
bucharest|Bucharest|Romania|44.4268|26.1025|Europe/Bucharest
budapest|Budapest|Hungary|47.4979|19.0402|Europe/Budapest
buenos_aires|Buenos Aires|Argentina|-34.6037|-58.3816|America/Argentina/Buenos_Aires
cairo|Cairo|Egypt|30.0444|31.2357|Africa/Cairo
cape_town|Cape Town|South Africa|-33.9249|18.4241|Africa/Johannesburg
caracas|Caracas|Venezuela|10.4806|-66.9036|America/Caracas
casablanca|Casablanca|Morocco|33.5731|-7.5898|Africa/Casablanca
chennai|Chennai|India|13.0827|80.2707|Asia/Kolkata
chicago|Chicago|United States|41.8781|-87.6298|America/Chicago
colombo|Colombo|Sri Lanka|6.9271|79.8612|Asia/Colombo
copenhagen|Copenhagen|Denmark|55.6761|12.5683|Europe/Copenhagen
dar_es_salaam|Dar es Salaam|Tanzania|-6.7924|39.2083|Africa/Dar_es_Salaam
delhi|Delhi|India|28.6139|77.2090|Asia/Kolkata
denver|Denver|United States|39.7392|-104.9903|America/Denver
dhaka|Dhaka|Bangladesh|23.8103|90.4125|Asia/Dhaka
doha|Doha|Qatar|25.2854|51.5310|Asia/Qatar
dubai|Dubai|United Arab Emirates|25.2048|55.2708|Asia/Dubai
dublin|Dublin|Ireland|53.3498|-6.2603|Europe/Dublin
guatemala_city|Guatemala City|Guatemala|14.6349|-90.5069|America/Guatemala
hanoi|Hanoi|Vietnam|21.0278|105.8342|Asia/Ho_Chi_Minh
havana|Havana|Cuba|23.1136|-82.3666|America/Havana
helsinki|Helsinki|Finland|60.1699|24.9384|Europe/Helsinki
ho_chi_minh|Ho Chi Minh City|Vietnam|10.8231|106.6297|Asia/Ho_Chi_Minh
hong_kong|Hong Kong|Hong Kong|22.3193|114.1694|Asia/Hong_Kong
honolulu|Honolulu|United States|21.3099|-157.8581|Pacific/Honolulu
houston|Houston|United States|29.7604|-95.3698|America/Chicago
hyderabad|Hyderabad|India|17.3850|78.4867|Asia/Kolkata
islamabad|Islamabad|Pakistan|33.7294|73.0931|Asia/Karachi
istanbul|Istanbul|Türkiye|41.0082|28.9784|Europe/Istanbul
jakarta|Jakarta|Indonesia|-6.2088|106.8456|Asia/Jakarta
jeddah|Jeddah|Saudi Arabia|21.4858|39.1925|Asia/Riyadh
jerusalem|Jerusalem|Israel|31.7683|35.2137|Asia/Jerusalem
johannesburg|Johannesburg|South Africa|-26.2041|28.0473|Africa/Johannesburg
karachi|Karachi|Pakistan|24.8608|67.0011|Asia/Karachi
kathmandu|Kathmandu|Nepal|27.7103|85.3222|Asia/Kathmandu
kolkata|Kolkata|India|22.5726|88.3639|Asia/Kolkata
kuala_lumpur|Kuala Lumpur|Malaysia|3.1390|101.6869|Asia/Kuala_Lumpur
kuwait_city|Kuwait City|Kuwait|29.3759|47.9774|Asia/Kuwait
kyiv|Kyiv|Ukraine|50.4501|30.5234|Europe/Kyiv
la_paz|La Paz|Bolivia|-16.4897|-68.1193|America/La_Paz
lagos|Lagos|Nigeria|6.5244|3.3792|Africa/Lagos
lahore|Lahore|Pakistan|31.5204|74.3587|Asia/Karachi
lima|Lima|Peru|-12.0464|-77.0428|America/Lima
lisbon|Lisbon|Portugal|38.7223|-9.1393|Europe/Lisbon
london|London|United Kingdom|51.5074|-0.1278|Europe/London
los_angeles|Los Angeles|United States|34.0522|-118.2437|America/Los_Angeles
madrid|Madrid|Spain|40.4168|-3.7038|Europe/Madrid
manama|Manama|Bahrain|26.2285|50.5860|Asia/Bahrain
manila|Manila|Philippines|14.5995|120.9842|Asia/Manila
melbourne|Melbourne|Australia|-37.8136|144.9631|Australia/Melbourne
mexico_city|Mexico City|Mexico|19.4326|-99.1332|America/Mexico_City
miami|Miami|United States|25.7617|-80.1918|America/New_York
milan|Milan|Italy|45.4642|9.1900|Europe/Rome
montreal|Montreal|Canada|45.5019|-73.5674|America/Toronto
moscow|Moscow|Russia|55.7558|37.6173|Europe/Moscow
mumbai|Mumbai|India|19.0760|72.8777|Asia/Kolkata
munich|Munich|Germany|48.1351|11.5820|Europe/Berlin
muscat|Muscat|Oman|23.5880|58.3829|Asia/Muscat
nairobi|Nairobi|Kenya|-1.2921|36.8219|Africa/Nairobi
new_york|New York|United States|40.7128|-74.0060|America/New_York
osaka|Osaka|Japan|34.6937|135.5023|Asia/Tokyo
oslo|Oslo|Norway|59.9139|10.7522|Europe/Oslo
panama_city|Panama City|Panama|8.9824|-79.5199|America/Panama
paris|Paris|France|48.8566|2.3522|Europe/Paris
perth|Perth|Australia|-31.9505|115.8605|Australia/Perth
phoenix|Phoenix|United States|33.4484|-112.0740|America/Phoenix
prague|Prague|Czechia|50.0755|14.4378|Europe/Prague
quito|Quito|Ecuador|-0.1807|-78.4678|America/Guayaquil
reykjavik|Reykjavik|Iceland|64.1466|-21.9426|Atlantic/Reykjavik
riga|Riga|Latvia|56.9496|24.1052|Europe/Riga
rio_de_janeiro|Rio de Janeiro|Brazil|-22.9068|-43.1729|America/Sao_Paulo
riyadh|Riyadh|Saudi Arabia|24.7136|46.6753|Asia/Riyadh
rome|Rome|Italy|41.9028|12.4964|Europe/Rome
san_francisco|San Francisco|United States|37.7749|-122.4194|America/Los_Angeles
san_jose|San José|Costa Rica|9.9281|-84.0907|America/Costa_Rica
santiago|Santiago|Chile|-33.4489|-70.6693|America/Santiago
santo_domingo|Santo Domingo|Dominican Republic|18.4861|-69.9312|America/Santo_Domingo
sao_paulo|São Paulo|Brazil|-23.5505|-46.6333|America/Sao_Paulo
seattle|Seattle|United States|47.6062|-122.3321|America/Los_Angeles
seoul|Seoul|South Korea|37.5665|126.9780|Asia/Seoul
shanghai|Shanghai|China|31.2304|121.4737|Asia/Shanghai
shenzhen|Shenzhen|China|22.5431|114.0579|Asia/Shanghai
singapore|Singapore|Singapore|1.3521|103.8198|Asia/Singapore
sofia|Sofia|Bulgaria|42.6977|23.3219|Europe/Sofia
stockholm|Stockholm|Sweden|59.3293|18.0686|Europe/Stockholm
suva|Suva|Fiji|-18.1248|178.4501|Pacific/Fiji
sydney|Sydney|Australia|-33.8688|151.2093|Australia/Sydney
taipei|Taipei|Taiwan|25.0330|121.5654|Asia/Taipei
tallinn|Tallinn|Estonia|59.4370|24.7536|Europe/Tallinn
tehran|Tehran|Iran|35.6892|51.3890|Asia/Tehran
tel_aviv|Tel Aviv|Israel|32.0853|34.7818|Asia/Jerusalem
tokyo|Tokyo|Japan|35.6762|139.6503|Asia/Tokyo
toronto|Toronto|Canada|43.6532|-79.3832|America/Toronto
tunis|Tunis|Tunisia|36.8065|10.1815|Africa/Tunis
vancouver|Vancouver|Canada|49.2827|-123.1207|America/Vancouver
vienna|Vienna|Austria|48.2082|16.3738|Europe/Vienna
vilnius|Vilnius|Lithuania|54.6872|25.2797|Europe/Vilnius
warsaw|Warsaw|Poland|52.2297|21.0122|Europe/Warsaw
wellington|Wellington|New Zealand|-41.2865|174.7762|Pacific/Auckland
zurich|Zurich|Switzerland|47.3769|8.5417|Europe/Zurich
''';

final List<MockLocationPreset> kMockLocationPresets = [
  for (final line in _kMockLocationPresetTable.trim().split('\n'))
    if (line.trim().isNotEmpty)
      () {
        final f = line.split('|');
        return MockLocationPreset(
          id: f[0],
          label: f[1],
          country: f[2],
          latitude: double.parse(f[3]),
          longitude: double.parse(f[4]),
          timezone: f[5],
        );
      }(),
];

const Map<String, String> _kMockLocationAliases = {
  'nyc': 'new_york',
  'la': 'los_angeles',
  'sf': 'san_francisco',
  'bangalore': 'bengaluru',
  'saigon': 'ho_chi_minh',
  'kiev': 'kyiv',
  'uae': 'dubai',
  'uk': 'london',
  'usa': 'new_york',
};

String _foldMockSearch(String value) {
  const folded = {
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ç': 'c',
    'ñ': 'n',
    'ş': 's',
    'ğ': 'g',
    'ı': 'i',
  };
  final out = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final ch = String.fromCharCode(rune);
    out.write(folded[ch] ?? ch);
  }
  return out.toString().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
}

/// Offline city search for the picker. Matches city, country, time zone and
/// a few common aliases; every typed word must match.
List<MockLocationPreset> searchMockLocationPresets(String query) {
  final q = _foldMockSearch(query);
  if (q.isEmpty) return kMockLocationPresets;
  final aliasId = _kMockLocationAliases[q.replaceAll(' ', '')];
  final words = q.split(' ');
  final scored = <(int, MockLocationPreset)>[];
  for (final p in kMockLocationPresets) {
    final city = _foldMockSearch(p.label);
    final haystack = _foldMockSearch(
      '${p.label} ${p.country} ${p.timezone} ${p.id}',
    );
    if (p.id != aliasId && !words.every(haystack.contains)) continue;
    var score = 2;
    if (p.id == aliasId) score = 0;
    if (city.startsWith(q)) score = score < 1 ? score : 1;
    scored.add((score, p));
  }
  scored.sort((a, b) {
    final byScore = a.$1.compareTo(b.$1);
    return byScore != 0 ? byScore : a.$2.label.compareTo(b.$2.label);
  });
  return [for (final e in scored) e.$2];
}

/// Closest bundled city, used to suggest a consistent time zone for typed
/// custom coordinates without any network lookup.
MockLocationPreset nearestMockLocationPreset(
  double latitude,
  double longitude,
) {
  MockLocationPreset? best;
  var bestKm = double.infinity;
  const earthKm = 6371.0;
  double rad(double degrees) => degrees * 3.141592653589793 / 180;
  for (final p in kMockLocationPresets) {
    final dLat = rad(p.latitude - latitude);
    var dLonDegrees = (p.longitude - longitude + 540) % 360 - 180;
    final dLon = rad(dLonDegrees);
    final a = (dLat / 2).abs() < 1e-12 && dLon.abs() < 1e-12
        ? 0.0
        : math.pow(math.sin(dLat / 2), 2).toDouble() +
              math.cos(rad(latitude)) *
                  math.cos(rad(p.latitude)) *
                  math.pow(math.sin(dLon / 2), 2);
    final km = earthKm * 2 * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
    if (km < bestKm) {
      bestKm = km;
      best = p;
    }
  }
  return best!;
}

/// Place id used when the coordinates are typed in by hand.
const String kMockCustomPlace = 'custom';

/// Jitter radius limits in km. 0 means no jitter.
const double kMockJitterMaxKm = 5.0;

MockLocationPreset? presetById(String id) {
  for (final p in kMockLocationPresets) {
    if (p.id == id) return p;
  }
  return null;
}

String locationModeLabel(LocationMode m) => switch (m) {
  LocationMode.blockAll => 'Block All',
  LocationMode.askEveryTime => 'Ask Every Time',
  LocationMode.mock => 'Mock Location (Spoof)',
};

/// Parses typed coordinates. Returns null unless both are numbers inside the valid range.
({double latitude, double longitude})? parseCoordinates(
  String lat,
  String lon,
) {
  final a = double.tryParse(lat.trim());
  final b = double.tryParse(lon.trim());
  if (a == null || b == null) return null;
  if (a.isNaN || b.isNaN) return null;
  if (a < -90 || a > 90 || b < -180 || b > 180) return null;
  return (latitude: a, longitude: b);
}

/// A loose check on the time zone name (Area/City form, or UTC). The page script also checks it with Intl
/// and turns the match off if the browser does not know the name.
bool looksLikeTimezone(String tz) {
  final t = tz.trim();
  if (t == 'UTC') return true;
  return RegExp(r'^[A-Za-z]+(/[A-Za-z0-9_+\-]+){1,2}$').hasMatch(t);
}

class LocationPrivacyConfig {
  final LocationMode mode;
  final double latitude;
  final double longitude;
  final double jitterKm;
  final String timezone;
  final bool timezoneMatch;
  final bool blockMotion;

  /// Hosts whose Location override is 'spoof'. The page script runs for these hosts.
  final List<String> mockHosts;

  const LocationPrivacyConfig({
    this.mode = LocationMode.blockAll,
    this.latitude = 47.3769,
    this.longitude = 8.5417,
    this.jitterKm = 0,
    this.timezone = 'Europe/Zurich',
    this.timezoneMatch = true,
    this.blockMotion = false,
    this.mockHosts = const [],
  });

  factory LocationPrivacyConfig.fromSettings(SettingsState s) =>
      LocationPrivacyConfig(
        mode: s.locationMode,
        latitude: s.mockLatitude,
        longitude: s.mockLongitude,
        jitterKm: s.mockJitterKm.clamp(0.0, kMockJitterMaxKm).toDouble(),
        timezone: s.mockTimezone,
        timezoneMatch: s.mockTimezoneMatch,
        blockMotion: s.blockMotionSensors,
        mockHosts: siteMockHosts(s.siteOverridesJson),
      );

  bool get spoofsLocation => mode == LocationMode.mock || mockHosts.isNotEmpty;

  /// The page-world script for these settings. Empty when neither protection is on.
  /// Timezone matching also wraps Blob workers (see _locationScript);
  /// classic same-origin, module and shared workers are separate
  /// realms this script cannot reach and still report the real zone —
  /// that needs an engine-level timezone override.
  String scriptFor() {
    final parts = <String>[];
    if (spoofsLocation) parts.add(_locationScript());
    if (blockMotion) parts.add(motionScript);
    return parts.join('\n');
  }

  String _locationScript() {
    // Typed or preset values only. Each one goes through jsonEncode, so nothing from settings can break out of the script.
    final tz = looksLikeTimezone(timezone) ? timezone.trim() : '';
    final match = timezoneMatch && tz.isNotEmpty;
    // Non-finite settings (a synced or hand-edited value) must not reach jsonEncode or the page.
    final lat = latitude.isFinite
        ? latitude.clamp(-90.0, 90.0).toDouble()
        : 0.0;
    final lon = longitude.isFinite
        ? longitude.clamp(-180.0, 180.0).toDouble()
        : 0.0;
    final jitter = jitterKm.isFinite
        ? jitterKm.clamp(0.0, kMockJitterMaxKm).toDouble()
        : 0.0;
    // The timezone block as a standalone worker prelude, so a Blob
    // worker the page spawns reports the mock zone instead of the
    // real one. jsonEncode makes it a safe JS string literal.
    final workerTzPatch = match
        ? jsonEncode(
            'var TZ = ${jsonEncode(tz)};'
            'function safe(f){ try { f(); } catch (e) {} }\n'
            '$_tzBlock',
          )
        : '""';
    return '''
(function(){
  function safe(f){ try { f(); } catch (e) {} }
  if (window[${pageGuardJs('loc')}]) return;
  var allHosts = ${mode == LocationMode.mock ? 'true' : 'false'};
  var mockHostsJs = ${jsonEncode(mockHosts)};
  var pageHost = (location.hostname || '').toLowerCase().replace(/\\.+\$/, '');
  // Normalise both sides (trailing dot, case) before comparing.
  if (!allHosts && !mockHostsJs.some(function(raw){
    var h = String(raw || '').toLowerCase().replace(/\\.+\$/, '');
    return h !== '' && (pageHost === h || pageHost.endsWith('.' + h));
  })) return;
  Object.defineProperty(window, ${pageGuardJs('loc')}, {value: true});
  var LAT = ${jsonEncode(lat)}, LON = ${jsonEncode(lon)}, JITTER_KM = ${jsonEncode(jitter)};
  var TZ = ${jsonEncode(match ? tz : '')};
  var WORKER_TZ_PATCH = $workerTzPatch;
  // One offset per page, so repeated reads agree. Uniform over a disc of radius JITTER_KM.
  var dLat = 0, dLon = 0;
  if (JITTER_KM > 0) {
    var r = JITTER_KM * Math.sqrt(Math.random()), th = Math.random() * 2 * Math.PI;
    dLat = (r * Math.cos(th)) / 111.32;
    dLon = (r * Math.sin(th)) / (111.32 * Math.max(0.01, Math.cos(LAT * Math.PI / 180)));
  }
  function pos() {
    // Jitter is added after the Dart-side clamp, so bring the result back into range here:
    // latitude clamps at the poles, longitude wraps across the antimeridian.
    var latitude = Math.max(-90, Math.min(90, LAT + dLat));
    var longitude = ((LON + dLon + 540) % 360) - 180;
    return {
      coords: {
        latitude: latitude, longitude: longitude, accuracy: 30,
        altitude: null, altitudeAccuracy: null, heading: null, speed: null
      },
      timestamp: Date.now()
    };
  }
  var watchers = {}, nextWatch = 1;
  var fakeGeo = {
    getCurrentPosition: function (ok) {
      setTimeout(function () { try { if (typeof ok === 'function') ok(pos()); } catch (e) {} }, 0);
    },
    watchPosition: function (ok) {
      var id = nextWatch++;
      var send = function () { try { if (typeof ok === 'function') ok(pos()); } catch (e) {} };
      setTimeout(send, 0);
      watchers[id] = setInterval(send, 5000);
      return id;
    },
    clearWatch: function (id) {
      if (watchers[id]) { clearInterval(watchers[id]); delete watchers[id]; }
    }
  };
  safe(function () {
    Object.defineProperty(Navigator.prototype, 'geolocation', {get: function () { return fakeGeo; }, configurable: true});
  });
  safe(function () {
    if (navigator.permissions && navigator.permissions.query) {
      var origQuery = navigator.permissions.query;
      navigator.permissions.query = function (desc) {
        if (desc && desc.name === 'geolocation') {
          return Promise.resolve({state: 'granted', onchange: null,
            addEventListener: function () {}, removeEventListener: function () {}});
        }
        return origQuery.apply(this, arguments);
      };
    }
  });
  ${match ? _tzBlock : ''}
  ${match ? _workerWrapBlock : ''}
})();
''';
  }

  /// Time zone matching. Only included when matching is on. Needs TZ from the script above.
  /// Class: every standard route to the local zone is
  /// rendered in the mock zone — Intl defaults, getTimezoneOffset, the
  /// Date local getters/setters, the string forms and the locale forms —
  /// parameterised by TZ, mirroring the anti-fingerprint UTC treatment.
  /// (The anti-fingerprint script preserves an explicit timeZone option;
  /// mock-location matching deliberately forces TZ even then, as before,
  /// so the page cannot read the real zone by asking explicitly.)
  static const String _tzBlock = r"""
  if (TZ) {
    safe(function () {
      var OrigDTF = Intl.DateTimeFormat;
      new OrigDTF('en', {timeZone: TZ}); // throws for an unknown time zone; the block below is then skipped
      function DTF(locales, opts) {
        var o = Object.assign({}, opts || {});
        o.timeZone = TZ;
        return new OrigDTF(locales, o);
      }
      DTF.prototype = OrigDTF.prototype;
      DTF.supportedLocalesOf = OrigDTF.supportedLocalesOf;
      Intl.DateTimeFormat = DTF;
      var ro = OrigDTF.prototype.resolvedOptions;
      OrigDTF.prototype.resolvedOptions = function () {
        var o = ro.call(this);
        o.timeZone = TZ;
        return o;
      };
      if (globalThis.Temporal && Temporal.Now && Temporal.Now.timeZoneId) {
        Temporal.Now.timeZoneId = function () { return TZ; };
      }
      var partsFmt = new OrigDTF('en-US', {timeZone: TZ, hourCycle: 'h23',
        weekday: 'short', year: 'numeric', month: 'numeric', day: 'numeric',
        hour: 'numeric', minute: 'numeric', second: 'numeric',
        timeZoneName: 'long'});
      // Wall-clock fields of instant t in TZ, plus the zone name.
      function wall(t) {
        var p = {};
        partsFmt.formatToParts(new Date(t)).forEach(function (x) { p[x.type] = x.value; });
        return {
          weekday: p.weekday, year: +p.year, month: +p.month - 1, day: +p.day,
          hour: (+p.hour) % 24, minute: +p.minute, second: +p.second,
          ms: ((t % 1000) + 1000) % 1000, zoneName: p.timeZoneName || TZ
        };
      }
      // Minutes east of UTC for instant t in TZ.
      function eastMinutes(t) {
        var w = wall(t);
        var wallUtc = Date.UTC(w.year, w.month, w.day, w.hour, w.minute, w.second);
        var secT = Math.floor(t / 1000) * 1000;
        return Math.round((wallUtc - secT) / 60000);
      }
      // Instant for wall-clock fields in TZ (iterative: the offset depends
      // on the instant, which is what we are solving for; two passes settle
      // all but the repeated/skipped hour at a DST transition).
      function fromWall(y, mo, d, h, mi, s, ms) {
        var wallUtc = Date.UTC(y, mo, d, h, mi, s, ms);
        var guess = wallUtc - eastMinutes(wallUtc) * 60000;
        var refined = wallUtc - eastMinutes(guess) * 60000;
        return refined;
      }
      var P = Date.prototype;
      P.getTimezoneOffset = function () {
        var t = this.getTime();
        return isNaN(t) ? NaN : -eastMinutes(t);
      };
      var GETTERS = {FullYear: 'year', Month: 'month', Date: 'day',
        Hours: 'hour', Minutes: 'minute', Seconds: 'second', Milliseconds: 'ms'};
      Object.keys(GETTERS).forEach(function (name) {
        var field = GETTERS[name];
        P['get' + name] = function () {
          var t = this.getTime();
          return isNaN(t) ? NaN : wall(t)[field];
        };
      });
      var DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
      P.getDay = function () {
        var t = this.getTime();
        return isNaN(t) ? NaN : DAYS.indexOf(wall(t).weekday);
      };
      P.getYear = function () {
        var t = this.getTime();
        return isNaN(t) ? NaN : wall(t).year - 1900;
      };
      // Local setters interpret their arguments as wall time in TZ.
      function setter(apply) {
        return function () {
          var t = this.getTime();
          if (isNaN(t)) return NaN;
          var w = wall(t);
          var f = [w.year, w.month, w.day, w.hour, w.minute, w.second, w.ms];
          apply(f, arguments);
          var next = fromWall(f[0], f[1], f[2], f[3], f[4], f[5], f[6]);
          this.setTime(next);
          return next;
        };
      }
      P.setFullYear = setter(function (f, a) {
        f[0] = a[0];
        if (a.length > 1) f[1] = a[1];
        if (a.length > 2) f[2] = a[2];
      });
      P.setMonth = setter(function (f, a) {
        f[1] = a[0];
        if (a.length > 1) f[2] = a[1];
      });
      P.setDate = setter(function (f, a) { f[2] = a[0]; });
      P.setHours = setter(function (f, a) {
        f[3] = a[0];
        if (a.length > 1) f[4] = a[1];
        if (a.length > 2) f[5] = a[2];
        if (a.length > 3) f[6] = a[3];
      });
      P.setMinutes = setter(function (f, a) {
        f[4] = a[0];
        if (a.length > 1) f[5] = a[1];
        if (a.length > 2) f[6] = a[2];
      });
      P.setSeconds = setter(function (f, a) {
        f[5] = a[0];
        if (a.length > 1) f[6] = a[1];
      });
      P.setMilliseconds = setter(function (f, a) { f[6] = a[0]; });
      P.setYear = setter(function (f, a) {
        var y = a[0];
        f[0] = (y >= 0 && y <= 99) ? 1900 + y : y;
      });
      var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      function pad(n) { return (n < 10 ? '0' : '') + n; }
      function datePart(w) {
        return w.weekday + ' ' + MONTHS[w.month] + ' ' + pad(w.day) + ' ' + w.year;
      }
      function timePart(t, w) {
        var east = eastMinutes(t);
        var sign = east < 0 ? '-' : '+';
        var abs = Math.abs(east);
        var offset = 'GMT' + sign + pad(Math.floor(abs / 60)) + pad(abs % 60);
        return pad(w.hour) + ':' + pad(w.minute) + ':' + pad(w.second) +
          ' ' + offset + ' (' + w.zoneName + ')';
      }
      P.toDateString = function () {
        var t = this.getTime();
        return isNaN(t) ? 'Invalid Date' : datePart(wall(t));
      };
      P.toTimeString = function () {
        var t = this.getTime();
        return isNaN(t) ? 'Invalid Date' : timePart(t, wall(t));
      };
      P.toString = function () {
        var t = this.getTime();
        if (isNaN(t)) return 'Invalid Date';
        var w = wall(t);
        return datePart(w) + ' ' + timePart(t, w);
      };
      function locale(kind) {
        return function (locales, opts) {
          if (isNaN(this.getTime())) return 'Invalid Date';
          var o = Object.assign({}, opts || {});
          o.timeZone = TZ;
          if (kind === 'date' && !o.year && !o.month && !o.day && !o.weekday && !o.dateStyle) {
            o.year = 'numeric'; o.month = 'numeric'; o.day = 'numeric';
          }
          if (kind === 'time' && !o.hour && !o.minute && !o.second && !o.timeStyle) {
            o.hour = 'numeric'; o.minute = 'numeric'; o.second = 'numeric';
          }
          if (kind === 'both' && !o.year && !o.month && !o.day && !o.weekday && !o.hour &&
              !o.minute && !o.second && !o.dateStyle && !o.timeStyle) {
            o.year = 'numeric'; o.month = 'numeric'; o.day = 'numeric';
            o.hour = 'numeric'; o.minute = 'numeric'; o.second = 'numeric';
          }
          return new OrigDTF(locales, o).format(this);
        };
      }
      P.toLocaleDateString = locale('date');
      P.toLocaleTimeString = locale('time');
      P.toLocaleString = locale('both');
      // Date() called as a function returns the current date as a (local) string.
      var OrigDate = globalThis.Date;
      function OxideDate() {
        if (!new.target) return new OrigDate().toString();
        var args = Array.prototype.slice.call(arguments);
        // Multi-argument construction is wall time in the local zone:
        // reinterpret it in TZ. Single-argument (instant/string) is unchanged.
        if (args.length >= 2) {
          var y = args[0];
          var year = (y >= 0 && y <= 99) ? 1900 + y : y;
          return new OrigDate(fromWall(year, args[1], args.length > 2 ? args[2] : 1,
            args.length > 3 ? args[3] : 0, args.length > 4 ? args[4] : 0,
            args.length > 5 ? args[5] : 0, args.length > 6 ? args[6] : 0));
        }
        return Reflect.construct(OrigDate, args, new.target);
      }
      OxideDate.prototype = OrigDate.prototype;
      OxideDate.now = OrigDate.now;
      OxideDate.parse = OrigDate.parse;
      OxideDate.UTC = OrigDate.UTC;
      globalThis.Date = OxideDate;
    });
  }
""";

  /// Wraps Blob workers with the timezone prelude. Only blob: URLs
  /// are wrapped: rewriting a same-origin classic worker through a
  /// blob would change its location and relative importScripts
  /// resolution, breaking real sites. The wrapper preserves the
  /// options argument; module workers are left alone (importScripts
  /// does not exist there). Needs TZ and the patch string from the
  /// script above (WORKER_TZ_PATCH is substituted by _locationScript
  /// via the WORKER_PATCH placeholder below).
  static const String _workerWrapBlock = r"""
  safe(function () {
    if (!TZ || typeof Worker !== 'function') return;
    var OrigWorker = window.Worker;
    var PATCH = WORKER_TZ_PATCH;
    function WrappedWorker(url, opts) {
      try {
        if (!opts || opts.type !== 'module') {
          var abs = new URL(String(url), location.href);
          if (abs.protocol === 'blob:') {
            var src = PATCH + ';importScripts(' + JSON.stringify(abs.href) + ');';
            var blobUrl = URL.createObjectURL(
              new Blob([src], {type: 'text/javascript'}));
            return new OrigWorker(blobUrl, opts);
          }
        }
      } catch (e) {}
      return new OrigWorker(url, opts);
    }
    WrappedWorker.prototype = OrigWorker.prototype;
    window.Worker = WrappedWorker;
  });
""";

  /// Motion and orientation sensors: listeners are dropped and handler properties stay null.
  static String get motionScript =>
      r'''
(function(){
  function safe(f){ try { f(); } catch (e) {} }
  if (window[__GUARD__]) return;
  Object.defineProperty(window, __GUARD__, {value: true});
  var MOTION = {devicemotion: 1, deviceorientation: 1, deviceorientationabsolute: 1};
  safe(function () {
    var origAdd = EventTarget.prototype.addEventListener;
    EventTarget.prototype.addEventListener = function (type) {
      if (MOTION[type]) return undefined;
      return origAdd.apply(this, arguments);
    };
  });
  ['ondevicemotion', 'ondeviceorientation', 'ondeviceorientationabsolute'].forEach(function (n) {
    safe(function () {
      Object.defineProperty(window, n, {get: function () { return null; }, set: function () {}, configurable: true});
    });
  });
  safe(function () {
    if (window.DeviceMotionEvent) DeviceMotionEvent.requestPermission = function () { return Promise.resolve('denied'); };
    if (window.DeviceOrientationEvent) DeviceOrientationEvent.requestPermission = function () { return Promise.resolve('denied'); };
  });
})();
'''
          .replaceAll('__GUARD__', pageGuardJs('mot'));
}
