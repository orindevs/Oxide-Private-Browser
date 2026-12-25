import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bounded_http.dart';

/// Data for the concept Home widgets (weather / now playing / focus).
/// Everything here is local-first: weather is opt-in only (the user types a
/// city; nothing is fetched, and no location is read, before that), focus is
/// a local timer in SharedPreferences, and now playing reads Oxide's own
/// native media session. No accounts, no telemetry, no AI.

class HomeWeatherData {
  final double tempC;
  final String condition;
  final double highC;
  final double lowC;
  final bool isNight;

  /// WMO weather code from Open-Meteo; -1 when unknown (old cache).
  final int conditionCode;

  /// Next hours for the line chart: (label, tempC), first label is 'Now'.
  final List<(String, double)> hourly;
  final String city;

  const HomeWeatherData({
    required this.tempC,
    required this.condition,
    required this.highC,
    required this.lowC,
    required this.isNight,
    this.conditionCode = -1,
    required this.hourly,
    required this.city,
  });

  Map<String, dynamic> toJson() => {
    'tempC': tempC,
    'condition': condition,
    'highC': highC,
    'lowC': lowC,
    'isNight': isNight,
    'conditionCode': conditionCode,
    'hourly': [
      for (final h in hourly) [h.$1, h.$2],
    ],
    'city': city,
  };

  static HomeWeatherData? fromJson(Map<String, dynamic> j) {
    try {
      return HomeWeatherData(
        tempC: (j['tempC'] as num).toDouble(),
        condition: j['condition'] as String,
        highC: (j['highC'] as num).toDouble(),
        lowC: (j['lowC'] as num).toDouble(),
        isNight: j['isNight'] == true,
        conditionCode: (j['conditionCode'] as num?)?.toInt() ?? -1,
        hourly: [
          for (final h in (j['hourly'] as List))
            ((h as List)[0] as String, (h[1] as num).toDouble()),
        ],
        city: j['city'] as String,
      );
    } catch (_) {
      return null;
    }
  }

  /// OxideIcon key matching the real condition, not always sun/moon.
  String get iconName =>
      HomeWeather.iconForCode(conditionCode, isNight: isNight);
}

class HomeMediaData {
  final bool hasMedia;
  final String title;
  final String artist;

  /// Host of the tab playing (e.g. youtube.com); '' when unknown.
  final String host;
  final bool playing;

  /// Dart tab id of the playing tab; '' when unknown. Thumbnail tap
  /// selects this exact tab (no new tab, no reload).
  final String tabId;

  /// Live page address; used only to un-park the tab from Home
  /// (restore its URL/title) without navigating or reloading it.
  final String url;

  /// Real position/duration from the media session; -1 when the site
  /// does not report them (seek is then hidden, never faked).
  final int positionMs;
  final int durationMs;

  /// Session artwork/thumbnail bytes from the site, or null. Never a
  /// stock image: no artwork means the honest icon fallback.
  final Uint8List? artwork;

  const HomeMediaData({
    required this.hasMedia,
    required this.title,
    required this.artist,
    this.host = '',
    required this.playing,
    this.tabId = '',
    this.url = '',
    this.positionMs = -1,
    this.durationMs = -1,
    this.artwork,
  });

  /// 0.1, or null when the site does not report a duration.
  double? get progress => durationMs > 0 && positionMs >= 0
      ? (positionMs / durationMs).clamp(0, 1)
      : null;

  bool get canSeek => hasMedia && durationMs > 0;

  static const empty = HomeMediaData(
    hasMedia: false,
    title: '',
    artist: '',
    playing: false,
  );

  static String formatTime(int ms) {
    if (ms < 0) return '--:--';
    final total = ms ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final sec = (total % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
  }
}

class HomeFocusData {
  final bool running;
  final int todaySeconds;
  final int goalMinutes;

  const HomeFocusData({
    required this.running,
    required this.todaySeconds,
    required this.goalMinutes,
  });

