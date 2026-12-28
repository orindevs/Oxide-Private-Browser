// Oxide Reader + Translate — slice 8 profile prefs.
// Merge into profile/user.js at integration time (kept separate while
// slices land in parallel). Verify pref names against ESR 153 about:config
// before shipping — Reader/Translations are built into Firefox, we skin
// and set defaults, we do not reimplement Bergamot or Readability.

// Reader View on, narrate (Listen) on
user_pref("reader.parse-on-load.enabled", true);
user_pref("reader.narrate.enabled", true);
// Reader defaults matching the slice-8 UI (dark, serif); user changes win
user_pref("reader.color_scheme", "dark");
user_pref("reader.font_type", "serif");

// Offline Translations (Bergamot) available on-device
user_pref("browser.translations.enable", true);
user_pref("browser.translations.automaticallyPopup", true);
// Google Translate is ON by default in normal windows only (Qasim
// 2026-12-26), only on explicit Translate tap, never a silent
// fallback; translation (either engine) is disabled in Private/Tor
// tabs at the chrome level — that guard is code, not a pref.
user_pref("oxide.translate.google", true);
user_pref("oxide.translate.engine", "google");
