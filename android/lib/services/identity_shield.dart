// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

/// Identity Shield data: device-model presets, languages and preset
/// definitions. A device preset is one consistent identity — Android
/// version, screen, pixel ratio, processor, memory, touch points and
/// graphics renderer all describe the same phone, so the values sites
/// read do not contradict each other.
///
/// The browser identity sent to sites stays Firefox-style by default:
/// it carries the Android version, never the model name. That is how
/// Firefox on Android identifies itself, and it hides more. The model
/// still shapes the screen, graphics and hardware values a page can
/// read. A Chrome-style identity (which does name the model) is a
/// custom option for people who want sites to treat them as that phone.
class IdentityDevice {
  final String id;
  final String label;
  final String model;
  final String androidVersion;
  final int screenWidth;
  final int screenHeight;
  final double devicePixelRatio;
  final int cores;
  final int memoryGb;
  final int touchPoints;
  final String webglVendor;
  final String webglRenderer;
  final String platform;

  const IdentityDevice({
    required this.id,
    required this.label,
    required this.model,
    required this.androidVersion,
    required this.screenWidth,
    required this.screenHeight,
    required this.devicePixelRatio,
    required this.cores,
    required this.memoryGb,
    this.touchPoints = 5,
    required this.webglVendor,
    required this.webglRenderer,
    this.platform = 'Linux armv8l',
  });

  /// Firefox-style identity: Android version only, no model name.
  String firefoxUserAgent(String geckoVersion) =>
      'Mozilla/5.0 (Android $androidVersion; Mobile; rv:$geckoVersion) '
      'Gecko/$geckoVersion Firefox/$geckoVersion';

  /// Graphics strings as Firefox reports them: bare vendor and GPU
  /// names, never the Chrome-style ANGLE form. Using the ANGLE form
  /// under a Firefox identity would contradict itself.
  String get firefoxWebglVendor => switch (id) {
    'galaxy_s24' => 'Samsung',
    'galaxy_s23' ||
    'oneplus_12' ||
    'nothing_phone_2' ||
    'generic_android' => 'Qualcomm',
    _ => 'ARM',
  };

  String get firefoxWebglRenderer => switch (id) {
    'pixel_8' => 'Mali-G715',
    'pixel_7' => 'Mali-G710',
    'pixel_6a' => 'Mali-G78',
    'galaxy_s24' => 'Xclipse 940',
    'galaxy_s23' => 'Adreno (TM) 740',
    'galaxy_a54' => 'Mali-G68',
    'galaxy_a15' || 'redmi_note_13' => 'Mali-G57',
    'oneplus_12' => 'Adreno (TM) 750',
    _ => 'Adreno (TM) 730',
  };

  /// Memory as browsers bucket it: a power of two, capped at 8.
  int get bucketedMemoryGb {
    var v = 1;
    while (v * 2 <= memoryGb && v < 8) {
      v *= 2;
    }
    return v;
  }

  /// Chrome-style identity naming the model, for the custom option.
  String chromeUserAgent(String chromeVersion) =>
      'Mozilla/5.0 (Linux; Android $androidVersion; $model) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/$chromeVersion Mobile Safari/537.36';
}