  double get fraction =>
      goalMinutes <= 0 ? 0 : (todaySeconds / (goalMinutes * 60)).clamp(0, 1);
  int get percent => (fraction * 100).round();

  String get todayLabel {
    final m = todaySeconds ~/ 60;
    if (m < 60) return '${m}m today';
    return '${m ~/ 60}h ${m % 60}m today';
  }
}

/// One Open-Meteo geocoding match the user can pick. [label] carries the
/// region/country so same-named cities (Paris FR vs Paris US) are never
/// silently confused; only [name] is shown on the Home card.
class HomeWeatherCity {
  final String name;
  final String region;
  final String country;
  final double latitude;
  final double longitude;
  const HomeWeatherCity({
    required this.name,
    this.region = '',
    this.country = '',
    required this.latitude,
    required this.longitude,
  });
  String get label => [
    name,
    if (region.isNotEmpty && region != name) region,
    if (country.isNotEmpty) country,
  ].join(', ');
}

/// Opt-in weather via Open-Meteo (no key, no account). The city name the
/// user types is the only thing ever sent, and only after they opt in.
/// No location permission is read or requested for weather, ever.
class HomeWeather {
  HomeWeather._();

  static const _kCity = 'home_weather_city_v1';
  static const _kLat = 'home_weather_lat_v1';
  static const _kLon = 'home_weather_lon_v1';
  static const _kCache = 'home_weather_cache_v1';
  static const _kFetchedAt = 'home_weather_fetched_at_v1';

