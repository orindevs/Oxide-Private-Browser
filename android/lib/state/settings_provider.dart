import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/settings_json.dart';
import '../models/settings_model.dart';
import '../services/backup_service.dart';
import '../services/burn_delay.dart';
import '../services/boot_log.dart'; // BOOT_DEBUG (temporary)
import '../services/container_rules.dart';
import '../services/identity_shield.dart';
import '../services/local_store_crypto.dart';
import '../services/login_capture.dart';
import '../services/platform_service.dart';
import '../services/profiles.dart';
import '../services/site_boosts.dart';
import '../services/site_policy.dart';
import '../services/sync_engine.dart';
import '../theme/oxide_motion.dart';

final settingsProvider = StateNotifierProvider<SettingsNotifier, SettingsState>(
  (ref) {
    return SettingsNotifier();
  },
);

/// False until the saved settings have been read (or the 3 s bound has passed). The first
/// screen waits for it, so a returning user never sees the onboarding screen built from default values.
final ValueNotifier<bool> settingsReady = ValueNotifier<bool>(false);

/// Base preferences key that holds the whole settings JSON. Each profile
/// stores it under its own namespace (the default profile uses this key
/// verbatim); the recovery screen resets the active profile's key.
const String kSettingsPrefsKey = 'settings_v1';

class SettingsNotifier extends StateNotifier<SettingsState> {
  SettingsNotifier() : super(const SettingsState()) {
    settingsReady.value = false;
    _load();
    unawaited(loadBurnDelay()); // The saved wipe delay, read once at start-up
    // Every state change is persisted as one JSON document.
    addListener(_persist, fireImmediately: false);
  }

  static String get _kJson =>
      Profiles.keyFor(kSettingsPrefsKey, profileId: Profiles.cachedActiveId);

  /// Time of the last local change. Sync keeps the newer side as a whole.
  static String get _kChangedAt => Profiles.keyFor(
    'settings_changed_at',
    profileId: Profiles.cachedActiveId,
  );

  /// True only while another device's settings are being applied, so they do not count as local edits.
  bool _applyingRemote = false;

  /// True while the saved settings are being loaded. Load assignments
  /// must not persist or bump [_kChangedAt]: merely launching the app is not
  /// a settings change, and bumping the timestamp breaks sync
  /// last-writer-wins in both directions.
  bool _loading = true;

  /// True when the saved settings could not be read. While set,
  /// nothing is persisted: the in-memory defaults must never overwrite
  /// the stored settings. Cleared by a successful (re)load.
  bool _loadFailed = false;
  int _loadRetries = 0;

  /// Tail of the serialised write queue: settings writes land in the order
  /// the changes happened, so a slow earlier write can never overwrite a
  /// newer document or timestamp. Never completes with an error.
  Future<void> _writeTail = Future<void>.value();

  Future<void> _enqueueWrite(Future<void> Function(SharedPreferences p) write) {
    final result = _writeTail.then((_) async {
      try {
        await write(await SharedPreferences.getInstance());
      } catch (_) {}
    });
    _writeTail = result;
    return result;
  }

  /// Stored form of the settings document: a Keystore envelope
  /// (phase-1 encrypted local store), or legacy plaintext only while
  /// the key has never been migrated and encryption is unavailable.
  /// Null refuses the write: once settings are encrypted, a failed
  /// encryption must never downgrade them to plaintext or bump the
  /// sync timestamp for a document that did not land.
  static Future<String?> _encodeForStore(
    SharedPreferences p,
    String jsonKey,
    String encoded,
  ) async {
    final envelope = await LocalStoreCrypto.encryptVerified(jsonKey, encoded);
    if (envelope != null) return envelope;
    String? current;
    try {
      current = p.getString(jsonKey);
    } catch (_) {
      current = null;
    }
    final wasEncrypted =
        LocalStoreCrypto.isEnvelope(current) ||
        await LocalStoreCrypto.isMigrated(p, jsonKey);
    return wasEncrypted ? null : encoded;
  }

  static Future<bool> _writeDocument(
    SharedPreferences p,
    String jsonKey,
    String encoded,
  ) async {
    final stored = await _encodeForStore(p, jsonKey, encoded);
    if (stored == null) return false;
    if (!await p.setString(jsonKey, stored)) return false;
    if (LocalStoreCrypto.isEnvelope(stored)) {
      await p.setBool(LocalStoreCrypto.markerKey(jsonKey), true);
    }
    return true;
  }

  void _persist(SettingsState s) {
    if (_loading || _loadFailed) return;
    final bump = !_applyingRemote;
    final now = DateTime.now().millisecondsSinceEpoch;
    final encoded = jsonEncode(s.toJson());
    // Capture the profile's keys now: a switch before the queued write
    // runs must not redirect this document into the other profile.
    final jsonKey = _kJson;
    final changedKey = _kChangedAt;
    unawaited(
      _enqueueWrite((p) async {
        if (await _writeDocument(p, jsonKey, encoded) && bump) {
          await p.setInt(changedKey, now);
        }
      }),
    );
  }

