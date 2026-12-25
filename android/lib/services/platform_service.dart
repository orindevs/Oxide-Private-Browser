import 'dart:async';

import 'package:flutter/services.dart';

import 'profiles.dart';

/// Platform bridge for Oxide native Android capabilities (MethodChannel org.oxide.browser/platform).
/// Every call returns a map with `ok` (bool). Missing plugins degrade to `ok: false`.
class PlatformService {
  PlatformService._();
  static final PlatformService instance = PlatformService._();

  static const MethodChannel _method = MethodChannel(
    'org.oxide.browser/platform',
  );
  static const EventChannel _shieldEvents = EventChannel(
    'org.oxide.browser/shield_events',
  );
  static const EventChannel _torEvents = EventChannel(
    'org.oxide.browser/tor_events',
  );
  static const EventChannel _permissionEvents = EventChannel(
    'org.oxide.browser/permission_events',
  );

  final StreamController<void> _externalLinkSignal =
      StreamController<void>.broadcast();
  bool _nativeListening = false;

  /// Fires when another app sends an http(s) link to Oxide. Call [takeExternalLink] to read it.
  Stream<void> get externalLinkSignal => _externalLinkSignal.stream;

  final StreamController<void> _shortcutSignal =
      StreamController<void>.broadcast();

  /// Fires when a launcher shortcut was used. Call [takeShortcut] to read it.
  Stream<void> get shortcutSignal => _shortcutSignal.stream;

  final StreamController<void> _openMediaTabSignal =
      StreamController<void>.broadcast();

  /// Fires when the media notification/thumbnail was tapped. Call
  /// [takeOpenMediaTab] for the playing tab id to select as-is.
  Stream<void> get openMediaTabSignal => _openMediaTabSignal.stream;

  final StreamController<Map<String, dynamic>> _burnFinishedSignal =
      StreamController<Map<String, dynamic>>.broadcast();

  final StreamController<Map<String, dynamic>> _ttsSignal =
      StreamController<Map<String, dynamic>>.broadcast();

  final StreamController<Map<String, dynamic>> _glassSignal =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Battery Saver / reduce-transparency state from native:
  /// {powerSave, reduceTransparency}. Glass goes solid while either is on.
  Stream<Map<String, dynamic>> get glassSystemState => _glassSignal.stream;

  final StreamController<Map<String, dynamic>> _filterProgressSignal =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Filter-list download progress: {index, total, bytes, totalBytes}
  /// (totalBytes -1 when the server sent no length).
  Stream<Map<String, dynamic>> get filterUpdateProgress =>
      _filterProgressSignal.stream;

  /// Reader TTS state from native Android TextToSpeech:
  /// {state: playing|paused|stopped|done|error, index, total}.
  Stream<Map<String, dynamic>> get ttsState => _ttsSignal.stream;

  /// Fires when native BurnManager finishes a session/all burn (e.g. from notification action).
  Stream<Map<String, dynamic>> get burnFinishedSignal =>
      _burnFinishedSignal.stream;

  final StreamController<void> _playUpdateNotificationSignal =
      StreamController<void>.broadcast();

  /// Fires when the Play update notification is tapped while Oxide is
  /// already running. The pending action rides the next check result.
  Stream<void> get playUpdateNotificationSignal =>
      _playUpdateNotificationSignal.stream;

