//! Identity Shield (Android parity, 2026-12-23): sites see a chosen
//! device instead of the real one. Presets Balanced / Maximum /
//! Custom, device-model presets (desktop machines first, the Android
//! phone list too), custom screen size, 68-language picker, canvas /
//! WebGL / fonts / audio noise, battery, hide-extensions, mock
//! location and motion-sensor blocking — the same switches Android
//! ships in Settings → Identity Shield.
//!
//! Honest limits, stated in the UI: cookies, IP address, network
//! details and mouse movement are never mocked (the product rule, same as
//! Android). The page script runs at document start in every frame
//! (CEF render-process handler), but a determined site can still
//! detect JS-level patching, workers are not covered, and the real
//! window size still drives layout. The User-Agent / Accept-Language
//! / client-hint headers are rewritten per request by the shell so
//! they agree with the values pages read.

use std::collections::BTreeMap;

/// Chrome major version named in the mocked identity. Keep in step
/// with the bundled CEF/Chromium so the identity stays believable.
pub const CHROME_MAJOR: &str = "158";
pub const CHROME_FULL: &str = "158.0.0.0";

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct IdentityDevice {
    pub id: &'static str,
    pub label: &'static str,
    /// Model named in client hints (phones) — empty on desktop.
    pub model: &'static str,
    /// "Windows" | "macOS" | "Linux" | "Chrome OS" | "Android"
    pub platform_name: &'static str,
    /// navigator.platform value.
    pub platform: &'static str,
    pub platform_version: &'static str,
    pub architecture: &'static str,
    pub mobile: bool,
    pub screen_width: u32,
    pub screen_height: u32,
    pub device_pixel_ratio: f64,
    pub cores: u32,
    pub memory_gb: u32,
    pub touch_points: u32,
    pub webgl_vendor: &'static str,
    pub webgl_renderer: &'static str,
}