/// Common phones. Screen sizes are CSS pixels (what pages read), not
/// panel pixels. Graphics strings are the values Android browsers
/// commonly report for each phone's chip.
const List<IdentityDevice> kIdentityDevices = [
  IdentityDevice(
    id: 'pixel_8',
    label: 'Google Pixel 8',
    model: 'Pixel 8',
    androidVersion: '14',
    screenWidth: 412,
    screenHeight: 915,
    devicePixelRatio: 2.625,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G715, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'pixel_7',
    label: 'Google Pixel 7',
    model: 'Pixel 7',
    androidVersion: '14',
    screenWidth: 412,
    screenHeight: 915,
    devicePixelRatio: 2.625,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G710, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'pixel_6a',
    label: 'Google Pixel 6a',
    model: 'Pixel 6a',
    androidVersion: '14',
    screenWidth: 412,
    screenHeight: 915,
    devicePixelRatio: 2.625,
    cores: 8,
    memoryGb: 6,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G78, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'galaxy_s24',
    label: 'Samsung Galaxy S24',
    model: 'SM-S921B',
    androidVersion: '14',
    screenWidth: 360,
    screenHeight: 780,
    devicePixelRatio: 3.0,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (Samsung Electronics Co., Ltd.)',
    webglRenderer:
        'ANGLE (Samsung Electronics Co., Ltd., '
        'ANGLE Vulkan 1.3.279 (Samsung Xclipse 940 (0x00000000)), '
        'OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'galaxy_s23',
    label: 'Samsung Galaxy S23',
    model: 'SM-S911B',
    androidVersion: '14',
    screenWidth: 360,
    screenHeight: 780,
    devicePixelRatio: 3.0,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (Qualcomm)',
    webglRenderer: 'ANGLE (Qualcomm, Adreno (TM) 740, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'galaxy_a54',
    label: 'Samsung Galaxy A54',
    model: 'SM-A546B',
    androidVersion: '14',
    screenWidth: 384,
    screenHeight: 832,
    devicePixelRatio: 2.8125,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G68, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'galaxy_a15',
    label: 'Samsung Galaxy A15',
    model: 'SM-A155F',
    androidVersion: '14',
    screenWidth: 360,
    screenHeight: 800,
    devicePixelRatio: 2.75,
    cores: 8,
    memoryGb: 4,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G57, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'redmi_note_13',
    label: 'Xiaomi Redmi Note 13',
    model: '23129RAA4G',
    androidVersion: '14',
    screenWidth: 393,
    screenHeight: 873,
    devicePixelRatio: 2.75,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (ARM)',
    webglRenderer: 'ANGLE (ARM, Mali-G57, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'oneplus_12',
    label: 'OnePlus 12',
    model: 'CPH2581',
    androidVersion: '14',
    screenWidth: 411,
    screenHeight: 905,
    devicePixelRatio: 3.5,
    cores: 8,
    memoryGb: 12,
    webglVendor: 'Google Inc. (Qualcomm)',
    webglRenderer: 'ANGLE (Qualcomm, Adreno (TM) 750, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'nothing_phone_2',
    label: 'Nothing Phone (2)',
    model: 'A065',
    androidVersion: '14',
    screenWidth: 412,
    screenHeight: 919,
    devicePixelRatio: 2.625,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (Qualcomm)',
    webglRenderer: 'ANGLE (Qualcomm, Adreno (TM) 730, OpenGL ES 3.2)',
  ),
  IdentityDevice(
    id: 'generic_android',
    label: 'Generic Android phone',
    model: 'Android',
    androidVersion: '14',
    screenWidth: 412,
    screenHeight: 915,
    devicePixelRatio: 2.625,
    cores: 8,
    memoryGb: 8,
    webglVendor: 'Google Inc. (Qualcomm)',
    webglRenderer: 'ANGLE (Qualcomm, Adreno (TM) 730, OpenGL ES 3.2)',
  ),
];

IdentityDevice identityDeviceById(String id) => kIdentityDevices.firstWhere(
  (d) => d.id == id,
  orElse: () => kIdentityDevices.first,
);

/// One language choice: BCP-47 code, plain name, and the list a page
/// reads (chosen language first, then English as a fallback unless the
/// chosen language already is English).
class IdentityLanguage {
  final String code;
  final String label;
  const IdentityLanguage(this.code, this.label);

  List<String> get languages =>
      code.startsWith('en') ? [code, 'en'] : [code, 'en-US', 'en'];
}