  final StreamController<Map<String, dynamic>> _playUpdateStateSignal =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Play flexible-update install state: {state: downloading|downloaded|
  /// installed|failed|canceled, bytesDownloaded?, totalBytes?}.
  Stream<Map<String, dynamic>> get playUpdateState =>
      _playUpdateStateSignal.stream;

  /// Registers the handler for calls native makes to Dart. Safe to call more than once.
  void listenForNativeCalls() {
    if (_nativeListening) return;
    _nativeListening = true;
    _method.setMethodCallHandler((call) async {
      if (call.method == 'externalLink') _externalLinkSignal.add(null);
      if (call.method == 'shortcut') _shortcutSignal.add(null);
      if (call.method == 'openMediaTab') _openMediaTabSignal.add(null);
      if (call.method == 'burnFinished') {
        final args = call.arguments;
        _burnFinishedSignal.add(
          args is Map ? Map<String, dynamic>.from(args) : const {},
        );
      }
      if (call.method == 'ttsState') {
        final args = call.arguments;
        _ttsSignal.add(
          args is Map ? Map<String, dynamic>.from(args) : const {},
        );
      }
      if (call.method == 'glassSystemState') {
        final args = call.arguments;
        _glassSignal.add(
          args is Map ? Map<String, dynamic>.from(args) : const {},
        );
      }
      if (call.method == 'playUpdateNotification') {
        _playUpdateNotificationSignal.add(null);
      }
      if (call.method == 'playUpdateState') {
        final args = call.arguments;
        _playUpdateStateSignal.add(
          args is Map ? Map<String, dynamic>.from(args) : const {},
        );
      }
      if (call.method == 'filterUpdateProgress') {
        final args = call.arguments;
        _filterProgressSignal.add(
          args is Map ? Map<String, dynamic>.from(args) : const {},
        );
      }
      return null;
    });
  }

  /// Returns the pending external link and clears it, or null when there is none.
  /// Returns the launcher shortcut name (new-private-tab, new-onion-tab, search, burn), or null.
  Future<String?> takeShortcut() async {
    final r = await _invoke('takeShortcut');
    final name = r['name'];
    return r['ok'] == true && name is String ? name : null;
  }

  /// Opens a standard web page in a Custom Tab. Returns false when the phone has no suitable app.
  Future<bool> openCustomTab(String url) async {
    final r = await _invoke('openCustomTab', {'url': url});
    return r['ok'] == true;
  }

  /// True when [url] may be pinned to the Home screen: an https page with a
  /// real host, never an onion service. Callers also gate on a standard tab,
  /// so a private/onion page can never leave a launcher shortcut behind.
  static bool canPinToHome(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    return host.isNotEmpty && !host.endsWith('.onion');
  }

  /// Pins a Home-screen shortcut for an https page (ShortcutManager
  /// requestPinShortcut natively). Returns false when the launcher does not
  /// support pinned shortcuts or refuses; the system shows its own confirm
  /// dialog, so true means the request was accepted, not yet placed.
  /// [iconBytes] is the site icon when known; native falls back to the app icon.
  Future<bool> pinToHome({
    required String url,
    required String title,
    Uint8List? iconBytes,
  }) async {
    if (!canPinToHome(url)) return false;
    final uri = Uri.parse(url.trim());
    final label = title.trim().isEmpty ? uri.host : title.trim();
    final r = await _invoke('pinToHome', {
      'url': uri.toString(),
      'title': label,
      'iconBytes': iconBytes,
    });
    return r['ok'] == true;
  }

  /// Search text another app sent with a WEB_SEARCH intent, read once. Null when there is none.
  /// Playing tab id from a media notification tap, read once. Dart
  /// selects that existing standard tab; it never navigates/reloads.
  Future<String?> takeOpenMediaTab() async {
    final r = await _invoke('takeOpenMediaTab');
    final tabId = r['tabId'];
    return r['ok'] == true && tabId is String && tabId.isNotEmpty
        ? tabId
        : null;
  }

  Future<String?> takeWebSearch() async {
    final r = await _invoke('takeWebSearch');
    final q = r['query'];
    return r['ok'] == true && q is String && q.isNotEmpty ? q : null;
  }

  Future<String?> takeExternalLink() async {
    final r = await _invoke('takeExternalLink');
    final url = r['url'];
    return r['ok'] == true && url is String && url.isNotEmpty ? url : null;
  }

  /// Add to Home screen tap: the pinned https address, read once. Dart
  /// opens it in a standard tab (the user pinned it from one), never the
  /// external-link tab kind. Null when no pinned shortcut was tapped.
  Future<String?> takePinnedShortcut() async {
    final r = await _invoke('takePinnedShortcut');
    final url = r['url'];
    return r['ok'] == true && url is String && url.isNotEmpty ? url : null;
  }

  Stream<Map<String, dynamic>> get shieldEvents =>
      _shieldEvents.receiveBroadcastStream().map(_asMap).handleError((_) {});

  /// True while the Biometric Tab Lock holds the private tabs
  ///. Set from the state layer (platform_bridge_provider
  /// listens to privateLockedProvider). While held, site-permission
  /// prompts are refused here, at the service layer, and never reach the
  /// prompt UI: a prompt created under the lock must not reappear (or be
  /// answerable) after unlock, and its host/kinds must not be shown over
  /// the lock. Native answer() is idempotent (the pending entry is
  /// removed on first answer), so a widget-side gate denying the same id
  /// again is harmless.
  bool _permissionPromptsHeld = false;
  bool get permissionPromptsHeld => _permissionPromptsHeld;
  void setPermissionPromptsHeld(bool held) => _permissionPromptsHeld = held;

  /// Permission prompts raised for "Ask first" sites. Each event has
  /// id, host, kinds, tabId, tabKind, foreground and expiresAtMs. While
  /// [permissionPromptsHeld], each prompt is answered Block at once and
  /// dropped instead of emitted.
  Stream<Map<String, dynamic>> get permissionEvents => _permissionEvents
      .receiveBroadcastStream()
      .map(_asMap)
      .where((event) {
        if (!_permissionPromptsHeld) return true;
        final id = event['id'];
        if (id is num) unawaited(respondPermission(id.toInt(), false));
        return false;
      })
      .handleError((_) {});

  Stream<Map<String, dynamic>> get torEvents =>
      _torEvents.receiveBroadcastStream().map(_asMap).handleError((_) {});

  Future<Map<String, dynamic>> getPlatformInfo() => _invoke('getPlatformInfo');

  /// Real Widevine state from Android MediaDrm: {ok, available,
  /// securityLevel, version, hdcpLevel, maxHdcpLevel}. See DrmSupport.
  Future<Map<String, dynamic>> getDrmSupport() => _invoke('getDrmSupport');

  /// App-icon variants the user can pick in Settings. `white` is the
  /// white mark on a black tile, `black` the black mark on a white tile.
  static const List<String> appIconVariants = ['ember', 'white', 'black'];

  /// Current launcher icon variant, or null when native cannot say.
  Future<String?> appIconVariant() async {
    final r = await _invoke('getAppIcon');
    final v = r['variant'];
    return r['ok'] == true && v is String && appIconVariants.contains(v)
        ? v
        : null;
  }

  /// Switches the launcher icon. Native enables the chosen alias before
  /// disabling the others and never kills the app to do it.
  Future<bool> setAppIconVariant(String variant) async {
    if (!appIconVariants.contains(variant)) return false;
    final r = await _invoke('setAppIcon', {'variant': variant});
    return r['ok'] == true;
  }

  /// Media the sniffer found in standard tabs (memory only; never private,
  /// Tor, onion or YouTube). Returns {ok, items: [{url, pageUrl, tabId, kind,
  /// format, contentType, contentLength, seenAtMs}]}. [pageUrl] matches by
  /// page host; [tabId] is the WebExtension tab id when known. Prefer
  /// MediaSniffer.fetch (lib/services/media_sniffer.dart) over raw maps.
  Future<Map<String, dynamic>> mediaSniffed({int? tabId, String? pageUrl}) =>
      _invoke('mediaSniffed', {'tabId': tabId, 'pageUrl': pageUrl});
  Future<Map<String, dynamic>> requestDefaultBrowserRole() =>
      _invoke('requestDefaultBrowserRole');

  // Privacy surface
  Future<Map<String, dynamic>> getShieldStats() => _invoke('getShieldStats');
  Future<Map<String, dynamic>> setSiteShield(String host, bool enabled) =>
      _invoke('setSiteShield', {'host': host, 'enabled': enabled});

  /// Replaces the native shield-exception set with the active
  /// profile's (profile switch and start-up).
  Future<Map<String, dynamic>> replaceSiteShield(Set<String> hosts) =>
      _invoke('replaceSiteShield', {'hosts': hosts.toList()});
  Future<Map<String, dynamic>> setNativeConfig(Map<String, dynamic> config) =>
      _invoke('setNativeConfig', config);
  Future<Map<String, dynamic>> updateShieldRules() =>
      _invoke('updateShieldRules');

  /// Answers a permission prompt. An Allow sent while the private
  /// lock holds (for example from a dialog queued before the lock engaged)
  /// is forced to Block: nothing may grant a site permission
  /// behind the lock.
  Future<Map<String, dynamic>> respondPermission(int id, bool allow) => _invoke(
    'respondPermission',
    {'id': id, 'allow': allow && !_permissionPromptsHeld},
  );

  /// Opens Android's Private DNS page. The app does not change DNS itself.
  Future<Map<String, dynamic>> openPrivateDnsSettings() =>
      _invoke('openPrivateDnsSettings');

  /// Clears the cookies of one host (Shield popover). `{ok, error}`.
  Future<Map<String, dynamic>> clearSiteCookies(String host) =>
      _invoke('clearSiteCookies', {'host': host});

  /// Auto-Shred: cookies and site storage of one site (base domain), when its last tab closes.
  Future<Map<String, dynamic>> clearSiteData(String domain) =>
      _invoke('clearSiteData', {'domain': domain});

  /// Android's default apps page (Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS). `{ok}`.
  Future<Map<String, dynamic>> openDefaultAppsSettings() =>
      _invoke('openDefaultAppsSettings');

  // ---- Automatic Google Play updates (native PlayUpdateManager) ----
  // Play's In-App Updates API: a daily background check plus a throttled
  // launch check ask Google Play whether a newer Oxide is rolled out to
  // this user; only then is a notification posted. Tapping it (or
  // "Update now") starts Play's flexible in-app download. Non-Play
  // installs report state 'unavailable' and fall back to the monthly
  // calendar reminder below.

  /// Shows the update-reminder notification on the `oxide_updates`
  /// channel; tapping it opens Oxide's Play Store listing. `{ok}` is
  /// false when notifications are not allowed — the in-app dialog is
  /// the fallback, so callers must not treat false as an error.
  Future<Map<String, dynamic>> showUpdateReminderNotification(
    String title,
    String body,
  ) =>
      _invoke('showUpdateReminderNotification', {'title': title, 'body': body});

  /// Removes the update-reminder notification (the user acted on the
  /// in-app dialog, so the shade copy would be stale).
  Future<Map<String, dynamic>> cancelUpdateReminderNotification() =>
      _invoke('cancelUpdateReminderNotification');

  /// Opens Oxide's Play Store listing (`market://` first, https
  /// fallback). `{ok}` is false when neither could be opened.
  Future<Map<String, dynamic>> openPlayStoreListing() =>
      _invoke('openPlayStoreListing');

  /// Asks Google Play whether an update is available. [force] bypasses
  /// the 6-hour launch throttle (manual check / notification tap).
  /// Result: {ok, state, availableVersionCode, flexibleAllowed,
  /// suppressed, pendingAction} — state is available / downloaded /
  /// in_progress / not_available / unavailable. Native posts the
  /// system notification itself when Play reports an update.
  Future<Map<String, dynamic>> checkPlayUpdate({bool force = false}) =>
      _invoke('checkPlayUpdate', {'force': force});

  /// Starts Play's flexible in-app update flow (consent dialog, then
  /// background download). {ok, state: started|downloaded|available|
  /// not_available|unavailable}.
  Future<Map<String, dynamic>> startPlayUpdate() => _invoke('startPlayUpdate');

  /// Installs a downloaded flexible update and restarts Oxide.
  Future<Map<String, dynamic>> completePlayUpdate() =>
      _invoke('completePlayUpdate');

  /// "Remind me later" for a Play update: no dialog/notification for
  /// a week.
  Future<Map<String, dynamic>> snoozePlayUpdate() =>
      _invoke('snoozePlayUpdate');

  /// Opens Android's autofill service picker. Oxide itself does not fill forms.
  Future<Map<String, dynamic>> openAutofillPicker() =>
      _invoke('openAutofillPicker');

  /// `{ok, enabled, provider}`. `provider` is the active autofill app's name, or null.
  Future<Map<String, dynamic>> autofillStatus() => _invoke('autofillStatus');

  /// Material You wallpaper colours, `{ok, colors: [primary, ...]}`. `ok` is false
  /// below Android 12 or when the platform cannot read them.
  Future<Map<String, dynamic>> systemAccentColors() =>
      _invoke('systemAccentColors');

  /// User-triggered filter list download. Each item is {url, file}.
  Future<Map<String, dynamic>> downloadFilterLists(
    List<Map<String, String>> items,
  ) => _invoke('downloadFilterLists', {'items': items});

  /// Stops an in-flight filter download between/within lists. Lists
  /// already replaced stay replaced; the partial list is discarded and
  /// its previous copy kept (FilterDownloader).
  Future<Map<String, dynamic>> cancelFilterDownload() =>
      _invoke('cancelFilterDownload');

  /// {ok, powerSave, reduceTransparency} — initial glass auto-solid state.
  Future<Map<String, dynamic>> glassSystemStateNow() =>
      _invoke('getGlassSystemState');

  // Tor
  Future<Map<String, dynamic>> startTor() => _invoke('startTor');
  Future<Map<String, dynamic>> stopTor() => _invoke('stopTor');
  Future<Map<String, dynamic>> newTorCircuit() => _invoke('newTorCircuit');

  /// New identity. Wipes every Tor tab's storage and closes its page, then rotates circuits.
  Future<Map<String, dynamic>> newIdentity() => _invoke('newIdentity');

  /// The relays of the newest onion circuit (IP and country). Onion tabs only.
  Future<Map<String, dynamic>> onionCircuit() => _invoke('onionCircuit');
  Future<Map<String, dynamic>> exitCircuit() => _invoke('exitCircuit'); // 21.3
  Future<Map<String, dynamic>> getTorStatus() => _invoke('getTorStatus');

  /// Search suggestions through Tor's proxy when [viaTor]. Native only accepts the DuckDuckGo endpoint.
  Future<Map<String, dynamic>> fetchSuggestions(
    String url, {
    required bool viaTor,
  }) => _invoke('fetchSuggestions', {'url': url, 'viaTor': viaTor});

  // Burn & session
  Future<Map<String, dynamic>> setPrivateFlagSecure(bool enable) =>
      _invoke('setPrivateFlagSecure', {'enable': enable});

  /// Background Play: a full-screen in-app layer (Home, tab grid, a
  /// Settings-style route, the private lock) covers/uncovered the page
  /// area. Native starts the media notification service the moment a
  /// playing standard tab stops being the foreground visible page, and
  /// stops it when that page is foreground again.
  Future<Map<String, dynamic>> setMediaPageCovered(bool covered) =>
      _invoke('setMediaPageCovered', {'covered': covered});
  Future<Map<String, dynamic>> requestNotificationPermission() =>
      _invoke('requestNotificationPermission');
  Future<Map<String, dynamic>> startBurnService(String mode, {int count = 1}) =>
      _invoke('startBurnService', {'mode': mode, 'count': count});
  Future<Map<String, dynamic>> stopBurnService() => _invoke('stopBurnService');
  Future<Map<String, dynamic>> burnSession() => _invoke('burnSession');

  /// Burn in Standard mode. Clears the default web storage only. Private and Tor tabs are not touched.
  Future<Map<String, dynamic>> burnStandard() => _invoke('burnStandard');

  // Data
  Future<Map<String, dynamic>> clearBrowsingData(
    Map<String, dynamic> options,
  ) => _invoke('clearBrowsingData', options);

  /// Deletes one container's cookies, cache and site storage (slot 0
  /// to 4) in the active profile only.
  Future<Map<String, dynamic>> clearContainer(int slot) => _invoke(
    'clearContainer',
    {'slot': slot, 'profileId': Profiles.cachedActiveId},
  );

  /// Wipes a deleted profile's website data. Files stay on disk.
  Future<Map<String, dynamic>> clearProfileData(String profileId) =>
      _invoke('clearProfileData', {'profileId': profileId});

  // Temporary debug log: in-memory lines from the native side. See DebugLog.kt.
  /// [limit] asks for the newest lines only (the HUD). Null returns all of them.
  Future<Map<String, dynamic>> getDebugLogs({int? limit}) =>
      _invoke('getDebugLogs', limit == null ? null : {'limit': limit});

  /// Live engine status (ids, counts and sizes; never an address).
  Future<Map<String, dynamic>> getDiagnosticSnapshot() =>
      _invoke('getDiagnosticSnapshot');

  /// One Dart error for the native log, under tag "flutter".
  Future<Map<String, dynamic>> logFlutter(String message) =>
      _invoke('logFlutter', {'message': message});

  /// Moves the app to the background, as the Home key does. It does not close the app.
  Future<Map<String, dynamic>> moveToBackground() =>
      _invoke('moveToBackground');
  Future<Map<String, dynamic>> clearDebugLogs() => _invoke('clearDebugLogs');

  // Password vault (vault): AES-GCM key in Keystore, bound to BIOMETRIC_STRONG per use.
  Future<Map<String, dynamic>> vaultAvailable() => _invoke('vaultAvailable');
  Future<Map<String, dynamic>> tabLockAvailable() =>
      _invoke('tabLockAvailable');
  Future<Map<String, dynamic>> vaultRead() => _invoke('vaultRead');
  Future<Map<String, dynamic>> vaultWrite(String json) =>
      _invoke('vaultWrite', {'json': json});
  Future<Map<String, dynamic>> vaultReset() => _invoke('vaultReset');

  // Phase-1 encrypted local store: history/bookmarks/settings JSON is
  // encrypted natively under a hardware Keystore key (StrongBox where
  // available) that never reaches Dart. See LocalStoreCrypto.
  Future<Map<String, dynamic>> localCryptoStatus() =>
      _invoke('localCryptoStatus');
  Future<Map<String, dynamic>> localCryptoEncrypt(String key, String text) =>
      _invoke('localCryptoEncrypt', {'key': key, 'text': text});
  Future<Map<String, dynamic>> localCryptoDecrypt(String key, String text) =>
      _invoke('localCryptoDecrypt', {'key': key, 'text': text});

  // Bitwarden fetch-on-tap crypto (native, in-memory only). The
  // master password crosses the channel once per fetch and is never
  // stored; replies carry only the login hash / user key / field
  // plaintext for that one fetch.
  Future<Map<String, dynamic>> bitwardenLoginHash(
    String email,
    String password,
    int iterations,
  ) => _invoke('bitwardenLoginHash', {
    'email': email,
    'password': password,
    'iterations': iterations,
  });
  Future<Map<String, dynamic>> bitwardenUnlock(
    String email,
    String password,
    int iterations,
    String protectedKey,
  ) => _invoke('bitwardenUnlock', {
    'email': email,
    'password': password,
    'iterations': iterations,
    'protectedKey': protectedKey,
  });
  Future<Map<String, dynamic>> bitwardenDecryptField(
    String userKeyB64,
    String encString,
  ) => _invoke('bitwardenDecryptField', {
    'userKey': userKeyB64,
    'encString': encString,
  });
  Future<Map<String, dynamic>> bitwardenEncryptField(
    String userKeyB64,
    String plainText,
  ) => _invoke('bitwardenEncryptField', {
    'userKey': userKeyB64,
    'plainText': plainText,
  });

  /// Biometric confirmation before deleting every saved login. Returns {ok, reason}.
  Future<Map<String, dynamic>> vaultConfirmClear() =>
      _invoke('vaultConfirmClear');

  /// Biometric Tab Lock: fingerprint or face prompt to show private tabs again.
  Future<Map<String, dynamic>> privateUnlock() => _invoke('privateUnlock');

  /// One same-Wi-Fi sync round. Returns {ok, peers, payloads} or {ok:false, reason}.
  Future<Map<String, dynamic>> syncNow(String payload, {int seconds = 12}) =>
      _invoke('syncNow', {'payload': payload, 'seconds': seconds});

  /// SHA-256 of a finished download. Returns {ok, sha256} or {ok:false, reason}.
  Future<Map<String, dynamic>> downloadSha256(int id) =>
      _invoke('downloadSha256', {'id': id});

  /// SHA-256 of a saved file by its URI (library entries, also after a restart).
  Future<Map<String, dynamic>> downloadSha256Uri(String uri) =>
      _invoke('downloadSha256', {'uri': uri});

  /// Deletes a saved file. Returns {ok}.
  Future<Map<String, dynamic>> downloadDelete(String uri) =>
      _invoke('downloadDelete', {'uri': uri});

  /// Opens (or shares, when [share] is true) a saved file in another app.
  Future<Map<String, dynamic>> downloadOpen({
    required String uri,
    required String fileName,
    bool share = false,
    bool play = false,
  }) => _invoke('downloadOpen', {
    'uri': uri,
    'fileName': fileName,
    'share': share,
    'play': play,
  });

  /// Renames a saved file. Returns {ok, uri, fileName} (the URI can
  /// change for SAF documents) or {ok:false, reason}.
  Future<Map<String, dynamic>> downloadRename({
    required String uri,
    required String newName,
  }) => _invoke('downloadRename', {'uri': uri, 'newName': newName});

  /// A JPEG preview of a saved image in `bytes`, or ok:false.
  Future<Map<String, dynamic>> downloadThumb(String uri) =>
      _invoke('downloadThumb', {'uri': uri});

  /// Free and total bytes for the Downloads storage: {ok, free, total}.
  Future<Map<String, dynamic>> downloadStorage() => _invoke('downloadStorage');

  // Inline PDF viewer (Android PdfRenderer, PdfViewer.kt). One document is
  // open at a time natively; [pdfOpen] replaces any previous one and the
  // returned token must be passed to render/close so a stale screen cannot
  // touch a newer document.
  /// Opens a PDF by content/file URI or plain path.
  /// Returns {ok, token, pageCount, sizes: [[widthPt, heightPt]..]} or
  /// {ok:false, reason: not_found|permission|password|too_large|invalid}.
  Future<Map<String, dynamic>> pdfOpen(String uri, {String? password}) =>
      _invoke('pdfOpen', {'uri': uri, 'password': ?password});

  /// Renders one 0-based [page] at [width] px wide.
  /// Returns {ok, bytes (JPEG), width, height, page} or {ok:false, reason}.
  Future<Map<String, dynamic>> pdfRenderPage({
    required int token,
    required int page,
    required int width,
  }) =>
      _invoke('pdfRenderPage', {'token': token, 'page': page, 'width': width});

  /// Searches the open document (Android 15+). Returns
  /// {ok, matches: [{page, bounds}], truncated} or
  /// {ok:false, reason: stale|unsupported|search_failed}.
  Future<Map<String, dynamic>> pdfSearch({
    required int token,
    required String query,
  }) => _invoke('pdfSearch', {'token': token, 'query': query});

  /// Plain text of one page for selection/copy (Android 15+).
  Future<Map<String, dynamic>> pdfPageText({
    required int token,
    required int page,
  }) => _invoke('pdfPageText', {'token': token, 'page': page});

  /// Web + internal links of one page (Android 15+).
  Future<Map<String, dynamic>> pdfPageLinks({
    required int token,
    required int page,
  }) => _invoke('pdfPageLinks', {'token': token, 'page': page});

  /// Applies annotations and writes a copy to [destUri] (Android 15+).
  /// [payload] comes from `pdfAnnotationPayload` in pdf_tools.dart.
  Future<Map<String, dynamic>> pdfSaveAnnotated({
    required int token,
    required String destUri,
    required Map<String, dynamic> payload,
  }) => _invoke('pdfSaveAnnotated', {
    'token': token,
    'destUri': destUri,
    ...payload,
  });

  /// Closes the document opened with [token] (no-op if it was replaced).
  Future<Map<String, dynamic>> pdfClose(int token) =>
      _invoke('pdfClose', {'token': token});

  /// Passphrase-encrypted export. Returns {ok, text} with the encrypted file text.
  Future<Map<String, dynamic>> vaultExport(String text, String passphrase) =>
      _invoke('vaultExport', {'text': text, 'passphrase': passphrase});

  /// Decrypts an export file. Returns {ok, text} with the CSV text.
  Future<Map<String, dynamic>> vaultImport(String blob, String passphrase) =>
      _invoke('vaultImport', {'blob': blob, 'passphrase': passphrase});

  // Oxide Sync (sync): BIP-39 24 words; recovery phrase kept in Keystore-encrypted storage.
  Future<Map<String, dynamic>> syncCreateChain() => _invoke('syncCreateChain');
  Future<Map<String, dynamic>> syncJoinChain(String phrase) =>
      _invoke('syncJoinChain', {'phrase': phrase});
  Future<Map<String, dynamic>> syncStatus() => _invoke('syncStatus');
  Future<Map<String, dynamic>> syncLeave() => _invoke('syncLeave');

  // Downloads (downloads): native segmented downloader.
  /// [vtApiKey] is non-null only when the opt-in VirusTotal quarantine
  /// applies (enabled, key set, never Tor — see vtShouldCheck). Native
  /// holds the finished file in staging, hash-checks it, and only then
  /// exports it to the save folder. The key is kept in job memory only
  /// and cleared after the check; it is never persisted or logged.
  Future<Map<String, dynamic>> downloadEnqueue({
    required String url,
    required String fileName,
    required bool wifiOnly,
    required bool stripExif,
    required bool parallel,
    String? destUri,
    bool destIsTree = false,
    bool viaTor = false,
    String? vtApiKey,
    String? profileId,
  }) => _invoke('downloadEnqueue', {
    'url': url,
    'fileName': fileName,
    'wifiOnly': wifiOnly,
    'stripExif': stripExif,
    'parallel': parallel,
    'destUri': destUri,
    'destIsTree': destIsTree,
    'viaTor': viaTor,
    'vtApiKey': vtApiKey,
    'profileId': profileId ?? Profiles.cachedActiveId,
  });

  /// User consented to save a quarantined (unknown/suspicious/unverified)
  /// download: native exports the held staging file to the save folder.
  Future<Map<String, dynamic>> downloadQuarantineRelease(int id) =>
      _invoke('downloadQuarantineRelease', {'id': id});

  /// User refused a quarantined download: native deletes the held file.
  Future<Map<String, dynamic>> downloadQuarantineDiscard(int id) =>
      _invoke('downloadQuarantineDiscard', {'id': id});
  Future<Map<String, dynamic>> downloadStatus() =>
      _invoke('downloadStatus', {'profileId': Profiles.cachedActiveId});
  Future<Map<String, dynamic>> downloadPause(int id) =>
      _invoke('downloadPause', {'id': id});
  Future<Map<String, dynamic>> downloadResume(int id) =>
      _invoke('downloadResume', {'id': id});
  Future<Map<String, dynamic>> downloadCancel(int id) =>
      _invoke('downloadCancel', {'id': id});

  /// Dart has copied a finished download job into its library (or
  /// dismissed a failed one), so native may evict the job at once instead
  /// of waiting for its time/cap heuristics. Degrades to ok:false like
  /// every other call when native does not know the method yet.
  Future<Map<String, dynamic>> downloadAck(int id) =>
      _invoke('downloadAck', {'id': id});

  /// mode: 'tree' (folder) or 'create' (single file, uses suggestedName).
  // BIP-39 (native Bip39.kt, 2048-word official English list)
  Future<Map<String, dynamic>> bip39Generate() => _invoke('bip39Generate');
  Future<Map<String, dynamic>> bip39Validate(List<String> words) =>
      _invoke('bip39Validate', {'words': words});

  Future<Map<String, dynamic>> pickDestination(
    String mode, {
    String? suggestedName,
    String? mimeType,
  }) => _invoke('pickDestination', {
    'mode': mode,
    'suggestedName': suggestedName,
    'mimeType': mimeType,
  });

  /// Reads a small user-picked document (max 5 MB) as UTF-8 text. Used by bookmark import.
  Future<Map<String, dynamic>> readTextFromUri(String uri) =>
      _invoke('readTextFromUri', {'uri': uri});

  /// Writes UTF-8 text to a document uri from pickDestination (bookmark export).
  Future<Map<String, dynamic>> writeTextToUri(String uri, String text) =>
      _invoke('writeTextToUri', {'uri': uri, 'text': text});

  // ---- Reader TTS (Android TextToSpeech, native ReaderTts.kt) ----
  // The speech engine is the phone's own; some engines synthesise in the
  // cloud, which Oxide cannot control — the Reader UI says so.
  Future<Map<String, dynamic>> ttsSpeak(
    List<String> chunks,
    double rate, {
    String? voiceName,
  }) => _invoke('ttsSpeak', {
    'chunks': chunks,
    'rate': rate,
    'voiceName': voiceName,
  });
  Future<Map<String, dynamic>> ttsPause() => _invoke('ttsPause');
  Future<Map<String, dynamic>> ttsResume() => _invoke('ttsResume');
  Future<Map<String, dynamic>> ttsStop() => _invoke('ttsStop');
  Future<Map<String, dynamic>> ttsSetRate(double rate) =>
      _invoke('ttsSetRate', {'rate': rate});

  /// Installed TTS voices: {ok, voices: [{name, locale, network, quality}]}.
  /// Listing initialises the phone's speech engine; nothing is spoken.
  Future<Map<String, dynamic>> ttsVoices() => _invoke('ttsVoices');

  // ---- Home wallpaper: picked image copied app-private ----
  Future<Map<String, dynamic>> setHomeWallpaper(String uri) =>
      _invoke('setHomeWallpaper', {'uri': uri});
  Future<Map<String, dynamic>> clearHomeWallpaper() =>
      _invoke('clearHomeWallpaper');

  /// Native methods whose success reply is legitimately null (they return no value).
  /// Every other method must reply with a map carrying `ok`; anything else is a failure,
  /// never a fabricated success (callers gate destructive actions on `ok == true`).
  static const Set<String> _nullReplyOk = {'moveToBackground', 'logFlutter'};

  Future<Map<String, dynamic>> _invoke(
    String method, [
    Map<String, dynamic>? args,
  ]) async {
    try {
      final res = await _method.invokeMethod<dynamic>(method, args);
      if (res == null && _nullReplyOk.contains(method)) return {'ok': true};
      if (res is Map) {
        final map = _asMap(res);
        if (map.containsKey('ok')) return map;
        // A map without `ok` (for example vaultAvailable's {available}) keeps its fields,
        // but is not reported as success.
        return {...map, 'ok': false, 'reason': 'bad_reply', 'method': method};
      }
      return {
        'ok': false,
        'reason': 'bad_reply',
        'method': method,
        'value': res,
      };
    } on MissingPluginException {
      return {'ok': false, 'reason': 'missing_plugin', 'method': method};
    } on PlatformException catch (e) {
      return {
        'ok': false,
        'reason': 'platform_error',
        'code': e.code,
        'message': e.message,
      };
    } catch (e) {
      return {'ok': false, 'reason': 'error', 'message': '$e'};
    }
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map) return value.map((k, v) => MapEntry('$k', v));
    return {'value': value};
  }
}
