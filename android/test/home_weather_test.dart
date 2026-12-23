import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('weather opt-in (Open-Meteo, typed city, no location)', () {
    test('off by default: load returns null and makes no request', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await HomeWeather.enabled, isFalse);
      expect(await HomeWeather.load(), isNull);
      expect(await HomeWeather.cached(), isNull);
    });

    test('geocoding matches carry region/country for disambiguation', () {
      final cities = HomeWeather.parseGeocoding({
        'results': [
          {
            'name': 'Paris',
            'admin1': 'Île-de-France',
            'country': 'France',
            'latitude': 48.85,
            'longitude': 2.35,
          },
          {
            'name': 'Paris',
            'admin1': 'Texas',
            'country': 'United States',
            'latitude': 33.66,
            'longitude': -95.55,
          },
          {'name': 'Broken'},
        ],
      });
      expect(cities, hasLength(2));
      expect(cities.first.label, 'Paris, Île-de-France, France');
      expect(cities.last.label, 'Paris, Texas, United States');
      expect(HomeWeather.parseGeocoding({}), isEmpty);
    });

    test('forecast parse: Now is the current hour, real condition/icon', () {
      final data = HomeWeather.parseForecast({
        'current': {
          'time': '2026-12-22T14:37',
          'temperature_2m': 31.4,
          'weather_code': 61,
          'is_day': 1,
        },
        'hourly': {
          'time': [
            '2026-12-22T13:00',
            '2026-12-22T14:00',
            '2026-12-22T15:00',
            '2026-12-22T16:00',
            '2026-12-22T17:00',
            '2026-12-22T18:00',
          ],
          'temperature_2m': [30.0, 31.0, 32.0, 31.5, 30.5, 29.5],
        },
        'daily': {
          'temperature_2m_max': [33.0, 32.0],
          'temperature_2m_min': [24.0, 23.0],
        },
      }, city: 'Dubai');
      expect(data, isNotNull);
      expect(data!.city, 'Dubai');
      expect(data.condition, 'Rain');
      expect(data.iconName, 'cloud_rain');
      expect(data.hourly.first, ('Now', 31.0));
      expect(data.hourly[1].$1, '15:00');
      expect(data.highC, 33.0);
      // Cache round-trip keeps the condition code/icon.
      final restored = HomeWeatherData.fromJson(data.toJson());
      expect(restored!.iconName, 'cloud_rain');
    });

    test('condition labels and icons cover WMO codes', () {
      expect(HomeWeather.conditionLabel(0, isDay: true), 'Clear sky');
      expect(HomeWeather.conditionLabel(0, isDay: false), 'Clear evening');
      expect(HomeWeather.iconForCode(0, isNight: false), 'sun');
      expect(HomeWeather.iconForCode(0, isNight: true), 'moon');
      expect(HomeWeather.iconForCode(3, isNight: false), 'cloud');
      expect(HomeWeather.iconForCode(95, isNight: false), 'cloud_lightning');
      expect(HomeWeather.iconForCode(71, isNight: false), 'cloud_snow');
    });

    test('no location permission is used for weather', () {
      final svc = File('lib/services/home_widgets.dart').readAsStringSync();
      expect(svc, contains('geocoding-api.open-meteo.com'));
      expect(svc, contains('api.open-meteo.com'));
      expect(svc.toLowerCase(), isNot(contains('geolocator')));
      expect(svc, isNot(contains('ACCESS_FINE_LOCATION')));
      expect(svc, isNot(contains('ACCESS_COARSE_LOCATION')));
    });
  });
}