  static Future<bool> get enabled async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kCity) != null;
  }

  static Future<HomeWeatherData?> cached() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCache);
    if (raw == null) return null;
    try {
      return HomeWeatherData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// Returns cached data immediately and refreshes in the background when
  /// the cache is older than an hour. [onFresh] fires with new data.
  /// Weather off (no saved city) returns null and makes no request.
  static Future<HomeWeatherData?> load({
    void Function(HomeWeatherData)? onFresh,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final city = prefs.getString(_kCity);
    if (city == null) return null;
    final data = await cached();
    final fetchedAt = prefs.getInt(_kFetchedAt) ?? 0;
    final stale =
        DateTime.now().millisecondsSinceEpoch - fetchedAt >
        const Duration(hours: 1).inMilliseconds;
    if (stale) {
      unawaited(
        refresh().then((fresh) {
          if (fresh != null) onFresh?.call(fresh);
        }),
      );
    }
    return data;
  }

  /// City search for the opt-in dialog: up to 5 geocoding matches for the
  /// typed text. Returns null when the service did not answer (distinct
  /// from an empty list = no such city), so the UI can say which happened.
  static Future<List<HomeWeatherCity>?> searchCities(String query) async {
    final name = query.trim();
    if (name.length < 2) return const [];
    try {
      final geo = await _getJson(
        Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
          'name': name,
          'count': '5',
          'language': 'en',
          'format': 'json',
        }),
      );
      if (geo == null) return null;
      return parseGeocoding(geo);
    } catch (_) {
      return null;
    }
  }

  static List<HomeWeatherCity> parseGeocoding(Map<String, dynamic> geo) {
    final results = geo['results'];
    if (results is! List) return const [];
    return [
      // The request asks for 5; never iterate an unbounded list a
      // hostile endpoint chose to send.
      for (final r in results.take(20))
        if (r is Map<String, dynamic> &&
            r['name'] is String &&
            r['latitude'] is num &&
            r['longitude'] is num)
          HomeWeatherCity(
            name: r['name'] as String,
            region: r['admin1'] as String? ?? '',
            country: r['country'] as String? ?? '',
            latitude: (r['latitude'] as num).toDouble(),
            longitude: (r['longitude'] as num).toDouble(),
          ),
    ];
  }

  /// Opt in with a typed city (first geocoding match). Returns an error
  /// message, or null on success. Prefer [enableCity] with a picked match.
  static Future<String?> enable(String city) async {
    final name = city.trim();
    if (name.isEmpty) return 'Type a city name first.';
    final matches = await searchCities(name);
    if (matches == null) return 'Weather service did not answer. Try again.';
    if (matches.isEmpty) return 'Could not find “$name”. Check the spelling.';
    return enableCity(matches.first);
  }

  /// Opt in with a picked city. The forecast is fetched FIRST and the
  /// city/coords/cache are only persisted once it succeeds, so a failed
  /// save never leaves weather half-on or a stale cache under a new city.
  static Future<String?> enableCity(HomeWeatherCity city) async {
    final data = await _fetch(city.name, city.latitude, city.longitude);
    if (data == null) return 'Weather service did not answer. Try again.';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCity, city.name);
    await prefs.setDouble(_kLat, city.latitude);
    await prefs.setDouble(_kLon, city.longitude);
    await prefs.setString(_kCache, jsonEncode(data.toJson()));
    await prefs.setInt(_kFetchedAt, DateTime.now().millisecondsSinceEpoch);
    return null;
  }

  static Future<void> disable() async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in [_kCity, _kLat, _kLon, _kCache, _kFetchedAt]) {
      await prefs.remove(k);
    }
  }

  static Future<HomeWeatherData?> refresh() async {
    final prefs = await SharedPreferences.getInstance();
    final city = prefs.getString(_kCity);
    final lat = prefs.getDouble(_kLat);
    final lon = prefs.getDouble(_kLon);
    if (city == null || lat == null || lon == null) return null;
    final data = await _fetch(city, lat, lon);
    if (data == null) return null;
    await prefs.setString(_kCache, jsonEncode(data.toJson()));
    await prefs.setInt(_kFetchedAt, DateTime.now().millisecondsSinceEpoch);
    return data;
  }

  static Future<HomeWeatherData?> _fetch(
    String city,
    double lat,
    double lon,
  ) async {
    try {
      final j = await _getJson(
        Uri.https('api.open-meteo.com', '/v1/forecast', {
          'latitude': '$lat',
          'longitude': '$lon',
          'current': 'temperature_2m,weather_code,is_day',
          'hourly': 'temperature_2m',
          'daily': 'temperature_2m_max,temperature_2m_min',
          'timezone': 'auto',
          'forecast_days': '2',
        }),
      );
      if (j == null) return null;
      return parseForecast(j, city: city);
    } catch (_) {
      return null;
    }
  }

  /// Pure forecast parsing (unit-tested). The hourly chart starts at the
  /// current hour (floor), so "Now" is this hour's point, not next hour's.
  static HomeWeatherData? parseForecast(
    Map<String, dynamic> j, {
    required String city,
  }) {
    try {
      final current = j['current'] as Map<String, dynamic>;
      final daily = j['daily'] as Map<String, dynamic>;
      final hourly = j['hourly'] as Map<String, dynamic>;
      final times = (hourly['time'] as List).cast<String>();
      final temps = (hourly['temperature_2m'] as List)
          .map((e) => (e as num).toDouble())
          .toList();
      final nowIso = current['time'] as String;
      var start = times.lastIndexWhere((t) => t.compareTo(nowIso) <= 0);
      if (start < 0) start = 0;
      final points = <(String, double)>[];
      for (var i = 0; i < 5 && start + i < times.length; i++) {
        final t = times[start + i];
        points.add((i == 0 ? 'Now' : t.substring(11, 16), temps[start + i]));
      }
      final isDay = (current['is_day'] as num?)?.toInt() == 1;
      final code = (current['weather_code'] as num?)?.toInt() ?? -1;
      return HomeWeatherData(
        tempC: (current['temperature_2m'] as num).toDouble(),
        condition: conditionLabel(code, isDay: isDay),
        conditionCode: code,
        highC: ((daily['temperature_2m_max'] as List).first as num).toDouble(),
        lowC: ((daily['temperature_2m_min'] as List).first as num).toDouble(),
        isNight: !isDay,
        hourly: points,
        city: city,
      );
    } catch (_) {
      return null;
    }
  }

  static String conditionLabel(int code, {required bool isDay}) {
    return switch (code) {
      0 => isDay ? 'Clear sky' : 'Clear evening',
      1 => 'Mostly clear',
      2 => 'Partly cloudy',
      3 => 'Overcast',
      45 || 48 => 'Foggy',
      51 || 53 || 55 || 56 || 57 => 'Drizzle',
      61 || 63 || 65 || 66 || 67 || 80 || 81 || 82 => 'Rain',
      71 || 73 || 75 || 77 || 85 || 86 => 'Snow',
      95 || 96 || 99 => 'Thunderstorm',
      _ => '—',
    };
  }

  /// OxideIcon key for a WMO code (cloud/rain/snow/…), sun/moon only when
  /// it really is clear.
  static String iconForCode(int code, {required bool isNight}) {
    return switch (code) {
      0 || 1 => isNight ? 'moon' : 'sun',
      2 => 'cloud_sun',
      3 => 'cloud',
      45 || 48 => 'cloud_fog',
      51 || 53 || 55 || 56 || 57 => 'cloud_drizzle',
      61 || 63 || 65 || 66 || 67 || 80 || 81 || 82 => 'cloud_rain',
      71 || 73 || 75 || 77 || 85 || 86 => 'cloud_snow',
      95 || 96 || 99 => 'cloud_lightning',
      _ => isNight ? 'moon' : 'sun',
    };
  }

  static Future<Map<String, dynamic>?> _getJson(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(uri);
      // Pinned to the Open-Meteo hosts the caller built: a redirect
      // must not carry the typed city or saved coordinates elsewhere.
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final body = utf8.decode(
        await readBoundedBody(
          res,
          maxBytes: 256 * 1024,
          timeout: const Duration(seconds: 10),
        ),
      );
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }
}