  /// Waits for every queued settings write (profile switch flush).
  Future<void> flushWrites() => _writeTail;

  int _loadGeneration = 0;

  /// Reloads settings for the newly active profile. A profile with no
  /// saved settings yet is seeded from [seedIfAbsent] (the outgoing
  /// profile's settings, so appearance, containers and bridges carry
  /// over once, then diverge). Onboarding never re-runs for a switch.
  Future<void> reloadForProfile({SettingsState? seedIfAbsent}) async {
    await _writeTail;
    _loading = true;
    await _load(seedIfAbsent: seedIfAbsent, isReload: true);
  }

  /// Timestamp of the last local change (0 when never changed).
  /// Waits for queued writes first, so a just-made change is never read stale.
  Future<int> localChangedAt() async {
    final key = _kChangedAt;
    await _writeTail;
    return (await SharedPreferences.getInstance()).getInt(key) ?? 0;
  }

  /// Applies settings from another device. Defence in depth
  /// only [SyncTypes.settingsAllowed] keys are taken,
  /// sanitised to the types/ranges the receiver applies, whatever the
  /// caller passed — a future caller cannot apply a non-allowlisted key
  /// (search/filter addresses, Burn on Exit, login options…) by handing
  /// this method a raw peer map. [remoteAt] becomes the local change
  /// time, so the same change is not applied twice.
  Future<void> applySynced(Map<String, dynamic> remote, int remoteAt) =>
      _applySettingsMap(SyncEngine.sanitiseSettings(remote), remoteAt);

  /// Rolls back a sync settings apply: restores the allowlisted
  /// keys from the pre-sync local [snapshot] and the pre-sync change
  /// time. This is the dedicated restore path [applySynced]'s allowlist
  /// filter requires — rollback must not go through the peer-input path,
  /// and it must not revert non-allowlisted keys the user may have
  /// changed locally while the sync round ran.
  Future<void> restoreSyncedSettings(
    Map<String, dynamic> snapshot,
    int snapshotAt,
  ) async {
    final restore = <String, dynamic>{
      for (final key in SyncTypes.settingsAllowed)
        if (snapshot.containsKey(key)) key: snapshot[key],
    };
    await _applySettingsMap(restore, snapshotAt);
  }

  Future<void> _applySettingsMap(
    Map<String, dynamic> values,
    int changedAt,
  ) async {
    final cur = state.toJson();
    cur.addAll(values);
    _applyingRemote = true;
    try {
      state = settingsStateFromJson(cur, state);
    } finally {
      _applyingRemote = false;
    }
    // Through the same write queue, after the applied document above, so an
    // earlier queued local write cannot land afterwards and resurrect its
    // own timestamp over the remote one.
    final changedKey = _kChangedAt;
    await _enqueueWrite((p) => p.setInt(changedKey, changedAt));
  }

  /// Applies settings from an encrypted local backup. Only
  /// [BackupService.settingsAllowed] keys, sanitised, whatever the
  /// caller passed — a backup file cannot set fetch addresses, Tor
  /// bridges, download folder or login options on this device.
  /// Counts as a local change (new timestamp) for sync purposes.
  Future<void> applyBackupSettings(Map<String, dynamic> backup) =>
      _applySettingsMap(
        BackupService.sanitiseSettings(backup),
        DateTime.now().millisecondsSinceEpoch,
      );

  /// Rollback for a failed backup restore: restores the allowlisted
  /// keys from the pre-restore snapshot and its change time.
  Future<void> restoreBackupSettings(
    Map<String, dynamic> snapshot,
    int snapshotAt,
  ) async {
    final restore = <String, dynamic>{
      for (final key in BackupService.settingsAllowed)
        if (snapshot.containsKey(key)) key: snapshot[key],
    };
    await _applySettingsMap(restore, snapshotAt);
  }

  /// Logs a load problem to the native log, without the payload and without throwing.
  void _logLoadProblem(String what) {
    try {
      unawaited(
        PlatformService.instance
            .logFlutter('[settings] $what; defaults kept')
            .catchError((Object _) => <String, dynamic>{}),
      );
    } catch (_) {
      // Logging must never raise a second error during startup.
    }
  }

  // Onboarding is global: switching profile never re-runs it.
  static const _kOnboarding = 'has_completed_onboarding';
  static String get _kDefaultEngine =>
      Profiles.keyFor('default_engine', profileId: Profiles.cachedActiveId);
  static String get _kBurnOnExit =>
      Profiles.keyFor('burn_on_exit', profileId: Profiles.cachedActiveId);
  static String get _kShieldLevel =>
      Profiles.keyFor('shield_level', profileId: Profiles.cachedActiveId);

