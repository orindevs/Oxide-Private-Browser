// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'app_language.dart';

/// Real Widevine state of this phone, from Android MediaDrm through the
/// platform channel (`getDrmSupport`, DrmSupport.kt). Nothing here is
/// guessed: a field the phone did not report stays empty and the UI says
/// so. Oxide plays protected media only through Android's own Widevine
/// with the user's per-site permission — it never bypasses DRM, and a
/// service may still refuse to play or limit quality in Oxide.
class DrmSupport {
  const DrmSupport({
    required this.available,
    this.securityLevel = '',
    this.version = '',
    this.hdcpLevel = '',
    this.maxHdcpLevel = '',
  });

  /// Android reports a Widevine CDM on this phone.
  final bool available;

  /// e.g. `L1` (hardware-backed) or `L3` (software), as reported.
  final String securityLevel;
  final String version;
  final String hdcpLevel;
  final String maxHdcpLevel;

  static DrmSupport fromMap(Map<String, dynamic> m) {
    String s(String k) {
      final v = m[k];
      return v is String ? v.trim() : '';
    }

    return DrmSupport(
      available: m['available'] == true,
      securityLevel: s('securityLevel'),
      version: s('version'),
      hdcpLevel: s('hdcpLevel'),
      maxHdcpLevel: s('maxHdcpLevel'),
    );
  }

  /// Short status for the Settings row subtitle, e.g. `Widevine L1 on
  /// this phone`. Level omitted when the phone did not report one.
  String get shortStatus {
    if (!available) return 'Widevine is not available on this phone.'.tr;
    if (securityLevel.isEmpty) {
      return 'Widevine is available on this phone.'.tr;
    }
    return 'Widevine {0} on this phone'.trf([securityLevel]);
  }

  /// Detail lines for the DRM sheet, real values only.
  List<String> get detailLines {
    if (!available) {
      return ['Widevine is not available on this phone.'.tr];
    }
    return [
      if (securityLevel.isNotEmpty) 'Security level: {0}'.trf([securityLevel]),
      if (version.isNotEmpty) 'Widevine version: {0}'.trf([version]),
      if (maxHdcpLevel.isNotEmpty)
        'Copy protection (HDCP): {0}'.trf([maxHdcpLevel])
      else if (hdcpLevel.isNotEmpty)
        'Copy protection (HDCP): {0}'.trf([hdcpLevel]),
    ];
  }
}

/// Plain explanation shown when a site asks for DRM this phone cannot do.
String get drmUnavailableText =>
    'This site needs protected (DRM) video, but Widevine is not '
            'available on this phone, so Oxide cannot play it. Try the '
            "service's own app if it has one."
        .tr;

/// What allowing DRM means, in plain language (prompt + Settings sheet).
String get drmIdentifierWarning =>
    "Allowing DRM lets the site's licence server see a device "
            'identifier from Widevine. It can recognise this phone on '
            'that site.'
        .tr;
