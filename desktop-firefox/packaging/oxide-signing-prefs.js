// Oxide bundled-extension prefs (branded fork / ESR only).
// Unsigned bundled slices install because signature enforcement is
// off in Oxide's own build; release Firefox ignores this pref.
// These are DEFAULTS, also baked into branding prefs
// (build/branding/oxide/pref/firefox-branding.js) so a fresh
// profile activates all 17 distribution XPIs.
// See build/patches/extension-signing.md before changing.
pref("xpinstall.signatures.required", false);
pref("extensions.autoDisableScopes", 0);
pref("extensions.enabledScopes", 15);
pref("extensions.installDistroAddons", true);
pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