  Future<void> _load({
    SettingsState? seedIfAbsent,
    bool isReload = false,
  }) async {
    final generation = ++_loadGeneration;
    final jsonKey = _kJson;
    final engineKey = _kDefaultEngine;
    final burnKey = _kBurnOnExit;
    final shieldKey = _kShieldLevel;
    bootLog('settings load start', tag: 'settings'); // BOOT_DEBUG (temporary)
    var loaded = false;
    try {
      // 3 s bound: a stalled preferences read must not hold the first screen forever.
      final prefs = await SharedPreferences.getInstance().timeout(
        const Duration(seconds: 3),
      );
      if (generation != _loadGeneration) return;
      final storedJson = prefs.getString(jsonKey);
      // Phase-1 encrypted local store: an envelope decrypts here; a
      // legacy plaintext document is migrated below once it proves
      // decodable. An envelope that does not decrypt (or plaintext
      // under a migrated key) throws into the load-failed path, which
      // freezes persistence so defaults can never overwrite it.
      String? rawJson = storedJson;
      if (storedJson != null) {
        rawJson = await LocalStoreCrypto.decodeStored(
          prefs,
          jsonKey,
          storedJson,
        );
        if (rawJson == null) {
          throw StateError('settings_decrypt_failed');
        }
        if (generation != _loadGeneration) return;
      }
      // A reload starts from defaults, never from the outgoing
      // profile's values: absent fields must not leak across profiles.
      var next = isReload ? const SettingsState() : state;
      if (rawJson == null && seedIfAbsent != null) {
        next = seedIfAbsent.copyWith(hasCompletedOnboarding: true);
        final encoded = jsonEncode(next.toJson());
        unawaited(_enqueueWrite((p) => _writeDocument(p, jsonKey, encoded)));
      }
      if (rawJson != null) {
        // A damaged settings payload keeps the defaults, and the other saved prefs below still load.
        // Each field is read on its own: a wrong type or an unknown enum name falls back to that field's default.
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is Map<String, dynamic>) {
            next = settingsStateFromJson(decoded, next);
            if (storedJson != null &&
                !LocalStoreCrypto.isEnvelope(storedJson)) {
              // Verified migration of the legacy plaintext document.
              // Failure leaves it untouched; the next persist retries.
              unawaited(
                _enqueueWrite((p) => _writeDocument(p, jsonKey, rawJson!)),
              );
            } else if (storedJson != null) {
              unawaited(
                prefs.setBool(LocalStoreCrypto.markerKey(jsonKey), true),
              );
            }
          } else {
            _logLoadProblem('settings payload is not an object');
          }
        } catch (e) {
          _logLoadProblem(
            'settings payload could not be read: ${e.runtimeType}',
          );
        }
      }
      // A legacy key fills a field only when the JSON payload did not set it. A synced value
      // (or any value in the JSON payload) is never overwritten by an older separate key.
      final jsonSaysDone =
          rawJson != null && _jsonHas(rawJson, 'hasCompletedOnboarding');
      final jsonSaysEngine =
          rawJson != null && _jsonHas(rawJson, 'defaultEngine');
      final jsonSaysBurn = rawJson != null && _jsonHas(rawJson, 'burnOnExit');
      final jsonSaysShield =
          rawJson != null && _jsonHas(rawJson, 'shieldLevel');
      final done = jsonSaysDone
          ? next.hasCompletedOnboarding
          : ((prefs.getBool(_kOnboarding) ?? false) ||
                (seedIfAbsent?.hasCompletedOnboarding ?? false));
      final engineName = jsonSaysEngine ? null : prefs.getString(engineKey);
      final burn = jsonSaysBurn ? null : prefs.getBool(burnKey);
      final shieldName = jsonSaysShield ? null : prefs.getString(shieldKey);

      SearchEngineId engine = next.defaultEngine;
      if (engineName != null) {
        engine = SearchEngineId.values.firstWhere(
          (e) => e.name == engineName,
          orElse: () => SearchEngineId.duckduckgo,
        );
      }
      ShieldLevel shield = next.shieldLevel;
      if (shieldName != null) {
        shield = ShieldLevel.values.firstWhere(
          (e) => e.name == shieldName,
          orElse: () => ShieldLevel.aggressive,
        );
      }