/// Local focus timer: start/pause a session, minutes accumulate per day.
class HomeFocus {
  HomeFocus._();

  static const _kDay = 'home_focus_day_v1';
  static const _kSeconds = 'home_focus_seconds_v1';
  static const _kRunningSince = 'home_focus_running_since_v1';
  static const _kGoal = 'home_focus_goal_minutes_v1';

  static String _today() {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  static Future<HomeFocusData> load() async {
    final prefs = await SharedPreferences.getInstance();
    final goal = prefs.getInt(_kGoal) ?? 180;
    if (prefs.getString(_kDay) != _today()) {
      await prefs.setString(_kDay, _today());
      await prefs.setInt(_kSeconds, 0);
      await prefs.remove(_kRunningSince);
      return HomeFocusData(running: false, todaySeconds: 0, goalMinutes: goal);
    }
    var seconds = prefs.getInt(_kSeconds) ?? 0;
    final since = prefs.getInt(_kRunningSince);
    if (since != null) {
      seconds += (DateTime.now().millisecondsSinceEpoch - since) ~/ 1000;
    }
    return HomeFocusData(
      running: since != null,
      todaySeconds: seconds,
      goalMinutes: goal,
    );
  }

  static Future<HomeFocusData> toggle() async {
    final prefs = await SharedPreferences.getInstance();
    final current = await load();
    if (current.running) {
      await prefs.setInt(_kSeconds, current.todaySeconds);
      await prefs.remove(_kRunningSince);
    } else {
      await prefs.setString(_kDay, _today());
      await prefs.setInt(_kRunningSince, DateTime.now().millisecondsSinceEpoch);
    }
    return load();
  }

  static Future<HomeFocusData> setGoalMinutes(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kGoal, minutes);
    return load();
  }
}

