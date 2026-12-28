/* Universal media controls (Qasim 2026-12-27): Chrome-style
   music-note button immediately left of the three-dot menu,
   shown only while a tab in the window has a media session;
   flat popup with artwork/title/seek/prev/play/next/mute/PiP/
   switch and other sessions below. Static wiring checks. */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (name, ok) => {
  console.log((ok ? "PASS " : "FAIL ") + name);
  ok ? pass++ : fail++;
};
const has = (...xs) => xs.every((x) => native.includes(x));

check("music + skip icons exist",
  has('music:', 'skipBack:', 'skipForward:'));
check("button is music note titled Media controls",
  has('icon("music", 19)', 'media.title = "Media controls"'));
check("button anchored immediately left of three-dot menu",
  has("media.nextSibling !== menuBtn",
    "menuBtn.parentNode.insertBefore(media, menuBtn)"));
check("visibility = any media session in window (homeMediaTabs)",
  has("const mediaTabs = homeMediaTabs(win)",
    "const mediaCount = mediaTabs.length",
    'show("oxide-media-btn", vis.media'));
check("never Private/Tor (homeMediaTabs guards)",
  has("if (!win || isPrivate(win)) return []",
    't.getAttribute("oxide-tor") === "true"'));
check("playing state ember, paused monochrome",
  has('#oxide-media-btn.playing{color:var(--ox-accent,#FF6B2B)}',
    'classList.toggle("playing"'));
check("popup flat Chrome sheet 360px",
  has("#oxide-menu-sheet.media-sheet{width:360px",
    'sheet.classList.add("media-sheet")',
    'menuHead(win, sheet, "Media controls", "")'));
check("artwork/title/artist/site from media session probe",
  has("probeHomeMedia(win, null, tab, !probe)",
    "probe.title", "probe.artist", "probe.artwork"));
check("seek bar with times, live honest",
  has('range.setAttribute("aria-label", "Seek")',
    'duration > 0 ? fmt(duration) : "Live"',
    'controlMediaTab(win, tab, "seek"'));
check("prev/play/next wired, prev/next gated on supportedKeys",
  has('"Previous track"', '"Next track"',
    '!keys.includes("previoustrack")',
    '!keys.includes("nexttrack")',
    'ctl.prevTrack()', 'ctl.nextTrack()'));
check("mute/PiP/switch kept",
  has('PageTools.mediaAction(win, tab, "mute")',
    'PageTools.mediaAction(win, tab, "pip")',
    'PageTools.mediaAction(win, tab, "switch")'));
check("other sessions listed below (Also playing)",
  has('"Also playing"', "tabs.length > 1"));
check("live position refresh while open, stops when closed",
  has("sheet.isConnected", "stopTimer()"));
check("empty + off states honest",
  has("Nothing is playing right now",
    "Media controls are off. Turn them on in Settings"));
check("settings toggle renamed, same pref",
  has('"Media controls"',
    '"Music icon beside the menu while a tab plays audio or video"',
    'getBool("oxide.media.nowplaying", true)'));
check("light + obsidian variants",
  has(":root.ox-light #oxide-menu-sheet.media-sheet",
    ":root.ox-obsidian #oxide-menu-sheet.media-sheet"));

check("silent-media probe fallback (hasMedia)",
  has("__oxideMediaState", "hasMedia:!!(m&&m.readyState>0"));
check("probe throttled per tab",
  has("__oxideMediaProbeAt"));

console.log(`\nmedia-controls: ${pass}/${pass + fail} pass`);
process.exit(fail ? 1 : 0);
