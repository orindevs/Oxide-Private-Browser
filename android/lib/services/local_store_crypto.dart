// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_service.dart';

/// Phase-1 encrypted local store for history, bookmarks and settings.
///
/// Before this, those three JSON documents sat in SharedPreferences as
/// plaintext (the password vault and the sync phrase were already
/// Keystore-encrypted; encrypted backup is passphrase-based and
/// unchanged). Now the stored value is an opaque envelope produced
/// natively under an AES-256-GCM AndroidKeyStore secret key —
/// StrongBox where the device has one, otherwise the regular Keystore
/// (TEE where provided). The key never reaches Dart: this layer sends
/// the JSON it already holds in memory over the platform channel and
/// stores the returned `oxe1.…` envelope under the *same* preferences
/// key, so profiles, backup sections and clear paths keep their shape.
///
/// Migration / compatibility rules, in order of importance:
/// 1. A legacy plaintext value is read as before, then re-written as an
///    envelope and verified by decrypting it back before the plaintext
///    is replaced. If encryption is unavailable, the plaintext is left
///    exactly as it was and migration retries on a later launch/write —
///    crypto trouble must never lose the user's data.
/// 2. Once a key holds an envelope, plaintext is never written to it
///    again: if encryption fails, the write is refused and the old
///    envelope stays. A per-key marker (`oxe_migrated__<key>`) records
///    that migration happened, so a plaintext value appearing under a
///    migrated key (downgrade, tampering, an old build) is treated as
///    corrupt, not silently accepted. The marker is a tripwire, not a
///    proof: whoever can rewrite the prefs file can delete it too.
/// 3. An envelope that does not decrypt (tamper, key invalidated,
///    copied under the wrong key — the key name is GCM AAD) is corrupt
///    data: callers must not overwrite it, exactly like the existing
///    bad-JSON handling in DataStore/settings.
///
/// Scope (phase 2): history/bookmarks/settings plus reading list,
/// speed dials (standard + private), session/archived tabs, page
/// archives, tab groups, downloads, notes, userscripts, Spaces,
/// profiles list, favicon cache, RSS/media lists, tracker/network
/// insights, sent-tab inbox/queue and shield exceptions (plus `_bak`
/// copies where they exist). Still plaintext by design: tiny
/// preference scalars (engine/burn/shield/onboarding booleans, active
/// ids, reader theme), weather city/cache, home section order,
/// installed translation-pack names, and Gecko's own website storage
/// (cookies/site data — isolated per profile and wiped by Burn, not
/// encrypted; GeckoView offers no at-rest encryption for it). An inactive profile's settings migrate
/// when that profile is next opened; its history/bookmarks migrate at
/// start-up only for the active profile and likewise on switch. This
/// protects against offline extraction of app storage, not against
/// someone using the unlocked phone — that is what the biometric vault
/// and tab lock are for.
class LocalCryptoStatus {
  final bool available;
  final bool hardwareBacked;
  final bool strongBox;

  /// `strongbox`, `tee`, `software` or `unknown` (native-reported).
  final String securityLevel;

  const LocalCryptoStatus({
    required this.available,
    this.hardwareBacked = false,
    this.strongBox = false,
    this.securityLevel = 'unknown',
  });

  static const unavailable = LocalCryptoStatus(available: false);

  /// Honest one-line summary for Settings. Never claims hardware the
  /// native side did not report.
  String get summary {
    if (!available) {
      return 'Encryption is unavailable on this device right now, so '
          'your browsing data is stored as before. '
          'Oxide will try again on the next launch.';
    }
    if (strongBox) {
      return 'History, bookmarks, notes, tabs and settings are encrypted on this '
          'phone with a key in its secure element (StrongBox).';
    }
    if (hardwareBacked) {
      return 'History, bookmarks, notes, tabs and settings are encrypted on this '
          'phone with a hardware-backed key.';
    }
    return 'History, bookmarks, notes, tabs and settings are encrypted on this '
        'phone. This device does not offer a hardware-backed key.';
  }
}

/// The cipher seam. Production goes through the platform channel to
/// the native Keystore key; tests substitute a fake. Every method
/// returns null / unavailable on failure instead of throwing, so
/// callers apply the migration rules above.
abstract class LocalStoreCipher {
  Future<String?> encrypt(String keyName, String plaintext);
  Future<String?> decrypt(String keyName, String envelope);
  Future<LocalCryptoStatus> status();
}

class _PlatformCipher implements LocalStoreCipher {
  // No Dart-side timeout: the native handlers always reply (success or
  // a stable failure code), like vaultRead. A timer here would also
  // leak into fake-async widget tests on every settings persist.