impl IdentityDevice {
    pub fn user_agent(&self) -> String {
        match self.platform_name {
            "Windows" => format!(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \
                 (KHTML, like Gecko) Chrome/{CHROME_FULL} Safari/537.36"),
            "macOS" => format!(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 \
                 (KHTML, like Gecko) Chrome/{CHROME_FULL} Safari/537.36"),
            "Chrome OS" => format!(
                "Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 \
                 (KHTML, like Gecko) Chrome/{CHROME_FULL} Safari/537.36"),
            "Android" => format!(
                "Mozilla/5.0 (Linux; Android 14; {}) AppleWebKit/537.36 \
                 (KHTML, like Gecko) Chrome/{CHROME_FULL} Mobile Safari/537.36",
                self.model),
            _ => format!(
                "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 \
                 (KHTML, like Gecko) Chrome/{CHROME_FULL} Safari/537.36"),
        }
    }
    /// Memory as Chrome buckets it: a power of two, capped at 8.
    pub fn bucketed_memory_gb(&self) -> u32 {
        let mut v = 1;
        while v * 2 <= self.memory_gb && v < 8 { v *= 2; }
        v
    }
    /// Sec-CH-UA header value matching the mocked identity.
    pub fn sec_ch_ua(&self) -> String {
        format!("\"Chromium\";v=\"{CHROME_MAJOR}\", \"Google Chrome\";v=\"{CHROME_MAJOR}\", \
                 \"Not_A Brand\";v=\"24\"")
    }
}

/// Desktop machines first (the everyday identity on a computer), then
/// the same phone list Android offers. Screen sizes are CSS pixels —
/// what pages read — and the graphics strings are the ANGLE forms
/// Chrome commonly reports for each machine.
pub const DEVICES: &[IdentityDevice] = &[
    IdentityDevice { id: "windows_laptop", label: "Windows laptop", model: "",
        platform_name: "Windows", platform: "Win32", platform_version: "15.0.0",
        architecture: "x86", mobile: false, screen_width: 1920, screen_height: 1080,
        device_pixel_ratio: 1.0, cores: 8, memory_gb: 16, touch_points: 0,
        webgl_vendor: "Google Inc. (Intel)",
        webgl_renderer: "ANGLE (Intel, Intel(R) Iris(R) Xe Graphics (0x0000A7A0) Direct3D11 vs_5_0 ps_5_0, D3D11)" },
    IdentityDevice { id: "windows_desktop", label: "Windows desktop PC", model: "",
        platform_name: "Windows", platform: "Win32", platform_version: "15.0.0",
        architecture: "x86", mobile: false, screen_width: 2560, screen_height: 1440,
        device_pixel_ratio: 1.0, cores: 16, memory_gb: 32, touch_points: 0,
        webgl_vendor: "Google Inc. (NVIDIA)",
        webgl_renderer: "ANGLE (NVIDIA, NVIDIA GeForce RTX 4060 (0x00002882) Direct3D11 vs_5_0 ps_5_0, D3D11)" },
    IdentityDevice { id: "macbook_air", label: "MacBook Air (M2)", model: "",
        platform_name: "macOS", platform: "MacIntel", platform_version: "14.5.0",
        architecture: "arm", mobile: false, screen_width: 1512, screen_height: 982,
        device_pixel_ratio: 2.0, cores: 8, memory_gb: 16, touch_points: 0,
        webgl_vendor: "Google Inc. (Apple)",
        webgl_renderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)" },
    IdentityDevice { id: "macbook_pro", label: "MacBook Pro (M3)", model: "",
        platform_name: "macOS", platform: "MacIntel", platform_version: "14.5.0",
        architecture: "arm", mobile: false, screen_width: 1512, screen_height: 982,
        device_pixel_ratio: 2.0, cores: 12, memory_gb: 18, touch_points: 0,
        webgl_vendor: "Google Inc. (Apple)",
        webgl_renderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)" },
    IdentityDevice { id: "linux_laptop", label: "Linux laptop", model: "",
        platform_name: "Linux", platform: "Linux x86_64", platform_version: "6.8.0",
        architecture: "x86", mobile: false, screen_width: 1920, screen_height: 1080,
        device_pixel_ratio: 1.0, cores: 8, memory_gb: 16, touch_points: 0,
        webgl_vendor: "Google Inc. (Intel)",
        webgl_renderer: "ANGLE (Intel, Mesa Intel(R) UHD Graphics 770 (ADL-S GT1), OpenGL 4.6)" },
    IdentityDevice { id: "chromebook", label: "Chromebook", model: "",
        platform_name: "Chrome OS", platform: "Linux x86_64", platform_version: "14541.0.0",
        architecture: "x86", mobile: false, screen_width: 1366, screen_height: 768,
        device_pixel_ratio: 1.0, cores: 4, memory_gb: 8, touch_points: 10,
        webgl_vendor: "Google Inc. (Intel)",
        webgl_renderer: "ANGLE (Intel, Mesa Intel(R) UHD Graphics (JSL), OpenGL 4.6)" },
    // The Android phone list, same values as the phone app.
    IdentityDevice { id: "pixel_8", label: "Google Pixel 8 (phone)", model: "Pixel 8",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 412, screen_height: 915,
        device_pixel_ratio: 2.625, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (ARM)",
        webgl_renderer: "ANGLE (ARM, Mali-G715, OpenGL ES 3.2)" },
    IdentityDevice { id: "pixel_7", label: "Google Pixel 7 (phone)", model: "Pixel 7",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 412, screen_height: 915,
        device_pixel_ratio: 2.625, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (ARM)",
        webgl_renderer: "ANGLE (ARM, Mali-G710, OpenGL ES 3.2)" },
    IdentityDevice { id: "galaxy_s24", label: "Samsung Galaxy S24 (phone)", model: "SM-S921B",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 360, screen_height: 780,
        device_pixel_ratio: 3.0, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (Samsung Electronics Co., Ltd.)",
        webgl_renderer: "ANGLE (Samsung Electronics Co., Ltd., ANGLE Vulkan 1.3.279 (Samsung Xclipse 940 (0x00000000)), OpenGL ES 3.2)" },
    IdentityDevice { id: "galaxy_s23", label: "Samsung Galaxy S23 (phone)", model: "SM-S911B",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 360, screen_height: 780,
        device_pixel_ratio: 3.0, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (Qualcomm)",
        webgl_renderer: "ANGLE (Qualcomm, Adreno (TM) 740, OpenGL ES 3.2)" },
    IdentityDevice { id: "galaxy_a54", label: "Samsung Galaxy A54 (phone)", model: "SM-A546B",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 384, screen_height: 832,
        device_pixel_ratio: 2.8125, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (ARM)",
        webgl_renderer: "ANGLE (ARM, Mali-G68, OpenGL ES 3.2)" },
    IdentityDevice { id: "redmi_note_13", label: "Xiaomi Redmi Note 13 (phone)", model: "23129RAA4G",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 393, screen_height: 873,
        device_pixel_ratio: 2.75, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (ARM)",
        webgl_renderer: "ANGLE (ARM, Mali-G57, OpenGL ES 3.2)" },
    IdentityDevice { id: "oneplus_12", label: "OnePlus 12 (phone)", model: "CPH2581",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 411, screen_height: 905,
        device_pixel_ratio: 3.5, cores: 8, memory_gb: 12, touch_points: 5,
        webgl_vendor: "Google Inc. (Qualcomm)",
        webgl_renderer: "ANGLE (Qualcomm, Adreno (TM) 750, OpenGL ES 3.2)" },
    IdentityDevice { id: "generic_android", label: "Generic Android phone", model: "Android",
        platform_name: "Android", platform: "Linux armv8l", platform_version: "14.0.0",
        architecture: "arm", mobile: true, screen_width: 412, screen_height: 915,
        device_pixel_ratio: 2.625, cores: 8, memory_gb: 8, touch_points: 5,
        webgl_vendor: "Google Inc. (Qualcomm)",
        webgl_renderer: "ANGLE (Qualcomm, Adreno (TM) 730, OpenGL ES 3.2)" },
];

pub fn device_by_id(id: &str) -> &'static IdentityDevice {
    DEVICES.iter().find(|d| d.id == id).unwrap_or(&DEVICES[0])
}

/// The same 68 languages Android offers: (BCP-47 code, plain name).
pub const LANGUAGES: &[(&str, &str)] = &[
    ("en-US", "English (United States)"), ("en-GB", "English (United Kingdom)"),
    ("en-AU", "English (Australia)"), ("en-CA", "English (Canada)"),
    ("en-IN", "English (India)"), ("en-PK", "English (Pakistan)"),
    ("ar-AE", "Arabic (UAE)"),
    ("ar-SA", "Arabic (Saudi Arabia)"), ("ar-EG", "Arabic (Egypt)"),
    ("ur-PK", "Urdu (Pakistan)"), ("hi-IN", "Hindi (India)"),
    ("bn-BD", "Bengali (Bangladesh)"), ("pa-IN", "Punjabi (India)"),
    ("ta-IN", "Tamil (India)"), ("te-IN", "Telugu (India)"),
    ("ml-IN", "Malayalam (India)"), ("mr-IN", "Marathi (India)"),
    ("gu-IN", "Gujarati (India)"), ("kn-IN", "Kannada (India)"),
    ("de-DE", "German (Germany)"), ("fr-FR", "French (France)"),
    ("es-ES", "Spanish (Spain)"), ("es-MX", "Spanish (Mexico)"),
    ("pt-BR", "Portuguese (Brazil)"), ("pt-PT", "Portuguese (Portugal)"),
    ("it-IT", "Italian (Italy)"), ("nl-NL", "Dutch (Netherlands)"),
    ("pl-PL", "Polish (Poland)"), ("ru-RU", "Russian (Russia)"),
    ("uk-UA", "Ukrainian (Ukraine)"), ("tr-TR", "Turkish (Türkiye)"),
    ("fa-IR", "Persian (Iran)"), ("ps-AF", "Pashto (Afghanistan)"),
    ("id-ID", "Indonesian (Indonesia)"), ("ms-MY", "Malay (Malaysia)"),
    ("th-TH", "Thai (Thailand)"), ("vi-VN", "Vietnamese (Vietnam)"),
    ("fil-PH", "Filipino (Philippines)"), ("zh-CN", "Chinese (Simplified, China)"),
    ("zh-TW", "Chinese (Traditional, Taiwan)"), ("zh-HK", "Chinese (Traditional, Hong Kong)"),
    ("ja-JP", "Japanese (Japan)"), ("ko-KR", "Korean (South Korea)"),
    ("sv-SE", "Swedish (Sweden)"), ("da-DK", "Danish (Denmark)"),
    ("nb-NO", "Norwegian Bokmål (Norway)"), ("fi-FI", "Finnish (Finland)"),
    ("cs-CZ", "Czech (Czechia)"), ("sk-SK", "Slovak (Slovakia)"),
    ("hu-HU", "Hungarian (Hungary)"), ("ro-RO", "Romanian (Romania)"),
    ("bg-BG", "Bulgarian (Bulgaria)"), ("hr-HR", "Croatian (Croatia)"),
    ("sr-RS", "Serbian (Serbia)"), ("el-GR", "Greek (Greece)"),
    ("he-IL", "Hebrew (Israel)"), ("sw-KE", "Swahili (Kenya)"),
    ("ha-NG", "Hausa (Nigeria)"), ("yo-NG", "Yoruba (Nigeria)"),
    ("am-ET", "Amharic (Ethiopia)"), ("ne-NP", "Nepali (Nepal)"),
    ("si-LK", "Sinhala (Sri Lanka)"), ("km-KH", "Khmer (Cambodia)"),
    ("my-MM", "Burmese (Myanmar)"), ("ka-GE", "Georgian (Georgia)"),
    ("az-AZ", "Azerbaijani (Azerbaijan)"), ("kk-KZ", "Kazakh (Kazakhstan)"),
    ("uz-UZ", "Uzbek (Uzbekistan)"),
];

pub fn language_list(code: &str) -> Vec<String> {
    if code.starts_with("en") {
        vec![code.to_string(), "en".to_string()]
    } else {
        vec![code.to_string(), "en-US".to_string(), "en".to_string()]
    }
}

pub fn accept_language_header(code: &str) -> String {
    language_list(code).iter().enumerate().map(|(i, l)| {
        if i == 0 { l.clone() } else { format!("{l};q={:.1}", 1.0 - 0.1 * i as f64) }
    }).collect::<Vec<_>>().join(",")
}

/// Mock-location city presets (subset of Android's bundled list,
/// city centres): (id, label, latitude, longitude).
pub const LOCATION_PRESETS: &[(&str, &str, f64, f64)] = &[
    ("dubai", "Dubai, United Arab Emirates", 25.2048, 55.2708),
    ("abu_dhabi", "Abu Dhabi, United Arab Emirates", 24.4539, 54.3773),
    ("doha", "Doha, Qatar", 25.2854, 51.5310),
    ("riyadh", "Riyadh, Saudi Arabia", 24.7136, 46.6753),
    ("london", "London, United Kingdom", 51.5074, -0.1278),
    ("berlin", "Berlin, Germany", 52.5200, 13.4050),
    ("paris", "Paris, France", 48.8566, 2.3522),
    ("amsterdam", "Amsterdam, Netherlands", 52.3676, 4.9041),
    ("new_york", "New York, United States", 40.7128, -74.0060),
    ("los_angeles", "Los Angeles, United States", 34.0522, -118.2437),
    ("chicago", "Chicago, United States", 41.8781, -87.6298),
    ("toronto", "Toronto, Canada", 43.6532, -79.3832),
    ("singapore", "Singapore", 1.3521, 103.8198),
    ("tokyo", "Tokyo, Japan", 35.6762, 139.6503),
    ("sydney", "Sydney, Australia", -33.8688, 151.2093),
    ("karachi", "Karachi, Pakistan", 24.8607, 67.0011),
    ("delhi", "Delhi, India", 28.6139, 77.2090),
    ("zurich", "Zurich, Switzerland", 47.3769, 8.5417),
];

#[derive(Debug, Clone, PartialEq)]
pub struct IdentityConfig {
    pub enabled: bool,
    pub preset: String, // balanced | maximum | custom
    pub canvas: bool,
    pub webgl: bool,
    pub audio: bool,
    pub fonts: bool,
    pub hardware: bool,
    pub timezone_utc: bool,
    pub device_model: bool,
    pub device: &'static IdentityDevice,
    pub screen: bool,
    pub screen_width: u32,  // 0 = device's own
    pub screen_height: u32,
    pub screen_dpr: f64,    // 0 = device's own
    pub language: bool,
    pub language_code: String,
    pub battery: bool,
    pub hide_extensions: bool,
    pub navigator_details: bool,
    pub media_devices: bool,
    pub speech_voices: bool,
    /// block | ask | fake — fake location lives in Identity Shield,
    /// same as Android. Presets never change this choice.
    pub location_mode: String,
    pub mock_latitude: f64,
    pub mock_longitude: f64,
    pub block_motion: bool,
}

impl Default for IdentityConfig {
    /// Balanced, the everyday default (same switches as Android).
    fn default() -> Self {
        IdentityConfig {
            enabled: true, preset: "balanced".into(),
            canvas: true, webgl: true, audio: true, fonts: true,
            hardware: true, timezone_utc: false,
            device_model: true, device: &DEVICES[0],
            screen: true, screen_width: 0, screen_height: 0, screen_dpr: 0.0,
            language: false, language_code: "en-US".into(),
            battery: true, hide_extensions: true, navigator_details: true,
            media_devices: false, speech_voices: false,
            location_mode: "block".into(),
            mock_latitude: 47.3769, mock_longitude: 8.5417,
            block_motion: false,
        }
    }
}

impl IdentityConfig {
    /// Read from the shell's extra-settings map (camelCase UI keys,
    /// same names the Android settings use where they exist).
    pub fn from_extra(extra: &BTreeMap<String, String>) -> Self {
        let d = IdentityConfig::default();
        let b = |k: &str, def: bool| extra.get(k)
            .map(|v| v == "true" || v == "1").unwrap_or(def);
        let s = |k: &str, def: &str| extra.get(k).cloned().unwrap_or_else(|| def.into());
        let n = |k: &str| extra.get(k).and_then(|v| v.parse::<f64>().ok());
        IdentityConfig {
            enabled: b("fingerprintProtection", d.enabled),
            preset: s("identityPreset", &d.preset),
            canvas: b("fpCanvas", d.canvas),
            webgl: b("fpWebgl", d.webgl),
            audio: b("fpAudio", d.audio),
            fonts: b("fpFonts", d.fonts),
            hardware: b("fpHardware", d.hardware),
            timezone_utc: b("fpTimezoneUtc", d.timezone_utc),
            device_model: b("fpDeviceModel", d.device_model),
            device: device_by_id(&s("identityDeviceId", d.device.id)),
            screen: b("fpScreen", d.screen),
            screen_width: n("identityScreenWidth").unwrap_or(0.0).clamp(0.0, 10000.0) as u32,
            screen_height: n("identityScreenHeight").unwrap_or(0.0).clamp(0.0, 10000.0) as u32,
            screen_dpr: n("identityScreenDpr").unwrap_or(0.0).clamp(0.0, 8.0),
            language: b("fpLanguage", d.language),
            language_code: {
                let c = s("identityLanguage", &d.language_code);
                if LANGUAGES.iter().any(|(code, _)| *code == c) { c } else { d.language_code.clone() }
            },
            battery: b("fpBattery", d.battery),
            hide_extensions: b("fpHideExtensions", d.hide_extensions),
            navigator_details: b("fpNavigator", d.navigator_details),
            media_devices: b("fpMediaDevices", d.media_devices),
            speech_voices: b("fpSpeechVoices", d.speech_voices),
            location_mode: match s("locationMode", &d.location_mode).as_str() {
                "ask" => "ask".into(), "fake" => "fake".into(), _ => "block".into(),
            },
            mock_latitude: n("mockLatitude").unwrap_or(d.mock_latitude).clamp(-90.0, 90.0),
            mock_longitude: n("mockLongitude").unwrap_or(d.mock_longitude).clamp(-180.0, 180.0),
            block_motion: b("blockMotionSensors", d.block_motion),
        }
    }