bool _isOnionMedia(Object? host, Object? url) {
  bool onion(String h) {
    final clean = h.toLowerCase().replaceAll(RegExp(r'\.$'), '');
    return clean == 'onion' || clean.endsWith('.onion');
  }

  if (host is String && onion(host)) return true;
  if (url is String) {
    final h = Uri.tryParse(url)?.host ?? '';
    if (h.isNotEmpty && onion(h)) return true;
  }
  return false;
}

/// Reads/controls Oxide's own native media session (background playback).
class HomeMedia {
  HomeMedia._();

  static const _channel = MethodChannel('org.oxide.browser/platform');

  static Future<HomeMediaData> state() async {
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>(
        'homeMediaState',
      );
      if (r == null || r['hasMedia'] != true) return HomeMediaData.empty;
      // Defence in depth: an onion host/address never shows on Home.
      if (_isOnionMedia(r['host'], r['url'])) return HomeMediaData.empty;
      final art = r['artwork'];
      return HomeMediaData(
        hasMedia: true,
        title: r['title'] as String? ?? '',
        artist: r['artist'] as String? ?? '',
        host: r['host'] as String? ?? '',
        playing: r['playing'] == true,
        tabId: r['tabId'] as String? ?? '',
        url: r['url'] as String? ?? '',
        positionMs: (r['positionMs'] as num?)?.toInt() ?? -1,
        durationMs: (r['durationMs'] as num?)?.toInt() ?? -1,
        artwork: art is Uint8List && art.isNotEmpty ? art : null,
      );
    } catch (_) {
      return HomeMediaData.empty;
    }
  }

  /// Playing-pages history for the Media Queue, most recent first.
  /// Native auto-removes entries on Stop, tab close, or a track that
  /// ends with no next track; polling keeps the queue current.
  static Future<List<HomeMediaData>> history() async {
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>(
        'homeMediaHistory',
      );
      final entries = r?['entries'];
      if (entries is! List) return const [];
      return [
        for (final e in entries)
          if (e is Map && !_isOnionMedia(e['host'], e['url']))
            HomeMediaData(
              hasMedia: true,
              title: e['title'] as String? ?? '',
              artist: e['artist'] as String? ?? '',
              host: e['host'] as String? ?? '',
              playing: e['playing'] == true,
              tabId: e['tabId'] as String? ?? '',
              url: e['url'] as String? ?? '',
              positionMs: (e['positionMs'] as num?)?.toInt() ?? -1,
              durationMs: (e['durationMs'] as num?)?.toInt() ?? -1,
              artwork:
                  e['artwork'] is Uint8List &&
                      (e['artwork'] as Uint8List).isNotEmpty
                  ? e['artwork'] as Uint8List
                  : null,
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// action: play | pause | next | previous
  static Future<void> control(String action) async {
    try {
      await _channel.invokeMethod<void>('homeMediaControl', {'action': action});
    } catch (_) {}
  }

  /// Seek the playing tab's media session to [positionMs].
  static Future<void> seekTo(int positionMs) async {
    try {
      await _channel.invokeMethod<void>('homeMediaControl', {
        'action': 'seek',
        'positionMs': positionMs,
      });
    } catch (_) {}
  }
}

/// Home section order (drag-and-drop rearrange on Home). Sections are
/// shortcuts / weather / nowPlaying / focus; clock + search stay fixed
/// at the top. Stored locally, unknown/missing ids heal to the default
/// order so an update can never lose a section.
class HomeSectionOrder {
  HomeSectionOrder._();
  static const List<String> defaults = [
    'shortcuts',
    'weather',
    'nowPlaying',
    'focus',
  ];
  static const _key = 'home_section_order_v1';

  static List<String> heal(List<String> raw) {
    final out = <String>[];
    for (final id in raw) {
      if (defaults.contains(id) && !out.contains(id)) out.add(id);
    }
    for (final id in defaults) {
      if (!out.contains(id)) out.add(id);
    }
    return out;
  }

  static Future<List<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return heal(prefs.getStringList(_key) ?? defaults);
  }

  static Future<void> save(List<String> order) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, heal(order));
  }
}
