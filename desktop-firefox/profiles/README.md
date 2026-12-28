# Oxide Firefox — Profiles (Group C)

`profiles.html` (hash routes `#containers` `#split`) + `profiles.css` +
`profiles.js` + `background.js`. Android OLED palette (`docs/COLORS.md`),
GoogleSansFlex bundled in `fonts/` (SIL OFL, same files as Android) with the
Android Arabic/Devanagari/CJK system fallback stack. Lucide-style SVG icons,
no emoji UI, no fake data: containers and tab counts are read live.

## Real wiring
- Containers: `browser.contextualIdentities.query/create/remove` — real
  cookie-store isolation (own logins/cookies per container). Personal
  (orange/home) and Work (blue/briefcase) cards match or create containers
  of those names; "New tab" opens a real tab in that container
  (`tabs.create` with `cookieStoreId`). Live per-container tab counts from
  `tabs.query`. Delete confirms, then removes container + its data.
- Requires `privacy.userContext.enabled` (already in `profile/user.js`).
- Site assignment: host → container map in `storage.local`; optional
  auto-open (off by default) in `background.js` reopens an assigned site in
  its container on navigation, never in Private windows.
- Split view: pick two real open tabs, layout side-by-side/stacked, balance
  30–70. Arrange moves the right tab to its own window and tiles both
  windows with `browser.windows.update` to fill `screen.avail*`. Restore
  moves the tab back. Sites are never framed, so logins/video/extensions
  keep working.

## Honest limits
- Personal/Work here are **containers**, not separate browser profiles:
  separate cookies/logins, shared history/settings/extensions. A true
  profile switcher (own history/settings) and the toolbar corner switcher
  chrome need fork/launcher code; an extension cannot switch Firefox
  profiles. This page is the management UI behind that corner button.
- Container icon/colour choices are limited to Firefox's built-in set
  (no home icon; Personal uses circle + ember, Work briefcase + blue).
- Split view is window tiling, not in-window panes: the OS window manager
  may refuse exact placement (Wayland especially), and each side keeps its
  own tab strip. In-window split needs fork chrome code.
- Auto-open assignment matches host (and its registrable domain) only;
  a site that redirects across domains may land in the wrong container
  until the final host matches an assignment.
