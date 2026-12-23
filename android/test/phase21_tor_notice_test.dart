import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/tor_exit.dart';

String _read(String path) => File(path).readAsStringSync();
const _kt = 'android/app/src/main/kotlin/org/oxide/browser';
const _res = 'android/app/src/main/res';

void main() {
  group('Tor exit relay (21.3)', () {
    test('a successful lookup gives the IP and the country in capitals', () {
      final e = TorExit.fromMap({'ok': true, 'reason': null, 'nick': 'exitA', 'ip': '185.220.101.4', 'country': 'DE'});
      expect(e.ok, isTrue);
      expect(e.ip, '185.220.101.4');
      expect(e.country, 'de');
      expect(e.countryLabel, 'DE');
      expect(e.nick, 'exitA');
    });

    test('an unknown country is shown as unknown, not as a code', () {
      final e = TorExit.fromMap({'ok': true, 'ip': '10.0.0.1', 'country': '??'});
      expect(e.countryLabel, 'Unknown country');
    });

    test('a hidden IP is kept empty so the row can say IP hidden', () {
      final e = TorExit.fromMap({'ok': true, 'ip': '', 'country': 'nl'});
      expect(e.ip, isEmpty);
      expect(e.countryLabel, 'NL');
    });

    test('each failure reason has a plain sentence', () {
      expect(TorExit.fromMap({'ok': false, 'reason': 'tor_not_ready'}).message, 'Tor is not connected yet.');
      expect(TorExit.fromMap({'ok': false, 'reason': 'no_circuit'}).message, contains('No standard circuit'));
      expect(TorExit.fromMap({'ok': false, 'reason': 'control_failed'}).message, 'Could not read the exit right now.');
    });

    test('the native lookup reads the newest built general circuit and never goes online', () {
      final src = _read('$_kt/TorProxyManager.kt');
      expect(src, contains('fun exitCircuit('));
      expect(src, contains('PURPOSE=GENERAL'));
      // 21 Dec 2026: the relay lookups now run in one helper (`fp`). Still control-port only.
      expect(src, contains('ns/id/\$fp'));
      expect(src, contains('"hops" to hops'));
      expect(src, contains('ip-to-country/\$ip'));
      expect(src, isNot(contains('HttpURLConnection')));
      final main = _read('$_kt/MainActivity.kt');
      expect(main, contains('"exitCircuit" -> torManager.exitCircuit'));
      expect(_read('lib/services/platform_service.dart'), contains("exitCircuit() => _invoke('exitCircuit')"));
    });

    test('the Tor section (connected bar, exit row, New Tor Circuit) is Tor-tab only; normal tabs keep the open-in-Tor button', () {
      final src = _read('lib/widgets/shield_popover.dart');
      // Owner, 23 Dec 2026: no Tor connected bar in a normal tab's shield.
      expect(src, contains('if (!isOnion) return const SizedBox.shrink();'));
      expect(src, isNot(contains('if (isOnion || torOn)')));
      expect(src, isNot(contains('if (torOn && !isOnion)')));
      expect(src, contains('Open Current Page in Tor Tab'));
      expect(src, contains('class _TorExitRow'));
      expect(src, contains('Future<bool> Function() onNewTorCircuit'));
    });
  });

  group('Private tab notice (21.2)', () {
    test('the notice is visible: new channel, default importance, silent', () {
      final src = _read('$_kt/BurnForegroundService.kt');
      expect(src, contains('const val CHANNEL_ID = "oxide_private_tabs_v2"'));
      expect(src, contains('IMPORTANCE_DEFAULT'));
      expect(src, contains('.setSilent(true)'));
      expect(src, contains('deleteNotificationChannel(OLD_CHANNEL_ID)'));
    });

    test('the notice says how many tabs are open and uses the brand icon', () {
      final src = _read('$_kt/BurnForegroundService.kt');
      expect(src, contains('"Private tabs open"'));
      expect(src, contains('"\$n \$noun open.'));
      expect(src, contains('R.drawable.ic_stat_oxide'));
      expect(src, contains('"Burn Now"'));
    });

    test('the count travels from the shell to the service', () {
      final shell = _read('lib/screens/browser_shell.dart');
      expect(shell, contains('startBurnService(mode, count: next)'));
      expect(shell, contains('if ((prev ?? 0) == 0)'));
      expect(_read('lib/services/platform_service.dart'), contains("{'mode': mode, 'count': count}"));
      final main = _read('$_kt/MainActivity.kt');
      expect(main, contains('call.argument<Int>("count")'));
    });

    test('download and playback notifications use the brand small icon', () {
      expect(_read('$_kt/DownloadNotifier.kt'), contains('.setSmallIcon(R.drawable.ic_stat_oxide)'));
      expect(_read('$_kt/PlaybackService.kt'), contains('.setSmallIcon(R.drawable.ic_stat_oxide)'));
      expect(_read('$_kt/DownloadNotifier.kt'), isNot(contains('setSmallIcon(R.drawable.ic_notif_download)')));
    });
  });

  group('Splash screen (21.1)', () {
    test('the launch screen shows the brand mark on the ink background', () {
      for (final f in ['$_res/drawable/launch_background.xml', '$_res/drawable-v21/launch_background.xml']) {
        final src = _read(f);
        expect(src, contains('#0D1211'), reason: f);
        expect(src, contains('@drawable/splash_logo'), reason: f);
      }
      expect(File('$_res/drawable-nodpi/splash_logo.png').existsSync(), isTrue);
    });

    test('Android 12 and later use the brand splash icon', () {
      final src = _read('$_res/values-v31/styles.xml');
      expect(src, contains('android:windowSplashScreenAnimatedIcon'));
      expect(src, contains('@drawable/splash_android12'));
      expect(File('$_res/drawable-nodpi/splash_android12.png').existsSync(), isTrue);
    });
  });
}