    /// Switch values a preset sets, as (key, value) extra-settings
    /// pairs. The UI applies these; location choice is never touched.
    pub fn preset_pairs(preset: &str) -> Vec<(&'static str, &'static str)> {
        let maximum = preset == "maximum";
        vec![
            ("identityPreset", if maximum { "maximum" } else { "balanced" }),
            ("fingerprintProtection", "true"),
            ("fpCanvas", "true"), ("fpWebgl", "true"), ("fpAudio", "true"),
            ("fpFonts", "true"), ("fpHardware", "true"),
            ("fpTimezoneUtc", if maximum { "true" } else { "false" }),
            ("fpDeviceModel", "true"), ("fpScreen", "true"),
            ("fpLanguage", if maximum { "true" } else { "false" }),
            ("fpBattery", "true"), ("fpHideExtensions", "true"),
            ("fpNavigator", "true"),
            ("fpMediaDevices", if maximum { "true" } else { "false" }),
            ("fpSpeechVoices", if maximum { "true" } else { "false" }),
            ("blockMotionSensors", if maximum { "true" } else { "false" }),
        ]
    }

    pub fn resolved_screen(&self) -> (u32, u32, f64) {
        (
            if self.screen_width > 0 { self.screen_width } else { self.device.screen_width },
            if self.screen_height > 0 { self.screen_height } else { self.device.screen_height },
            if self.screen_dpr > 0.0 { self.screen_dpr } else { self.device.device_pixel_ratio },
        )
    }