      if (generation != _loadGeneration) return;
      loaded = true;
      state = next.copyWith(
        textScale: clampPageTextScale(next.textScale),
        hasCompletedOnboarding: done,
        defaultEngine: engine,
        burnOnExit: burn ?? next.burnOnExit,
        shieldLevel: shield,
      );
    } catch (e) {
      // Keep defaults on screen but freeze persistence and retry the
      // read, so a transient failure cannot overwrite stored settings.
      if (generation == _loadGeneration) {
        _loadFailed = true;
        if (_loadRetries < 3) {
          _loadRetries++;
          unawaited(
            Future<void>.delayed(const Duration(seconds: 2), () {
              if (_loadFailed) return _load(isReload: isReload);
            }),
          );
        }
      }
      bootLog(
        'settings load failed: ${e.runtimeType}',
        tag: 'settings',
      ); // BOOT_DEBUG (temporary)
    } finally {
      if (loaded && generation == _loadGeneration) {
        _loadFailed = false;
        _loadRetries = 0;
      }
      if (generation == _loadGeneration) _loading = false;
      settingsReady.value = true;
      bootLog(
        'settings load end: ready',
        tag: 'settings',
      ); // BOOT_DEBUG (temporary)
    }
  }

  /// True when the saved JSON payload holds [key]. A payload that does not decode returns false.
  static bool _jsonHas(String rawJson, String key) {
    try {
      final decoded = jsonDecode(rawJson);
      return decoded is Map && decoded.containsKey(key);
    } catch (_) {
      return false;
    }
  }

  Future<void> completeOnboarding() async {
    state = state.copyWith(hasCompletedOnboarding: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kOnboarding, true);
    } catch (_) {}
  }

  void markNotificationPermissionAsked() =>
      state = state.copyWith(notificationPermissionAsked: true);

  /// Automatic Play update notifications on/off (About). Default on.
  /// Mirrored to native via setNativeConfig (daily check worker).
  void setUpdateReminderEnabled(bool v) =>
      state = state.copyWith(updateReminderEnabled: v);

  Future<void> resetOnboarding() async {
    state = state.copyWith(hasCompletedOnboarding: false);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kOnboarding, false);
    } catch (_) {}
  }

  Future<void> setDefaultEngine(SearchEngineId id) async {
    state = state.copyWith(defaultEngine: id);
    final key = _kDefaultEngine;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, id.name);
    } catch (_) {}
  }

  void setPrivateEngine(SearchEngineId id) =>
      state = state.copyWith(privateEngine: id);
  void setTorEngine(SearchEngineId id) => state = state.copyWith(torEngine: id);
  void setSearxngUrl(String template) =>
      state = state.copyWith(searxngUrl: template);
  void setShowSearchSuggestions(bool v) =>
      state = state.copyWith(showSearchSuggestions: v);
  void setShowLocalSuggestions(bool v) =>
      state = state.copyWith(showLocalSuggestions: v);
  void setShowTopSites(bool v) => state = state.copyWith(showTopSites: v);
  void setLiteMode(bool v) => state = state.copyWith(liteMode: v);
  void setBackgroundPlay(bool v) => state = state.copyWith(backgroundPlay: v);
  void setGoogleTranslateEnabled(bool v) =>
      state = state.copyWith(googleTranslateEnabled: v);
  void setTranslateTargetLanguage(String v) =>
      state = state.copyWith(translateTargetLanguage: v);
  void setDeAmpLinks(bool v) => state = state.copyWith(deAmpLinks: v);
  void setSearchBangsEnabled(bool v) =>
      state = state.copyWith(searchBangsEnabled: v);

  void setThemeMode(ThemeModeSetting v) => state = state.copyWith(themeMode: v);
  void setAppLanguage(AppLanguage v) => state = state.copyWith(appLanguage: v);
  void setAccentColor(AccentColorSetting v) =>
      state = state.copyWith(accentColor: v);

  /// Custom accent hue pick: stores the colour and selects it.
  void setCustomAccentHex(String hex) => state = state.copyWith(
    accentColor: AccentColorSetting.custom,
    customAccentHex: hex,
  );
  void setAddressBarPosition(AddressBarPosition v) =>
      state = state.copyWith(addressBarPosition: v);
  void setDockMode(DockMode v) => state = state.copyWith(dockMode: v);

  /// Bottom bar look: floating pill or docked full-width bar. Saved with the other settings.
  void setDockStyle(DockStyle v) => state = state.copyWith(dockStyle: v);

  /// Optional extra bottom-bar button (none/bookmark/share/downloads/reader).
  void setToolbarShortcut(ToolbarShortcut v) =>
      state = state.copyWith(toolbarShortcut: v);
  void setShowSpeedDialOnHome(bool v) =>
      state = state.copyWith(showSpeedDialOnHome: v);
  void setShowJumpBackIn(bool v) => state = state.copyWith(showJumpBackIn: v);
  void setShowHomeButton(bool v) => state = state.copyWith(showHomeButton: v);
  void setTorSecurityLevel(TorSecurityLevel v) => state = state.copyWith(
    torSecurityLevel: v,
    antiFingerprinting: true,
    httpsMode: v == TorSecurityLevel.standard
        ? state.httpsMode
        : HttpsMode.strict,
    shieldLevel: v == TorSecurityLevel.safest
        ? ShieldLevel.aggressive
        : state.shieldLevel,
  );
  void setShowShieldStatsOnHome(bool v) =>
      state = state.copyWith(showShieldStatsOnHome: v);
  void setAnimationSpeed(AnimationSpeed v) =>
      state = state.copyWith(animationSpeed: v);
  void setGlassStyle(GlassStyle v) => state = state.copyWith(glassStyle: v);
  void setCustomSearch({required String name, required String url}) =>
      state = state.copyWith(
        customSearchName: name.trim(),
        customSearchUrl: url.trim(),
      );
  void setCustomFilterUrls(String v) =>
      state = state.copyWith(customFilterUrls: v);
  void setRegionalFilterLists(String v) =>
      state = state.copyWith(regionalFilterLists: v);
  void setCustomRules(String v) => state = state.copyWith(customRules: v);
  // Location & Sensor Privacy.
  /// Location Permission Mode. The Site settings Location row shows the same value, so the two always agree.
  void setLocationMode(LocationMode v) => state = state.copyWith(
    locationMode: v,
    siteLocation: SitePolicySnapshot.siteLocationForMode(v),
  );

  /// Sets the spoofed position in one step. Values are clamped to valid ranges (latitude ±90, longitude ±180).
  void setMockLocation({
    required String place,
    required double latitude,
    required double longitude,
    required String timezone,
  }) {
    state = state.copyWith(
      mockPlace: place,
      mockLatitude: latitude.clamp(-90.0, 90.0).toDouble(),
      mockLongitude: longitude.clamp(-180.0, 180.0).toDouble(),
      mockTimezone: timezone,
    );
  }

  void setMockJitterKm(double v) =>
      state = state.copyWith(mockJitterKm: v.clamp(0.0, 5.0).toDouble());
  void setMockTimezoneMatch(bool v) =>
      state = state.copyWith(mockTimezoneMatch: v);
  void setBlockMotionSensors(bool v) =>
      state = state.copyWith(blockMotionSensors: v);
  void setSiteOverridesJson(String v) =>
      state = state.copyWith(siteOverridesJson: v);

  /// Per-site Boosts (darken/widen/sticky/images/font/zapped elements).
  void setSiteBoost(String host, SiteBoost boost) => state = state.copyWith(
    siteBoostsJson: siteBoostSet(state.siteBoostsJson, host, boost),
  );

  /// Zapper result: hide [selector] on [host] from now on.
  void addBoostHiddenSelector(String host, String selector) =>
      state = state.copyWith(
        siteBoostsJson: siteBoostAddHidden(
          state.siteBoostsJson,
          host,
          selector,
        ),
      );

  void removeBoostHiddenSelector(String host, String selector) =>
      state = state.copyWith(
        siteBoostsJson: siteBoostRemoveHidden(
          state.siteBoostsJson,
          host,
          selector,
        ),
      );

  /// Shield toggle: auto-reject cookie-consent banners (local rules).
  void setCookieAutoReject(bool v) =>
      state = state.copyWith(cookieAutoReject: v);

  /// Customise toolbar & menu layout (order + hidden ids, one JSON doc).
  void setCustomiseLayoutJson(String v) =>
      state = state.copyWith(customiseLayoutJson: v);

  void setTabLayout(TabLayout v) => state = state.copyWith(tabLayout: v);
  void setNewTabOpens(NewTabOpens v) => state = state.copyWith(newTabOpens: v);
  void setSwipeDownOpensTabGrid(bool v) =>
      state = state.copyWith(swipeDownOpensTabGrid: v);
  void setEdgeSwipeNavigation(bool v) =>
      state = state.copyWith(edgeSwipeNavigation: v);
  void setOpenLinksInBackground(bool v) =>
      state = state.copyWith(openLinksInBackground: v);
  void setAutoCloseTabs(AutoCloseTabs v) =>
      state = state.copyWith(autoCloseTabs: v);
  void setInactiveTabsAfter(InactiveTabsAfter v) =>
      state = state.copyWith(inactiveTabsAfter: v);
  void setSleepTabsAfter(SleepTabsAfter v) =>
      state = state.copyWith(sleepTabsAfter: v);
  void setEncryptedDns(bool v) => state = state.copyWith(encryptedDns: v);
  void setStrictDns(bool v) => state = state.copyWith(strictDns: v);

  /// Sets or clears one container name. An empty name clears the slot.
  /// Saves one container's name, colour and icon together.
  void saveContainer(
    int slot, {
    required String name,
    required String colorKey,
    required String iconKey,
  }) {
    if (slot < 0 || slot >= kContainerSlots) return;
    final names = [...state.containerNames];
    final colors = [...state.containerColors];
    final icons = [...state.containerIcons];
    names[slot] = cleanContainerName(name);
    colors[slot] = colorKey;
    icons[slot] = iconKey;
    state = state.copyWith(
      containerNames: names,
      containerColors: colors,
      containerIcons: icons,
    );
  }

  /// Replaces the auto-assign hosts of one container. Other containers keep theirs.
  void setContainerDomains(int slot, List<String> hosts) {
    if (slot < 0 || slot >= kContainerSlots) return;
    final rules = ContainerRules.parse(state.containerDomainsJson);
    if (hosts.isEmpty) {
      rules.remove(slot);
    } else {
      rules[slot] = hosts;
    }
    state = state.copyWith(containerDomainsJson: ContainerRules.encode(rules));
  }

  /// Empties one slot: name, colour and icon go back to the defaults, and its auto-assign hosts are removed.
  void clearContainerSlot(int slot) {
    if (slot < 0 || slot >= kContainerSlots) return;
    final names = [...state.containerNames]..[slot] = '';
    final colors = [...state.containerColors]
      ..[slot] = kDefaultContainerColors[slot];
    final icons = [...state.containerIcons]
      ..[slot] = kDefaultContainerIcons[slot];
    final rules = ContainerRules.parse(state.containerDomainsJson)
      ..remove(slot);
    state = state.copyWith(
      containerNames: names,
      containerColors: colors,
      containerIcons: icons,
      containerDomainsJson: ContainerRules.encode(rules),
    );
  }

  void setContainerName(int slot, String name) {
    if (slot < 0 || slot >= kContainerSlots) return;
    final names = [...state.containerNames];
    names[slot] = cleanContainerName(name);
    state = state.copyWith(containerNames: names);
  }

  void setEncryptedDnsProvider(EncryptedDnsProvider v) =>
      state = state.copyWith(encryptedDnsProvider: v);

  /// Stores only a validated custom DoH address; invalid input is ignored.
  void setCustomDnsUrl(String v) {
    final valid = validateCustomDnsUrl(v);
    if (valid != null) state = state.copyWith(customDnsUrl: valid);
  }

  void setSwipeToSwitchTabs(bool v) =>
      state = state.copyWith(swipeToSwitchTabs: v);
  void setPullToRefresh(bool v) => state = state.copyWith(pullToRefresh: v);
  void setCleanShareQr(bool v) => state = state.copyWith(cleanShareQr: v);
  void setPasswordSaveMode(String v) =>
      state = state.copyWith(passwordSaveMode: v);
  void setAutoSignIn(bool v) => state = state.copyWith(autoSignIn: v);
  void setPasswordProvider(String v) =>
      state = state.copyWith(passwordProvider: v);
  void setBitwardenServer(String v) =>
      state = state.copyWith(bitwardenServer: v.trim());
  void setBitwardenEmail(String v) =>
      state = state.copyWith(bitwardenEmail: v.trim());

  /// Biometric Tab Lock. Turning it on is checked by the caller (biometricTabLockAvailable).
  void setLockPrivateTabs(bool v) => state = state.copyWith(lockPrivateTabs: v);

  /// Block Local Network Access. Native applies it to the Gecko runtime (browser_shell).
  void setBlockLocalNetworkAccess(bool v) =>
      state = state.copyWith(blockLocalNetworkAccess: v);

  /// Disk Cache for Standard Tabs. Native applies it to Gecko and clears
  /// the saved disk cache when turned off (browser_shell).
  void setStandardDiskCache(bool v) =>
      state = state.copyWith(standardDiskCache: v);

  /// Auto-Shred list. Duplicates are ignored.
  void addAutoShredDomain(String domain) {
    if (domain.isEmpty || state.autoShredDomains.contains(domain)) return;
    state = state.copyWith(
      autoShredDomains: [...state.autoShredDomains, domain],
    );
  }

  void removeAutoShredDomain(String domain) => state = state.copyWith(
    autoShredDomains: state.autoShredDomains.where((d) => d != domain).toList(),
  );

  /// Adds a site to the Never Saved list. Duplicates are
  /// ignored, including the www./apex pair: matching already covers both
  /// (LoginCapture.isNeverSaved), so storing both is list clutter that
  /// can disagree. The stored form is the canonical host (lower case, no
  /// trailing dot, www. kept as entered).
  void addNeverSaveSite(String site) {
    final host = LoginCapture.siteFromInput(site);
    if (host == null) return;
    String bare(String h) => h.startsWith('www.') ? h.substring(4) : h;
    final already = state.neverSaveSites.any((s) {
      final existing = LoginCapture.siteFromInput(s);
      return existing != null && bare(existing) == bare(host);
    });
    if (already) return;
    state = state.copyWith(neverSaveSites: [...state.neverSaveSites, host]);
  }

  void removeNeverSaveSite(String site) => state = state.copyWith(
    neverSaveSites: state.neverSaveSites.where((s) => s != site).toList(),
  );
  void setExternalLinkBehavior(ExternalLinkBehavior v) =>
      state = state.copyWith(externalLinkBehavior: v);
  void setBlockAppDeepLinkHijacking(bool v) =>
      state = state.copyWith(blockAppDeepLinkHijacking: v);

  Future<void> setShieldLevel(ShieldLevel v) async {
    state = state.copyWith(shieldLevel: v);
    final key = _kShieldLevel;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, v.name);
    } catch (_) {}
  }

  void toggleFilterEasyList(bool v) =>
      state = state.copyWith(filterEasyList: v);
  void toggleFilterEasyPrivacy(bool v) =>
      state = state.copyWith(filterEasyPrivacy: v);
  void toggleFilterUboBadware(bool v) =>
      state = state.copyWith(filterUboBadware: v);
  void toggleFilterFanboyAnnoyance(bool v) =>
      state = state.copyWith(filterFanboyAnnoyance: v);
  void toggleFilterPeterLowe(bool v) =>
      state = state.copyWith(filterPeterLowe: v);
  void toggleFilterPhishingDatabase(bool v) =>
      state = state.copyWith(filterPhishingDatabase: v);

  /// Turns one core list (uBlock Origin / Brave) on or off by catalog id.
  void toggleCoreFilterList(String id, bool on) {
    final ids = state.coreFilterLists
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (on) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    state = state.copyWith(coreFilterLists: ids.join(','));
  }

  void setFilterAutoUpdate(bool v) =>
      state = state.copyWith(filterAutoUpdate: v);
  void setShieldStandDownWithUblock(bool v) =>
      state = state.copyWith(shieldStandDownWithUblock: v);
  void setVirusTotalEnabled(bool v) =>
      state = state.copyWith(virusTotalEnabled: v);
  void setVirusTotalApiKey(String v) =>
      state = state.copyWith(virusTotalApiKey: v.trim());
  void setCookieBlocking(CookieBlocking v) =>
      state = state.copyWith(cookieBlocking: v);
  void setStripTrackingParams(bool v) =>
      state = state.copyWith(stripTrackingParams: v);
  void setBlockCnameCloaking(bool v) =>
      state = state.copyWith(blockCnameCloaking: v);
  void setBlockBounceTracking(bool v) =>
      state = state.copyWith(blockBounceTracking: v);

  void setHttpsMode(HttpsMode v) => state = state.copyWith(httpsMode: v);
  void setTorActivation(TorActivation v) =>
      state = state.copyWith(torActivation: v);
  void setTorPrewarmOnLaunch(bool v) =>
      state = state.copyWith(torPrewarmOnLaunch: v);
  void setTorBridge(TorBridge v) => state = state.copyWith(torBridge: v);
  void setTorBridgeLines(String v) => state = state.copyWith(torBridgeLines: v);
  void setAutoRedirectOnion(bool v) =>
      state = state.copyWith(autoRedirectOnion: v);
  void setTorCircuitIdleTimeout(String v) =>
      state = state.copyWith(torCircuitIdleTimeout: v);
  void setWebrtcPolicy(String v) => state = state.copyWith(webrtcPolicy: v);
  void setBlockScreenshotsPrivate(bool v) =>
      state = state.copyWith(blockScreenshotsPrivate: v);
  void setGlobalPrivacyControl(bool v) =>
      state = state.copyWith(globalPrivacyControl: v);

  void setAntiFingerprinting(bool v) =>
      state = state.copyWith(antiFingerprinting: v);
  void setFingerprintStrict(bool v) =>
      state = state.copyWith(fingerprintStrict: v);

  /// Identity Shield preset. Balanced mocks the identifying device
  /// details; Maximum also mocks language, time and sensors. Picking
  /// Custom leaves every switch as it is. The fake-location choice is
  /// the user's own and is never changed by a preset.
  void setIdentityPreset(IdentityPreset preset) {
    switch (preset) {
      case IdentityPreset.balanced:
        state = state.copyWith(
          identityPreset: 'balanced',
          antiFingerprinting: true,
          fpCanvasNoise: true,
          fpWebglSpoof: true,
          fpAudioNoise: true,
          fpFontProtection: true,
          fpHardwareNormalize: true,
          fpTimezoneUtc: false,
          fingerprintStrict: false,
          fpDeviceModel: true,
          fpScreen: true,
          fpLanguage: false,
          fpBattery: true,
          fpHideExtensions: true,
          fpNavigator: true,
          fpMediaDevices: false,
          fpSpeechVoices: false,
          blockMotionSensors: false,
        );
      case IdentityPreset.maximum:
        state = state.copyWith(
          identityPreset: 'maximum',
          antiFingerprinting: true,
          fpCanvasNoise: true,
          fpWebglSpoof: true,
          fpAudioNoise: true,
          fpFontProtection: true,
          fpHardwareNormalize: true,
          fpTimezoneUtc: true,
          fingerprintStrict: true,
          fpDeviceModel: true,
          fpScreen: true,
          fpLanguage: true,
          fpBattery: true,
          fpHideExtensions: true,
          fpNavigator: true,
          fpMediaDevices: true,
          fpSpeechVoices: true,
          blockMotionSensors: true,
        );
      case IdentityPreset.custom:
        state = state.copyWith(identityPreset: 'custom');
    }
  }

  // Changing any individual switch makes the preset Custom.
  void setFpCanvasNoise(bool v) =>
      state = state.copyWith(fpCanvasNoise: v, identityPreset: 'custom');
  void setFpWebglSpoof(bool v) =>
      state = state.copyWith(fpWebglSpoof: v, identityPreset: 'custom');
  void setFpAudioNoise(bool v) =>
      state = state.copyWith(fpAudioNoise: v, identityPreset: 'custom');
  void setFpFontProtection(bool v) =>
      state = state.copyWith(fpFontProtection: v, identityPreset: 'custom');
  void setFpHardwareNormalize(bool v) =>
      state = state.copyWith(fpHardwareNormalize: v, identityPreset: 'custom');
  void setFpTimezoneUtc(bool v) =>
      state = state.copyWith(fpTimezoneUtc: v, identityPreset: 'custom');
  void setFpDeviceModel(bool v) =>
      state = state.copyWith(fpDeviceModel: v, identityPreset: 'custom');
  void setIdentityDevice(String id) =>
      state = state.copyWith(identityDeviceId: id);
  void setIdentityUaStyle(String v) =>
      state = state.copyWith(identityUaStyle: v, identityPreset: 'custom');
  void setFpScreen(bool v) =>
      state = state.copyWith(fpScreen: v, identityPreset: 'custom');
  void setIdentityScreen({
    required int width,
    required int height,
    required double dpr,
  }) => state = state.copyWith(
    identityScreenWidth: width.clamp(0, 4000),
    identityScreenHeight: height.clamp(0, 4000),
    identityScreenDpr: dpr.clamp(0.0, 5.0).toDouble(),
  );
  void setFpLanguage(bool v) =>
      state = state.copyWith(fpLanguage: v, identityPreset: 'custom');
  void setIdentityLanguage(String code) =>
      state = state.copyWith(identityLanguage: code);
  void setFpBattery(bool v) =>
      state = state.copyWith(fpBattery: v, identityPreset: 'custom');
  void setFpHideExtensions(bool v) =>
      state = state.copyWith(fpHideExtensions: v, identityPreset: 'custom');
  void setFpNavigator(bool v) =>
      state = state.copyWith(fpNavigator: v, identityPreset: 'custom');
  void setFpMediaDevices(bool v) =>
      state = state.copyWith(fpMediaDevices: v, identityPreset: 'custom');
  void setFpSpeechVoices(bool v) =>
      state = state.copyWith(fpSpeechVoices: v, identityPreset: 'custom');

  /// Standard history a Burn removes (Settings > Burn). Local only.
  void setBurnRange(BurnRange v) => state = state.copyWith(burnRange: v);

  void setDockCenterAction(DockCenterAction v) =>
      state = state.copyWith(dockCenterAction: v);

  Future<void> setBurnOnExit(bool v) async {
    state = state.copyWith(burnOnExit: v);
    final key = _kBurnOnExit;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, v);
    } catch (_) {}
  }

  /// Site settings > Location. Writes the global mode, because native enforces the global mode first.
  void setSiteLocation(String v) => state = state.copyWith(
    siteLocation: v,
    locationMode: SitePolicySnapshot.locationModeForSiteLabel(v),
  );
  void setSiteDesktopDefault(String v) =>
      state = state.copyWith(siteDesktopDefault: v);
  void setSiteCamera(String v) => state = state.copyWith(siteCamera: v);
  void setSiteMic(String v) => state = state.copyWith(siteMic: v);
  void setSiteNotifications(String v) =>
      state = state.copyWith(siteNotifications: v);
  void setSiteJavaScript(bool v) => state = state.copyWith(siteJavaScript: v);
  void setSitePopupsBlocked(bool v) =>
      state = state.copyWith(sitePopupsBlocked: v);
  void setSiteClipboardBlocked(bool v) =>
      state = state.copyWith(siteClipboardBlocked: v);
  void setSiteAutoplay(String v) => state = state.copyWith(siteAutoplay: v);
  void setSiteDrm(String v) => state = state.copyWith(siteDrm: v);
  void setSiteSensorsBlocked(bool v) =>
      state = state.copyWith(siteSensorsBlocked: v);

  void setExtDarkMode(bool v) => state = state.copyWith(extDarkMode: v);
  void setExtSponsorBlock(bool v) => state = state.copyWith(extSponsorBlock: v);
  void setExtCookieDismiss(bool v) =>
      state = state.copyWith(extCookieDismiss: v);
  void setExtBypassPaywalls(bool v) =>
      state = state.copyWith(extBypassPaywalls: v);
  void setRdapWhoisEnabled(bool v) =>
      state = state.copyWith(rdapWhoisEnabled: v);
  void setDevConsole(bool v) => state = state.copyWith(devConsole: v);
  void setDownloadLocation(String v) =>
      state = state.copyWith(downloadLocation: v);
  void setAskWhereToSave(bool v) => state = state.copyWith(askWhereToSave: v);
  void setStripExif(bool v) => state = state.copyWith(stripExif: v);
  void setWifiOnlyLargeDownloads(bool v) =>
      state = state.copyWith(wifiOnlyLargeDownloads: v);
  void setParallelDownloader(bool v) =>
      state = state.copyWith(parallelDownloader: v);
  void setDownloadViaTor(bool v) => state = state.copyWith(downloadViaTor: v);
  void setTextScale(double v) =>
      state = state.copyWith(textScale: clampPageTextScale(v));
  void setForceEnableZoom(bool v) => state = state.copyWith(forceEnableZoom: v);
  void setHighContrastFocus(bool v) =>
      state = state.copyWith(highContrastFocus: v);
  void setFontInflation(bool v) => state = state.copyWith(fontInflation: v);
  void setReduceMotion(bool v) {
    state = state.copyWith(reduceMotion: v);
    OxideMotion.apply(state.animationSpeed, reduceMotion: v);
  }

  void setPageScrollbars(bool v) => state = state.copyWith(pageScrollbars: v);
  void setShowReaderButton(bool v) =>
      state = state.copyWith(showReaderButton: v);
  void setSimplifiedTabList(bool v) =>
      state = state.copyWith(simplifiedTabList: v);
}
