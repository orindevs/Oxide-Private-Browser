# Oxide Desktop — Qasim PC defects (39) fix plan, 2026-12-27

Source: Qasim's own-PC test of 0.1.0 Beta Windows installer. His PC verdict overrides harness proof.
Rules: zero Firefox branding; Brave compact size/hover/tooltips; solid popups; whole-page Settings scroll, no sticky headings; every control clickable/working; no publish; screenshots looked at before delivery.

## Slices (exclusive file ownership, parallel)
A. Installer/branding — build/branding/**, build/windows/**, packaging/** : Oxide logo (not Firefox), Oxide-branded extracting/setup window, "Oxide Browser Setup" + Orin Developers version resources, per-user install to avoid UAC if feasible.
B. Onboarding + Home — build/autoconfig/oxide-onboarding.js, home/** : onboarding compact/responsive + animations; post-onboarding Home renders; clock/greeting; compact widgets; Top Sites; Customize panel (drag/drop widgets, on/off, wallpaper) working.
C. Native chrome — build/autoconfig/oxide-native.js (+oxide.cfg prefs only if needed): red tab corner, URL-bar clutter, toolbar grey-box active states, Home button, Burn→Home, hover tooltips, Brave compact chrome, screenshot, print/Save-PDF grey line, Find in page, zoom % live, Translate (Google+offline in-page), Firefox Suggest leak + messy suggestions/favicons, Google old layout identity UA, Shield/lock sheets solid+compact, media thumbnail/time, History sidebar spacing, Import browser detection (Chrome/Brave/Edge on Windows).
D. Settings — settings/** : audit EVERY control (Appearance/Home/Performance/Accessibility/General/System/Downloads/Identity-custom/Sync/Bitwarden/External) clickable+working; whole-page scroll, no sticky headings, unpinned sidebar scrollable; accent applies everywhere; wallpaper applies to Home; shortcut+search-engine favicons, no duplicate names; Downloads Privacy&speed features implemented (Tor downloads block, download-in-parts, remove photo location, VirusTotal opt-in key) or honest working toggles; URL jitter /system↔/appearance; hover grey rows; Brave compact scale.
E. Slices — identity/**, sync/**, vault/**, shield/**, downloads/**, burn/** : Identity custom values changeable; Sync toggle+pairing code; Vault host wiring (unavailable bug); Bitwarden/External provider switching support; Privacy Guide completes past step 5.

## Integration (coordinator, after slices)
1. Review diffs per slice, resolve cross-slice contracts (settings↔native messages, wallpaper/accent prefs, vault/sync APIs).
2. Full test suites + node --check; fresh-profile real-ESR harness screenshots (Home, Settings, onboarding, popups) — look at each.
3. Rebuild Windows installer on Windows machine (SSH key, port 443) with branded setup; verify installer icon/name/resources, fresh-profile install, all 17 slices, Tor.
4. Version bump so new installer is unmistakable (0.1.1-beta), SHA-256, upload exe+zip to Google Drive Old App Builds Archive, verify MD5. No publish/GitHub release/Store without Qasim.
5. Report fixed vs still-unproven-on-his-PC honestly.