    /// User-Agent header override, or None to keep the real one.
    pub fn user_agent_override(&self) -> Option<String> {
        if self.enabled && self.device_model {
            Some(self.device.user_agent())
        } else { None }
    }

    /// Accept-Language override, or None to keep the real one.
    pub fn accept_language_override(&self) -> Option<String> {
        if self.enabled && self.language {
            Some(accept_language_header(&self.language_code))
        } else { None }
    }

    /// The document-start page script. `guard` is a per-launch random
    /// property name (never an `__oxide…` marker — Android eliminated
    /// those because sites could detect Oxide itself from them).
    /// Returns empty when nothing needs injecting.
    pub fn script(&self, guard: &str) -> String {
        let mut parts: Vec<String> = Vec::new();
        if self.enabled {
            if self.canvas { parts.push(CANVAS.into()); }
            if self.webgl { parts.push(self.webgl_script()); }
            if self.audio { parts.push(AUDIO.into()); }
            if self.fonts { parts.push(FONTS.into()); }
            if self.hardware { parts.push(self.hardware_script()); }
            if self.device_model { parts.push(self.device_script()); }
            if self.screen { parts.push(self.screen_script()); }
            if self.language { parts.push(self.language_script()); }
            if self.battery { parts.push(BATTERY.into()); }
            if self.navigator_details { parts.push(self.navigator_script()); }
            if self.hide_extensions { parts.push(HIDE_EXTENSIONS.into()); }
            if self.media_devices { parts.push(MEDIA_DEVICES.into()); }
            if self.speech_voices { parts.push(SPEECH_VOICES.into()); }
            if self.timezone_utc { parts.push(TIMEZONE.into()); }
        }
        // Location + motion live in Identity Shield on Android and
        // keep working even if the fingerprint switches are off:
        // they are the user's explicit location choice.
        match self.location_mode.as_str() {
            "fake" => parts.push(self.location_script()),
            "block" => parts.push(LOCATION_BLOCK.into()),
            _ => {}
        }
        if self.block_motion { parts.push(MOTION_BLOCK.into()); }
        if parts.is_empty() { return String::new(); }
        format!(
            "(function(){{\n  if (window[{guard:?}]) return;\n  \
             try {{ Object.defineProperty(window, {guard:?}, {{value: true}}); }} catch (e) {{}}\n  \
             function safe(f){{ try {{ f(); }} catch (e) {{}} }}\n  \
             var seed = (Math.random() * 2147483647) | 0;\n  \
             function rnd(){{ seed = (seed * 1103515245 + 12345) & 0x7fffffff; \
             return seed / 0x7fffffff; }}\n{}\n}})();",
            parts.join("\n"))
    }