  @override
  Future<String?> encrypt(String keyName, String plaintext) async {
    try {
      final r = await PlatformService.instance.localCryptoEncrypt(
        keyName,
        plaintext,
      );
      final text = r['text'];
      return r['ok'] == true &&
              text is String &&
              LocalStoreCrypto.isEnvelope(text)
          ? text
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> decrypt(String keyName, String envelope) async {
    try {
      final r = await PlatformService.instance.localCryptoDecrypt(
        keyName,
        envelope,
      );
      final text = r['text'];
      return r['ok'] == true && text is String ? text : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<LocalCryptoStatus> status() async {
    try {
      final r = await PlatformService.instance.localCryptoStatus();
      if (r['ok'] != true || r['available'] != true) {
        return LocalCryptoStatus.unavailable;
      }
      return LocalCryptoStatus(
        available: true,
        hardwareBacked: r['hardwareBacked'] == true,
        strongBox: r['strongBox'] == true,
        securityLevel: '${r['securityLevel'] ?? 'unknown'}',
      );
    } catch (_) {
      return LocalCryptoStatus.unavailable;
    }
  }
}

class LocalStoreCrypto {
  LocalStoreCrypto._();

  static LocalStoreCipher _cipher = _PlatformCipher();

  @visibleForTesting
  static set cipherForTest(LocalStoreCipher? cipher) =>
      _cipher = cipher ?? _PlatformCipher();

  static LocalStoreCipher get cipher => _cipher;

  static const String envelopePrefix = 'oxe1.';

  static bool isEnvelope(String? raw) =>
      raw != null && raw.startsWith(envelopePrefix);

  /// Base preferences keys protected by the encrypted store.
  static const Set<String> protectedBaseKeys = {
    'history_v1',
    'bookmarks_v1',
    'settings_v1',
    'reading_list_v1',
    'speed_dials_v1',
    'private_speed_dials_v1',
    'session_tabs_v1',
    'archived_tabs_v1',
    'page_archives_v1',
    'tab_groups_v1',
    'downloads_library_v1',
    'downloads_live_v1',
    'site_shield_off_v1',
    'notes_v1',
    'userscripts_v1',
    'spaces_v1',
    'profiles_v1',
    'favicon_cache_v1',
    'rss_feeds_v1',
    'media_playlist_v1',
    'tracker_report_v1',
    'network_insights_v1',
    'sent_tabs_inbox_v1',
    'sent_tabs_pending_v1',
    'sent_tabs_seen_v1',
  };

  /// True when [key] (possibly profile-prefixed, possibly a `_bak`
  /// copy) is one of the phase-1 protected keys.
  static bool isProtectedKey(String key) {
    var base = key;
    if (base.endsWith('_bak')) base = base.substring(0, base.length - 4);
    final sep = base.indexOf('__');
    if (base.startsWith('profile_') && sep > 0) {
      base = base.substring(sep + 2);
    }
    return protectedBaseKeys.contains(base);
  }

  /// Marker recording that [key] has been migrated to an envelope.
  /// Profiles.delete removes these alongside the namespace keys.
  static String markerKey(String key) => 'oxe_migrated__$key';

  static Future<bool> isMigrated(SharedPreferences prefs, String key) async {
    try {
      return prefs.getBool(markerKey(key)) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Decrypts a stored value for [key].
  ///
  /// Returns the plaintext JSON, or null when the value is an envelope
  /// that does not decrypt, or plaintext under an already-migrated key
  /// (downgrade/tamper tripwire). A legacy plaintext value under an
  /// unmigrated key is returned as-is; migrating it is the caller's
  /// job (see [encryptVerified] / DataStore.migrateProtectedStores).
  static Future<String?> decodeStored(
    SharedPreferences prefs,
    String key,
    String raw,
  ) async {
    if (isEnvelope(raw)) return _cipher.decrypt(key, raw);
    if (await isMigrated(prefs, key)) return null;
    return raw;
  }

  /// Encrypts [plaintext] for [key] and verifies the envelope by
  /// decrypting it back and comparing, so a broken channel/key can
  /// never replace good plaintext with unreadable ciphertext.
  /// Null when encryption is unavailable or verification fails.
  static Future<String?> encryptVerified(String key, String plaintext) async {
    final envelope = await _cipher.encrypt(key, plaintext);
    if (envelope == null) return null;
    final back = await _cipher.decrypt(key, envelope);
    return back == plaintext ? envelope : null;
  }

  static Future<LocalCryptoStatus> status() => _cipher.status();

  /// Reads [key] as plaintext, decrypting an envelope. Legacy
  /// plaintext under an unmigrated key is returned as-is (the next
  /// write or launch migration encrypts it). Null when absent,
  /// wrong-typed, or an envelope that does not decrypt.
  static Future<String?> readPlain(SharedPreferences prefs, String key) async {
    String? raw;
    try {
      raw = prefs.getString(key);
    } catch (_) {
      return null;
    }
    if (raw == null) return null;
    return decodeStored(prefs, key, raw);
  }

  /// Writes [plaintext] to [key] as a verified envelope. Falls back
  /// to plaintext only while the key is still legacy (never
  /// migrated); once encrypted, a failed encryption refuses the
  /// write instead of downgrading — except an empty document
  /// (`[]`/`{}`/empty), which holds no data and clears the marker.
  static Future<bool> writePlain(
    SharedPreferences prefs,
    String key,
    String plaintext,
  ) async {
    try {
      final envelope = await encryptVerified(key, plaintext);
      if (envelope != null) {
        if (!await prefs.setString(key, envelope)) return false;
        return prefs.setBool(markerKey(key), true);
      }
      final empty = plaintext.isEmpty || plaintext == '[]' || plaintext == '{}';
      String? current;
      try {
        current = prefs.getString(key);
      } catch (_) {
        current = null;
      }
      final wasEncrypted = isEnvelope(current) || await isMigrated(prefs, key);
      if (wasEncrypted && !empty) return false;
      if (!await prefs.setString(key, plaintext)) return false;
      if (wasEncrypted) await prefs.remove(markerKey(key));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// String-list variant: the list is JSON-encoded inside the
  /// envelope. A legacy `StringList` value is read as before and
  /// replaced by an envelope on the next write.
  static Future<List<String>?> readStringList(
    SharedPreferences prefs,
    String key,
  ) async {
    String? raw;
    try {
      raw = prefs.getString(key);
    } catch (_) {
      raw = null; // legacy StringList type
    }
    if (raw != null) {
      final plain = await decodeStored(prefs, key, raw);
      if (plain == null) return null;
      try {
        final decoded = jsonDecode(plain);
        if (decoded is List) {
          return [
            for (final e in decoded)
              if (e is String) e,
          ];
        }
      } catch (_) {}
      return null;
    }
    try {
      return prefs.getStringList(key);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> writeStringList(
    SharedPreferences prefs,
    String key,
    List<String> values,
  ) => writePlain(prefs, key, jsonEncode(values));

  /// Encrypts a legacy plaintext value in place (launch migration
  /// for stores that only write occasionally). Returns 1 when a
  /// value was migrated, 0 when absent or already an envelope, and
  /// -1 when migration is pending (encryption unavailable / corrupt
  /// / tripwire).
  /// [validate] guards against encrypting corrupt plaintext that a
  /// store's bad-key handling owns.
  static Future<int> migrateKey(
    SharedPreferences prefs,
    String key, {
    bool Function(String raw)? validate,
  }) async {
    try {
      String? raw;
      try {
        raw = prefs.getString(key);
      } catch (_) {
        // Legacy StringList: re-encode as JSON inside an envelope.
        List<String>? list;
        try {
          list = prefs.getStringList(key);
        } catch (_) {
          return -1;
        }
        if (list == null) return 0;
        return await writeStringList(prefs, key, list) ? 1 : -1;
      }
      if (raw == null) return 0;
      if (isEnvelope(raw)) {
        await prefs.setBool(markerKey(key), true);
        return 0;
      }
      if (await isMigrated(prefs, key)) return -1;
      if (validate != null && !validate(raw)) return -1;
      final envelope = await encryptVerified(key, raw);
      if (envelope == null) return -1;
      if (!await prefs.setString(key, envelope)) return -1;
      return await prefs.setBool(markerKey(key), true) ? 1 : -1;
    } catch (_) {
      return -1;
    }
  }

  /// Per-key stored state for the Settings status row, without
  /// decrypting anything: `encrypted`, `legacy` (plaintext, migration
  /// pending), `absent`, or `damaged` (plaintext under a migrated key).
  static Future<String> storedState(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = prefs.getString(key);
      } catch (_) {
        return 'damaged';
      }
      if (raw == null) return 'absent';
      if (isEnvelope(raw)) return 'encrypted';
      return await isMigrated(prefs, key) ? 'damaged' : 'legacy';
    } catch (_) {
      return 'damaged';
    }
  }
}