const List<IdentityLanguage> kIdentityLanguages = [
  IdentityLanguage('en-US', 'English (United States)'),
  IdentityLanguage('en-GB', 'English (United Kingdom)'),
  IdentityLanguage('en-AU', 'English (Australia)'),
  IdentityLanguage('en-CA', 'English (Canada)'),
  IdentityLanguage('en-IN', 'English (India)'),
  IdentityLanguage('ar-AE', 'Arabic (UAE)'),
  IdentityLanguage('ar-SA', 'Arabic (Saudi Arabia)'),
  IdentityLanguage('ar-EG', 'Arabic (Egypt)'),
  IdentityLanguage('ur-PK', 'Urdu (Pakistan)'),
  IdentityLanguage('hi-IN', 'Hindi (India)'),
  IdentityLanguage('bn-BD', 'Bengali (Bangladesh)'),
  IdentityLanguage('pa-IN', 'Punjabi (India)'),
  IdentityLanguage('ta-IN', 'Tamil (India)'),
  IdentityLanguage('te-IN', 'Telugu (India)'),
  IdentityLanguage('ml-IN', 'Malayalam (India)'),
  IdentityLanguage('mr-IN', 'Marathi (India)'),
  IdentityLanguage('gu-IN', 'Gujarati (India)'),
  IdentityLanguage('kn-IN', 'Kannada (India)'),
  IdentityLanguage('de-DE', 'German (Germany)'),
  IdentityLanguage('fr-FR', 'French (France)'),
  IdentityLanguage('es-ES', 'Spanish (Spain)'),
  IdentityLanguage('es-MX', 'Spanish (Mexico)'),
  IdentityLanguage('pt-BR', 'Portuguese (Brazil)'),
  IdentityLanguage('pt-PT', 'Portuguese (Portugal)'),
  IdentityLanguage('it-IT', 'Italian (Italy)'),
  IdentityLanguage('nl-NL', 'Dutch (Netherlands)'),
  IdentityLanguage('pl-PL', 'Polish (Poland)'),
  IdentityLanguage('ru-RU', 'Russian (Russia)'),
  IdentityLanguage('uk-UA', 'Ukrainian (Ukraine)'),
  IdentityLanguage('tr-TR', 'Turkish (Türkiye)'),
  IdentityLanguage('fa-IR', 'Persian (Iran)'),
  IdentityLanguage('ps-AF', 'Pashto (Afghanistan)'),
  IdentityLanguage('id-ID', 'Indonesian (Indonesia)'),
  IdentityLanguage('ms-MY', 'Malay (Malaysia)'),
  IdentityLanguage('th-TH', 'Thai (Thailand)'),
  IdentityLanguage('vi-VN', 'Vietnamese (Vietnam)'),
  IdentityLanguage('fil-PH', 'Filipino (Philippines)'),
  IdentityLanguage('zh-CN', 'Chinese (Simplified, China)'),
  IdentityLanguage('zh-TW', 'Chinese (Traditional, Taiwan)'),
  IdentityLanguage('zh-HK', 'Chinese (Traditional, Hong Kong)'),
  IdentityLanguage('ja-JP', 'Japanese (Japan)'),
  IdentityLanguage('ko-KR', 'Korean (South Korea)'),
  IdentityLanguage('sv-SE', 'Swedish (Sweden)'),
  IdentityLanguage('da-DK', 'Danish (Denmark)'),
  IdentityLanguage('nb-NO', 'Norwegian Bokmål (Norway)'),
  IdentityLanguage('fi-FI', 'Finnish (Finland)'),
  IdentityLanguage('cs-CZ', 'Czech (Czechia)'),
  IdentityLanguage('sk-SK', 'Slovak (Slovakia)'),
  IdentityLanguage('hu-HU', 'Hungarian (Hungary)'),
  IdentityLanguage('ro-RO', 'Romanian (Romania)'),
  IdentityLanguage('bg-BG', 'Bulgarian (Bulgaria)'),
  IdentityLanguage('hr-HR', 'Croatian (Croatia)'),
  IdentityLanguage('sr-RS', 'Serbian (Serbia)'),
  IdentityLanguage('el-GR', 'Greek (Greece)'),
  IdentityLanguage('he-IL', 'Hebrew (Israel)'),
  IdentityLanguage('sw-KE', 'Swahili (Kenya)'),
  IdentityLanguage('ha-NG', 'Hausa (Nigeria)'),
  IdentityLanguage('yo-NG', 'Yoruba (Nigeria)'),
  IdentityLanguage('am-ET', 'Amharic (Ethiopia)'),
  IdentityLanguage('ne-NP', 'Nepali (Nepal)'),
  IdentityLanguage('si-LK', 'Sinhala (Sri Lanka)'),
  IdentityLanguage('km-KH', 'Khmer (Cambodia)'),
  IdentityLanguage('my-MM', 'Burmese (Myanmar)'),
  IdentityLanguage('ka-GE', 'Georgian (Georgia)'),
  IdentityLanguage('az-AZ', 'Azerbaijani (Azerbaijan)'),
  IdentityLanguage('kk-KZ', 'Kazakh (Kazakhstan)'),
  IdentityLanguage('uz-UZ', 'Uzbek (Uzbekistan)'),
];

IdentityLanguage identityLanguageByCode(String code) => kIdentityLanguages
    .firstWhere((l) => l.code == code, orElse: () => kIdentityLanguages.first);

/// Identity Shield presets. Balanced is the everyday default: it mocks
/// the identifying device details without changing language or time.
/// Maximum mocks everything Oxide can, including language, UTC time
/// and motion sensors; some sites may look or behave differently.
/// Custom is whatever the individual switches say. Cookies, your IP
/// address, network details and mouse movement are never mocked.
enum IdentityPreset { balanced, maximum, custom }

String identityPresetLabel(IdentityPreset p) => switch (p) {
  IdentityPreset.balanced => 'Balanced',
  IdentityPreset.maximum => 'Maximum',
  IdentityPreset.custom => 'Custom',
};

IdentityPreset identityPresetFromName(String name) => switch (name) {
  'maximum' => IdentityPreset.maximum,
  'custom' => IdentityPreset.custom,
  _ => IdentityPreset.balanced,
};

/// Engine versions named in the mocked identity. Keep in step with the
/// bundled browser engine (GeckoView) so the identity stays believable.
const String kIdentityGeckoVersion = '162.0';
const String kIdentityChromeVersion = '131.0.6778.135';