    fn webgl_script(&self) -> String {
        let (vendor, renderer) = if self.device_model {
            (self.device.webgl_vendor, self.device.webgl_renderer)
        } else {
            ("Google Inc. (Intel)",
             "ANGLE (Intel, Intel(R) Iris(R) Xe Graphics (0x0000A7A0) Direct3D11 vs_5_0 ps_5_0, D3D11)")
        };
        format!(r#"
  safe(function(){{
    var VENDOR = {vendor:?}, RENDERER = {renderer:?};
    var fix = function(proto, is2){{
      var gp = proto.getParameter;
      proto.getParameter = function(p){{
        if (p === 37445) return VENDOR;
        if (p === 37446) return RENDERER;
        if (p === 7936 || p === 7937) return 'WebKit';
        if (p === 7938) return is2 ? 'WebGL 2.0 (OpenGL ES 3.0 Chromium)' : 'WebGL 1.0 (OpenGL ES 2.0 Chromium)';
        if (p === 35724) return is2 ? 'WebGL GLSL ES 3.00 (OpenGL ES GLSL ES 3.0 Chromium)' : 'WebGL GLSL ES 1.0 (OpenGL ES GLSL ES 1.0 Chromium)';
        if (p === 3379 || p === 34024 || p === 34076) return 16384;
        if (p === 3386) return new Int32Array([16384, 16384]);
        if (p === 34921 || p === 34930) return 16;
        if (p === 35661) return 32;
        if (p === 33902) return new Float32Array([1, 1]);
        if (p === 33901) return new Float32Array([1, 1024]);
        return gp.call(this, p);
      }};
      var gse = proto.getSupportedExtensions;
      if (gse) proto.getSupportedExtensions = function(){{
        var list = gse.call(this) || [];
        var common = ['ANGLE_instanced_arrays','EXT_blend_minmax','EXT_color_buffer_half_float','EXT_float_blend','EXT_frag_depth','EXT_shader_texture_lod','EXT_texture_filter_anisotropic','OES_element_index_uint','OES_standard_derivatives','OES_texture_float','OES_texture_float_linear','OES_texture_half_float','OES_texture_half_float_linear','OES_vertex_array_object','WEBGL_color_buffer_float','WEBGL_compressed_texture_s3tc','WEBGL_debug_renderer_info','WEBGL_depth_texture','WEBGL_lose_context','WEBGL_multi_draw'];
        return common.filter(function(e){{ return list.indexOf(e) >= 0; }});
      }};
    }};
    if (window.WebGLRenderingContext) fix(WebGLRenderingContext.prototype, false);
    if (window.WebGL2RenderingContext) fix(WebGL2RenderingContext.prototype, true);
  }});"#)
    }

    fn hardware_script(&self) -> String {
        let cores = if self.device_model { self.device.cores } else { 8 };
        let memory = if self.device_model { self.device.bucketed_memory_gb() } else { 8 };
        format!(r#"
  safe(function(){{ Object.defineProperty(Navigator.prototype, 'hardwareConcurrency', {{get: function(){{ return {cores}; }}, configurable: true}}); }});
  safe(function(){{ Object.defineProperty(Navigator.prototype, 'deviceMemory', {{get: function(){{ return {memory}; }}, configurable: true}}); }});"#)
    }

    fn device_script(&self) -> String {
        let d = self.device;
        format!(r#"
  safe(function(){{
    var brands = [{{brand: 'Chromium', version: '{CHROME_MAJOR}'}}, {{brand: 'Google Chrome', version: '{CHROME_MAJOR}'}}, {{brand: 'Not_A Brand', version: '24'}}];
    var uaData = {{
      brands: brands, mobile: {mobile}, platform: {platform_name:?},
      getHighEntropyValues: function(hints){{
        return Promise.resolve({{
          architecture: {arch:?}, bitness: '64', brands: brands,
          fullVersionList: brands.map(function(b){{ return {{brand: b.brand, version: b.version + '.0.0.0'}}; }}),
          mobile: {mobile}, model: {model:?},
          platform: {platform_name:?}, platformVersion: {platform_version:?},
          uaFullVersion: '{CHROME_FULL}'
        }});
      }},
      toJSON: function(){{ return {{brands: brands, mobile: {mobile}, platform: {platform_name:?}}}; }}
    }};
    try {{ Object.defineProperty(Navigator.prototype, 'userAgentData', {{get: function(){{ return uaData; }}, configurable: true}}); }} catch (e) {{}}
    try {{ Object.defineProperty(Navigator.prototype, 'userAgent', {{get: function(){{ return {ua:?}; }}, configurable: true}}); }} catch (e) {{}}
    try {{ Object.defineProperty(Navigator.prototype, 'appVersion', {{get: function(){{ return {app_version:?}; }}, configurable: true}}); }} catch (e) {{}}
  }});"#,
            mobile = d.mobile, platform_name = d.platform_name, arch = d.architecture,
            model = d.model, platform_version = d.platform_version,
            ua = d.user_agent(),
            app_version = d.user_agent().trim_start_matches("Mozilla/").to_string())
    }

    fn screen_script(&self) -> String {
        let (w, h, dpr) = self.resolved_screen();
        format!(r#"
  safe(function(){{
    var W = {w}, H = {h}, DPR = {dpr};
    var vals = {{width: W, height: H, availWidth: W, availHeight: H,
                colorDepth: 24, pixelDepth: 24}};
    Object.keys(vals).forEach(function(k){{
      try {{ Object.defineProperty(Screen.prototype, k, {{get: function(){{ return vals[k]; }}, configurable: true}}); }} catch (e) {{}}
    }});
    try {{ Object.defineProperty(window, 'devicePixelRatio', {{get: function(){{ return DPR; }}, configurable: true}}); }} catch (e) {{}}
  }});"#)
    }

    fn language_script(&self) -> String {
        let langs = language_list(&self.language_code);
        let langs_js = langs.iter().map(|l| format!("{l:?}"))
            .collect::<Vec<_>>().join(",");
        format!(r#"
  safe(function(){{
    var LANG = {code:?};
    var LANGS = [{langs_js}];
    try {{ Object.defineProperty(Navigator.prototype, 'language', {{get: function(){{ return LANG; }}, configurable: true}}); }} catch (e) {{}}
    try {{ Object.defineProperty(Navigator.prototype, 'languages', {{get: function(){{ return LANGS.slice(); }}, configurable: true}}); }} catch (e) {{}}
    ['DateTimeFormat','NumberFormat','Collator','PluralRules','RelativeTimeFormat','ListFormat','DisplayNames','Segmenter'].forEach(function(name){{
      try {{
        var Orig = Intl[name];
        if (!Orig) return;
        function Wrapped(locales, opts){{
          return new Orig(locales === undefined ? LANG : locales, opts);
        }}
        Wrapped.prototype = Orig.prototype;
        if (Orig.supportedLocalesOf) Wrapped.supportedLocalesOf = Orig.supportedLocalesOf;
        Intl[name] = Wrapped;
      }} catch (e) {{}}
    }});
  }});"#, code = self.language_code)
    }

    fn navigator_script(&self) -> String {
        let d = self.device;
        let maximum = self.preset == "maximum";
        format!(r#"
  safe(function(){{
    var vals = {{
      platform: {platform:?}, vendor: 'Google Inc.',
      product: 'Gecko', productSub: '20030107',
      appName: 'Netscape', appCodeName: 'Mozilla', vendorSub: '',
      maxTouchPoints: {touch}, pdfViewerEnabled: true, webdriver: false
    }};
    Object.keys(vals).forEach(function(k){{
      try {{ Object.defineProperty(Navigator.prototype, k, {{get: function(){{ return vals[k]; }}, configurable: true}}); }} catch (e) {{}}
    }});
    {maximum_extra}
  }});"#,
            platform = d.platform, touch = d.touch_points,
            maximum_extra = if maximum { r#"
    try { delete Navigator.prototype.gpu; } catch (e) {}
    try {
      if (navigator.storage && navigator.storage.estimate) {
        var est = navigator.storage.estimate.bind(navigator.storage);
        navigator.storage.estimate = function(){
          return est().then(function(r){
            return {usage: r.usage || 0, quota: 10737418240};
          });
        };
      }
    } catch (e) {}"# } else { "" })
    }

    fn location_script(&self) -> String {
        format!(r#"
  safe(function(){{
    var LAT = {lat}, LNG = {lng};
    function position(){{
      return {{ coords: {{ latitude: LAT, longitude: LNG, accuracy: 50,
        altitude: null, altitudeAccuracy: null, heading: null, speed: null }},
        timestamp: Date.now() }};
    }}
    var geo = {{
      getCurrentPosition: function(ok){{ setTimeout(function(){{ ok(position()); }}, 0); }},
      watchPosition: function(ok){{ setTimeout(function(){{ ok(position()); }}, 0); return 1; }},
      clearWatch: function(){{}}
    }};
    try {{ Object.defineProperty(Navigator.prototype, 'geolocation', {{get: function(){{ return geo; }}, configurable: true}}); }} catch (e) {{}}
  }});"#, lat = self.mock_latitude, lng = self.mock_longitude)
    }
}

const CANVAS: &str = r#"
  safe(function(){
    function noise(d){
      for (var i = 0; i < d.data.length; i += 4 * 61) {
        var x = (seed ^ Math.imul(i + 1, 2654435761)) >>> 0;
        d.data[i] = d.data[i] + (x % 3) - 1;
      }
      return d;
    }
    var origGet = CanvasRenderingContext2D.prototype.getImageData;
    CanvasRenderingContext2D.prototype.getImageData = function(){
      return noise(origGet.apply(this, arguments));
    };
    if (window.OffscreenCanvasRenderingContext2D) {
      var origOffGet = OffscreenCanvasRenderingContext2D.prototype.getImageData;
      OffscreenCanvasRenderingContext2D.prototype.getImageData = function(){
        return noise(origOffGet.apply(this, arguments));
      };
    }
    function noisedCopy(src){
      try {
        if (!src.width || !src.height || typeof document === 'undefined') return null;
        var c = document.createElement('canvas');
        c.width = src.width; c.height = src.height;
        var ctx = c.getContext('2d');
        if (!ctx) return null;
        ctx.drawImage(src, 0, 0);
        var d = origGet.call(ctx, 0, 0, c.width, c.height);
        ctx.putImageData(noise(d), 0, 0);
        return c;
      } catch (e) { return null; }
    }
    if (window.HTMLCanvasElement) {
      var origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      HTMLCanvasElement.prototype.toDataURL = function(){
        return origToDataURL.apply(noisedCopy(this) || this, arguments);
      };
      var origToBlob = HTMLCanvasElement.prototype.toBlob;
      if (origToBlob) {
        HTMLCanvasElement.prototype.toBlob = function(){
          return origToBlob.apply(noisedCopy(this) || this, arguments);
        };
      }
    }
    function fixReadPixels(proto){
      if (!proto || !proto.readPixels) return;
      var origRead = proto.readPixels;
      proto.readPixels = function(){
        var r = origRead.apply(this, arguments);
        try {
          var px = arguments[6];
          if (px && px.length && px.BYTES_PER_ELEMENT) {
            var step = px.BYTES_PER_ELEMENT === 1 ? 1 : 0.001;
            for (var i = 0; i < px.length; i += 4 * 61) {
              var x = (seed ^ Math.imul(i + 1, 2654435761)) >>> 0;
              px[i] = px[i] + ((x % 3) - 1) * step;
            }
          }
        } catch (e) {}
        return r;
      };
    }
    if (window.WebGLRenderingContext) fixReadPixels(WebGLRenderingContext.prototype);
    if (window.WebGL2RenderingContext) fixReadPixels(WebGL2RenderingContext.prototype);
  });"#;

const AUDIO: &str = r#"
  safe(function(){
    if (window.AnalyserNode) {
      var P = AnalyserNode.prototype;
      function noiseFloat(a, amt){ for (var i = 0; i < a.length; i++) { a[i] += (rnd() - 0.5) * amt; } }
      function noiseByte(a){ for (var i = 0; i < a.length; i++) { a[i] = Math.max(0, Math.min(255, a[i] + ((rnd() * 3) | 0) - 1)); } }
      if (P.getFloatFrequencyData) { var gf = P.getFloatFrequencyData;
        P.getFloatFrequencyData = function(a){ gf.call(this, a); noiseFloat(a, 0.0002); }; }
      if (P.getFloatTimeDomainData) { var gt = P.getFloatTimeDomainData;
        P.getFloatTimeDomainData = function(a){ gt.call(this, a); noiseFloat(a, 0.0000002); }; }
      if (P.getByteFrequencyData) { var gb = P.getByteFrequencyData;
        P.getByteFrequencyData = function(a){ gb.call(this, a); noiseByte(a); }; }
      if (P.getByteTimeDomainData) { var gbt = P.getByteTimeDomainData;
        P.getByteTimeDomainData = function(a){ gbt.call(this, a); noiseByte(a); }; }
    }
    if (window.OfflineAudioContext) {
      var sr = OfflineAudioContext.prototype.startRendering;
      OfflineAudioContext.prototype.startRendering = function(){
        return sr.call(this).then(function(buf){
          try {
            for (var ch = 0; ch < buf.numberOfChannels; ch++) {
              var d = buf.getChannelData(ch);
              for (var i = 0; i < d.length; i += 997) d[i] += (rnd() - 0.5) * 0.0000001;
            }
          } catch (e) {}
          return buf;
        });
      };
    }
  });"#;

const FONTS: &str = r#"
  safe(function(){
    var allow = ['arial','helvetica','times new roman','courier new','georgia','verdana','segoe ui','roboto','noto sans','inter','system-ui','sans-serif','serif','monospace','cursive','fantasy'];
    function familyOf(font){
      return String(font).replace(/^.*?\d+(\.\d+)?(px|pt|em|rem|%)\s+/, '').split(',')[0].replace(/['"]/g, '').trim().toLowerCase();
    }
    if (document.fonts && document.fonts.check) {
      var check = document.fonts.check.bind(document.fonts);
      document.fonts.check = function(font, text){
        return allow.indexOf(familyOf(font)) >= 0 ? check(font, text) : false;
      };
    }
    function fixMeasure(proto){
      if (!proto || !proto.measureText) return;
      var orig = proto.measureText;
      proto.measureText = function(text){
        try {
          var fam = familyOf(this.font || '');
          if (fam && allow.indexOf(fam) < 0) {
            var saved = this.font;
            this.font = String(saved).replace(/(\d+(\.\d+)?(px|pt|em|rem|%))\s+.*$/, '$1 sans-serif');
            var r = orig.call(this, text);
            this.font = saved;
            return r;
          }
        } catch (e) {}
        return orig.call(this, text);
      };
    }
    if (window.CanvasRenderingContext2D) fixMeasure(CanvasRenderingContext2D.prototype);
    if (window.OffscreenCanvasRenderingContext2D) fixMeasure(OffscreenCanvasRenderingContext2D.prototype);
  });"#;

const BATTERY: &str = r#"
  safe(function(){
    var fake = {
      charging: true, chargingTime: 0, dischargingTime: Infinity, level: 1,
      onchargingchange: null, onchargingtimechange: null,
      ondischargingtimechange: null, onlevelchange: null,
      addEventListener: function(){}, removeEventListener: function(){},
      dispatchEvent: function(){ return true; }
    };
    try { Object.defineProperty(Navigator.prototype, 'getBattery', {value: function(){ return Promise.resolve(fake); }, configurable: true, writable: true}); } catch (e) {}
  });"#;

const HIDE_EXTENSIONS: &str = r#"
  safe(function(){
    function isExt(url){
      return /^(chrome-extension|moz-extension|safari-web-extension):/i.test(String(url || ''));
    }
    if (window.performance && performance.getEntriesByType) {
      var gebt = performance.getEntriesByType.bind(performance);
      performance.getEntriesByType = function(type){
        return gebt(type).filter(function(e){ return !isExt(e.name); });
      };
      var ge = performance.getEntries.bind(performance);
      performance.getEntries = function(){
        return ge().filter(function(e){ return !isExt(e.name); });
      };
      if (performance.getEntriesByName) {
        var gebn = performance.getEntriesByName.bind(performance);
        performance.getEntriesByName = function(name, type){
          return isExt(name) ? [] : gebn(name, type);
        };
      }
    }
    if (window.PerformanceObserver) {
      var OrigPO = PerformanceObserver;
      function WrappedPO(cb){
        return new OrigPO(function(list, obs){
          var entries = list.getEntries().filter(function(e){ return !isExt(e.name); });
          cb({getEntries: function(){ return entries; },
              getEntriesByType: function(t){ return entries.filter(function(e){ return e.entryType === t; }); },
              getEntriesByName: function(n){ return entries.filter(function(e){ return e.name === n; }); }}, obs);
        });
      }
      WrappedPO.prototype = OrigPO.prototype;
      WrappedPO.supportedEntryTypes = OrigPO.supportedEntryTypes;
      window.PerformanceObserver = WrappedPO;
    }
  });"#;

const MEDIA_DEVICES: &str = r#"
  safe(function(){
    if (!navigator.mediaDevices) return;
    var generic = [
      {deviceId: '', groupId: '', kind: 'audioinput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'audioinput',label:''}; }},
      {deviceId: '', groupId: '', kind: 'videoinput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'videoinput',label:''}; }},
      {deviceId: '', groupId: '', kind: 'audiooutput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'audiooutput',label:''}; }}
    ];
    try { navigator.mediaDevices.enumerateDevices = function(){ return Promise.resolve(generic.slice()); }; } catch (e) {}
  });"#;

const SPEECH_VOICES: &str = r#"
  safe(function(){
    if (!window.speechSynthesis) return;
    var generic = [{name: 'Default', lang: 'en-US', 'default': true, localService: true, voiceURI: 'default'}];
    try { speechSynthesis.getVoices = function(){ return generic.slice(); }; } catch (e) {}
  });"#;

const TIMEZONE: &str = r#"
  safe(function(){
    var OrigDTF = Intl.DateTimeFormat;
    var explicit = (typeof WeakSet !== 'undefined') ? new WeakSet() : null;
    function DTF(locales, opts){
      var o = Object.assign({}, opts || {});
      var isDefault = !o.timeZone;
      if (isDefault) o.timeZone = 'UTC';
      var inst = new OrigDTF(locales, o);
      if (!isDefault && explicit) explicit.add(inst);
      return inst;
    }
    DTF.prototype = OrigDTF.prototype;
    DTF.supportedLocalesOf = OrigDTF.supportedLocalesOf;
    Intl.DateTimeFormat = DTF;
    var ro = OrigDTF.prototype.resolvedOptions;
    OrigDTF.prototype.resolvedOptions = function(){
      var o = ro.call(this);
      if (!explicit || !explicit.has(this)) o.timeZone = 'UTC';
      return o;
    };
    var gto = Date.prototype.getTimezoneOffset;
    Date.prototype.getTimezoneOffset = function(){ return 0; };
    var ts = Date.prototype.toString;
    Date.prototype.toString = function(){
      return ts.call(this).replace(/GMT[+-]\d{4}.*$/, 'GMT+0000 (Coordinated Universal Time)');
    };
  });"#;

const LOCATION_BLOCK: &str = r#"
  safe(function(){
    var denied = { code: 1, message: 'User denied Geolocation',
      PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 };
    var geo = {
      getCurrentPosition: function(ok, err){ if (err) setTimeout(function(){ err(denied); }, 0); },
      watchPosition: function(ok, err){ if (err) setTimeout(function(){ err(denied); }, 0); return 1; },
      clearWatch: function(){}
    };
    try { Object.defineProperty(Navigator.prototype, 'geolocation', {get: function(){ return geo; }, configurable: true}); } catch (e) {}
  });"#;

const MOTION_BLOCK: &str = r#"
  safe(function(){
    var ael = window.addEventListener;
    window.addEventListener = function(type){
      if (type === 'devicemotion' || type === 'deviceorientation' ||
          type === 'deviceorientationabsolute') return;
      return ael.apply(window, arguments);
    };
  });"#;

/// Identity self-test probe (Android parity): run in a page, report
/// what sites can read. The shell renders it as a local test page.
pub const SELF_TEST_JS: &str = r#"
(async function(){
  var rows = [];
  function row(k, v){ rows.push([k, String(v)]); }
  row('User agent', navigator.userAgent);
  row('Platform', navigator.platform);
  row('Client hints', navigator.userAgentData
    ? JSON.stringify(navigator.userAgentData.toJSON()) : 'not offered');
  row('Screen', screen.width + 'x' + screen.height + ' @' + window.devicePixelRatio);
  row('Language', navigator.language + ' / ' + (navigator.languages || []).join(', '));
  row('Time zone', Intl.DateTimeFormat().resolvedOptions().timeZone);
  row('Processor cores', navigator.hardwareConcurrency);
  row('Device memory', navigator.deviceMemory === undefined ? 'not offered' : navigator.deviceMemory + ' GB');
  row('Touch points', navigator.maxTouchPoints);
  try {
    var c = document.createElement('canvas'); c.width = 200; c.height = 50;
    var x = c.getContext('2d'); x.font = '14px Arial';
    x.fillText('Oxide identity test', 2, 20);
    row('Canvas hash', c.toDataURL().length + ' chars (reload: length/noise changes)');
  } catch (e) { row('Canvas', 'blocked'); }
  try {
    var gl = document.createElement('canvas').getContext('webgl');
    var dbg = gl.getExtension('WEBGL_debug_renderer_info');
    row('Graphics', gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL));
  } catch (e) { row('Graphics', 'blocked'); }
  if (navigator.getBattery) {
    try { var b = await navigator.getBattery();
      row('Battery', Math.round(b.level * 100) + '% charging=' + b.charging);
    } catch (e) { row('Battery', 'blocked'); }
  } else row('Battery', 'not offered');
  row('Extension traces', performance.getEntries()
    .filter(function(e){ return /extension:/.test(e.name); }).length + ' visible');
  row('Cookies & IP', 'never mocked — cookies work normally, use a VPN/Tor for IP');
  return rows;
})()
"#;

#[cfg(test)]
mod tests {
    use super::*;

    fn extra(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    #[test]
    fn balanced_is_default_and_never_mocks_cookies_ip_network_mouse() {
        let c = IdentityConfig::default();
        assert!(c.enabled && c.canvas && c.webgl && c.device_model);
        assert!(!c.language && !c.timezone_utc);
        let js = c.script("g123");
        for banned in ["document.cookie", "RTCPeerConnection", "mousemove",
                       "__oxide", "connection.effectiveType"] {
            assert!(!js.contains(banned), "script must not touch {banned}");
        }
        assert!(js.contains("g123"));
    }

    #[test]
    fn maximum_preset_turns_everything_on_but_not_location() {
        let pairs = IdentityConfig::preset_pairs("maximum");
        let map: BTreeMap<String, String> = pairs.iter()
            .map(|(k, v)| (k.to_string(), v.to_string())).collect();
        let c = IdentityConfig::from_extra(&map);
        assert!(c.language && c.timezone_utc && c.media_devices
            && c.speech_voices && c.block_motion);
        assert_eq!(c.location_mode, "block"); // untouched default
        assert!(!pairs.iter().any(|(k, _)| *k == "locationMode"));
    }

    #[test]
    fn device_identity_is_consistent() {
        let c = IdentityConfig::from_extra(&extra(&[("identityDeviceId", "pixel_8")]));
        let ua = c.user_agent_override().unwrap();
        assert!(ua.contains("Android 14; Pixel 8") && ua.contains("Mobile"));
        let js = c.script("g");
        assert!(js.contains("Mali-G715") && js.contains("Linux armv8l"));
        assert_eq!(c.resolved_screen(), (412, 915, 2.625));
        let mac = IdentityConfig::from_extra(&extra(&[("identityDeviceId", "macbook_air")]));
        assert!(mac.user_agent_override().unwrap().contains("Macintosh"));
        assert!(mac.script("g").contains("Apple M2"));
    }

    #[test]
    fn custom_screen_and_language() {
        let c = IdentityConfig::from_extra(&extra(&[
            ("identityScreenWidth", "1600"), ("identityScreenHeight", "900"),
            ("identityScreenDpr", "1.25"), ("fpLanguage", "true"),
            ("identityLanguage", "ar-AE"),
        ]));
        assert_eq!(c.resolved_screen(), (1600, 900, 1.25));
        assert_eq!(c.accept_language_override().unwrap(), "ar-AE,en-US;q=0.9,en;q=0.8");
        assert_eq!(LANGUAGES.len(), 68);
    }

    #[test]
    fn fake_location_and_off_state() {
        let c = IdentityConfig::from_extra(&extra(&[
            ("locationMode", "fake"), ("mockLatitude", "25.2048"),
            ("mockLongitude", "55.2708"), ("fingerprintProtection", "false"),
        ]));
        let js = c.script("g");
        assert!(js.contains("25.2048") && js.contains("geolocation"));
        assert!(!js.contains("getBattery")); // fingerprint switches off
        assert!(c.user_agent_override().is_none());
        let ask = IdentityConfig::from_extra(&extra(&[
            ("locationMode", "ask"), ("fingerprintProtection", "false")]));
        assert_eq!(ask.script("g"), "");
    }
}
