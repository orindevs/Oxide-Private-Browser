// Oxide Desktop chrome UI.
// Product wiring: this page runs in a dedicated CEF view; web content
// runs in sibling CEF views. The Rust core injects `window.oxide`
// (capability-scoped IPC) and pushes state via
// `window.oxideOnState(state)`. Without the bridge (plain browser /
// mockup review) it runs on local DEMO state, badged in the tab strip —
// demo data must never ship or be mistaken for real user data.
//
// IPC contract (keep in sync with crates/oxide-core). All methods are
// fire-and-forget; the core is the source of truth and confirms by
// pushing fresh state through oxideOnState. The UI applies optimistic
// local updates so it stays responsive before that push arrives.
//
//   Tabs/navigation:
//     oxide.navigate(tabId, input)   input = raw omnibox text or
//                                    "oxide://home" / "oxide://private"
//     oxide.newTab(kind)             kind = "standard" | "private"
//     oxide.closeTab(id)             oxide.activateTab(id)
//     oxide.back(tabId)  oxide.forward(tabId)  oxide.reload(tabId)
//   Shield:
//     oxide.setShieldLevel(level)    "standard" | "aggressive"
//     oxide.setShieldSite(host, on)
//     oxide.setUblockDefault("on"|"off")  // optional; uBlock is ON by
//                                    // default. Absent = toggle is honest
//                                    // "not in this build yet", never faked.
//     oxide.setTabLayout("top"|"vertical") // optional; tab layout also
//                                    // persists via updateSettings
//                                    // {tabLayout} + localStorage
//   History/bookmarks:
//     oxide.deleteHistoryItem(id)    oxide.clearHistory()
//     oxide.addBookmark({title,url,folder})
//     oxide.updateBookmark(id, {title})  oxide.deleteBookmark(id)
//   Downloads (incl. Getrix handoff):
//     oxide.pauseDownload(id)  oxide.resumeDownload(id)
//     oxide.cancelDownload(id) oxide.retryDownload(id)
//     oxide.openDownload(id)   oxide.showDownloadInFolder(id)
//     oxide.removeDownload(id) oxide.clearCompletedDownloads()
//     oxide.sendDownloadToGetrix(id)
//   Containers/spaces/groups/split/tabs:
//     oxide.createContainer(name, color)  oxide.openContainerTab(containerId)
//     oxide.deleteContainer(containerId)
//     oxide.createSpace(name)  oxide.switchSpace(spaceId)
//     oxide.renameGroup(groupId, name)  oxide.recolorGroup(groupId, color)
//     oxide.setSplitRatio(ratio)        // 0.2–0.8, left pane share
//     oxide.sleepTab(tabId)
//   Reader/translate/vault/extensions/LAN sync:
//     oxide.openReader()                 // active tab
//     oxide.translatePage(targetLang)    // active tab; engine via settings
//     oxide.vaultCreate(masterPassword)  oxide.vaultUnlock(masterPassword)
//     oxide.vaultLock()  oxide.vaultAddLogin(site, username, password)
//     oxide.extensionInstall(idOrStoreUrl)
//     oxide.extensionToggle(extensionId, enabled)
//     oxide.extensionRemove(extensionId)
//     oxide.syncGenerate()  oxide.syncExport(phrase)  oxide.syncImport(phrase)
//   Core-state surfaces (all optional; absent state = graceful empty/
//   "not reported yet" UI, absent method = honest notice, never faked):
//     oxide.permissionDecision(id, "allow"|"block", remember:boolean)
//     oxide.downloadMedia(url)
//     oxide.syncPairStart()  oxide.syncPairJoin(code)  oxide.syncDiscover()
//     oxide.vaultAutofill()          // active tab; core picks the login
//     oxide.bergamotInstall(packId)  oxide.bergamotRemove(packId)
//     oxide.shieldListToggle(listId, enabled:boolean)
//     oxide.makeDefaultBrowser()
//   Side panel / reading list / notes / tab audio (all optional;
//   absent = the UI feature still works from local storage where it
//   honestly can, and says so where it cannot — never faked):
//     oxide.toggleSidePanel(open, section) // core-hosted side view;
//                                    // absent in mode=chrome = the
//                                    // oxide://sidepanel page instead
//     oxide.muteTab(tabId, muted)    // absent = honest notice, the
//                                    // tab icon does not pretend
//     oxide.readingListAdd(item)  oxide.readingListRemove(id)
//     oxide.notesSave(note)       oxide.notesDelete(id)
//   Reading list, notes/clippings, pinned Home shortcuts, hidden
//   Top Sites and hidden toolbar buttons persist in localStorage
//   (shared chrome/content origin, same pattern as tabLayout) and
//   toolbar choices also mirror via updateSettings({toolbarHidden}).
//   Core may push state.readingList / state.notes to take over, and
//   tabs may gain {audible, muted, memoryBytes|memoryMB, thumbnail}
//   for the mute button + hover preview (absent = "not reported").
//   Settings/onboarding/import:
//     oxide.updateSettings(patch)    oxide.resetSettings()
//     oxide.completeOnboarding(choices)  // incl. {skipped:true}
//     oxide.startImport(sourceId, {bookmarks,history,searchEngine,passwords})
//     oxide.cancelImport()
//
//   oxideOnState(state) — partial state is merged over the current
//   state, so the core may push only what changed:
//   {
//     version?: string,
//     tabs: [{id, kind:"standard"|"private", title, url, blocked}],
//     activeId,
//     shield: {level, blockedWeek, trackersWeek, weekBars?: number[7],
//              siteOverrides?: {host: boolean},
//              ublockDefault?: "on"|"off"|"never"|boolean,
    //              // "never"/absent = not chosen yet, uBlock wanted (ON)
//              ublockInstalled?: boolean, // absent = not reported yet
//              standDown?: boolean, // Shield yielded blocking to uBlock
//              lists?, listsUpdatedMs?, updateStatus?},
//     tabs: [..., {blockedAds?, blockedTrackers?, blockedScripts?}],
//     history:   [{id, title, url, visitedAt}],      // ms epoch or ISO
//     bookmarks: [{id, title, url, folder, addedAt}],
//     downloads: [{id, filename, url, size, received, // bytes
//                  status:"downloading"|"paused"|"complete"|"failed"|"cancelled",
//                  handoff:"oxide"|"getrix", startedAt}],
//     settings: {theme:"dark"|"light"|"system", startup:"home"|"restore",
//                searchEngine:"duckduckgo"|"brave"|"startpage",
//                showHomeButton, shieldLevel, blockThirdPartyCookies,
//                globalPrivacyControl, clearOnExit, downloadDir,
//                askDownloadLocation, sendDownloadsToGetrix,
//                tabLayout:"top"|"vertical", ublockDefault:"on"|"off"},
//     onboarding: {completed: boolean},
//     // Planned Phase-2 fields — every one optional; the UI renders a
//     // graceful empty state until the core pushes them:
//     containers: [{id, name, color}],   // tabs gain containerId
//     tabs: [..., {containerId, spaceId, sleeping, loading, favicon?,
//                   pageLang, readerAvailable, loginForm}],
//     spaces: [{id, name, color}], activeSpace,
//     split: {left, right, ratio} | null,
//     reader: {available, title, byline, paragraphs:[string]} | null,
//     translate: {detected, target, status} | null,
//     vault: {exists, unlocked, items:[{id, site, username, masked}]},
//     extensions: [{id, name, version, description, enabled, permissions[],
//                   risk?, source?, icon?}], // icon = data: URI (manifest/CRX)
//     favicons: {host: "data:image/..."} — core-fetched, locally cached
//                   site icons (never a third-party favicon service);
//                   tabs may also carry favicon (same data: URI).
//     webStore: {status, detail} | null, // absent = install not persisting yet
//     bergamotPacks: [{pair|name, status, size?}] | null, // absent = no packs
//     translate: {from,to,text,coverage,engine} (core glossary stopgap) or
//                {detected,target,status,packs?}
//     sync: {phraseSet, lastExportMs} (core today: encrypted bundle file
//            export/import; same-Wi-Fi transport not wired) or the planned
//            {enabled, phrase, peers:[{name, kind}], lastSyncAt, status},
//     import: {status:"idle"|"running"|"complete"|"failed", progress:0-100,
//              message, sources:[{id,name,detail,available}]},
//     // Core-state surfaces — every field optional, pushed only when
//     // the core supports it; the UI never invents values for them:
//     permissionPrompt: {id, origin, kind, label?} | null,
//              // kind: camera|microphone|location|notifications|
//              // clipboard|midi|usb|serial|bluetooth|… (label wins)
//     mediaItems: [{url, title?, kind?:"video"|"audio"|"image",
//                   format?, quality?, size?, duration?}] | undefined,
//              // undefined = not reported; [] = none on this page.
//              // Plain URL strings are also accepted.
//     sync: {..., status?, peers?:[{id?, name, kind?, status?,
//              lastSeenMs?}], pairCode?, discovering?, error?},
//     vault: {..., autofill?: {available?, status?, site?,
//              username?, count?}}  // or top-level vaultAutofill
//     bergamot: {status?, packs:[{id?, pair?, name?, from?, to?,
//              status:"installed"|"available"|"downloading"|
//              "removing"|"error", size?, progress?}]},
//              // legacy bergamotPacks / translate.packs still read
//     shieldLists: [{id, name, description?, category?, rules?,
//              enabled, updatedMs?}] | undefined,
//     defaultBrowser: boolean | {isDefault?, status?, name?,
//              canSet?} | undefined,
//   }
//
// Internal screens (history/bookmarks/downloads/settings/import/
// extensions, plus menu/shield) are panels over the content area, not
// tabs: opening one never mutates core-owned tab state, and closing
// returns to the page. Typing oxide://history (etc.) in the omnibox
// opens the same panel.
//
// View modes (?mode=...): the product loads this page twice —
// mode=chrome in the slim top BrowserView (tab strip + toolbar only;
// menu/shield/downloads buttons navigate the active tab to the
// matching oxide:// page instead of opening a clipped popover/panel)
// and mode=home|private|onboarding|history|bookmarks|downloads|
// settings|import|extensions|menu|shield|privacy in the content view (chrome
// header hidden, that screen shown). No mode = combined page for
// demo/design review.
//
// Bridge timing: window.oxide may be injected after load. The UI
// polls for it briefly, re-checks on every oxideOnState push and on
// every action, and adopts it whenever it appears (purging demo data).
// Demo state is used ONLY when there is no bridge AND the page was
// not mode-served; mode-served pages wait empty for the bridge.
"use strict";

const MODE = new URLSearchParams(location.search).get("mode") || "";
let bridge = window.oxide || null;
let DEMO = !bridge && !MODE; // demo only: no bridge AND not mode-served
let statePushed = false;
const $ = (s) => document.querySelector(s);
const SEARCH_ENGINES = {
  duckduckgo: "https://duckduckgo.com/?q=",
  brave: "https://search.brave.com/search?q=",
  startpage: "https://www.startpage.com/sp/search?query=",
  google: "https://www.google.com/search?q=",
  bing: "https://www.bing.com/search?q=",
  searxng: "https://searx.be/search?q=",
};
const DEFAULT_SETTINGS = {
  theme: "dark", startup: "restore", searchEngine: "duckduckgo",
  showHomeButton: true, shieldLevel: "standard", homepage: "oxide://home",
  blockThirdPartyCookies: true, globalPrivacyControl: true, doNotTrack: false,
  clearOnExit: false, clearDownloadsOnExit: false, clearCookiesOnExit: false,
  downloadDir: "~/Downloads",
  askDownloadLocation: false, sendDownloadsToGetrix: false,
  getrixExtensionEnabled: true, // bundled Getrix extension, default ON
  translateProvider: "google", // Google default (product decision); Bergamot = local privacy choice
  tabLayout: "top", // "vertical" = left tab rail (persisted, see below)
  ublockDefault: "on", // uBlock Origin on by default (product decision)
  // Phase 8 settings expansion (Android parity + desktop breadth).
  checkDefaultBrowser: true, language: "en",
  customSearchUrl: "", searchSuggestions: true,
  glassIntensity: "subtle", showBookmarksBar: true,
  fontSize: 16, defaultZoom: 100,
  warnCloseMultipleTabs: true, tabSleeping: false, tabSleepAfterMinutes: 30,
  httpsOnly: true, cosmeticFiltering: true, cookieConsentAutoReject: true,
  phishingProtection: true, dohProvider: "quad9", dohCustomUrl: "",
  torPrewarm: false, fingerprintProtection: true,
  // Identity Shield (Android parity): Balanced default.
  identityPreset: "balanced", identityDeviceId: "windows_laptop",
  identityScreenWidth: 0, identityScreenHeight: 0, identityScreenDpr: 0,
  identityLanguage: "en-US",
  fpCanvas: true, fpWebgl: true, fpAudio: true, fpFonts: true,
  fpHardware: true, fpTimezoneUtc: false, fpDeviceModel: true,
  fpScreen: true, fpLanguage: false, fpBattery: true,
  fpHideExtensions: true, fpNavigator: true, fpMediaDevices: false,
  fpSpeechVoices: false, blockMotionSensors: false,
  locationMode: "block", mockLatitude: 47.3769, mockLongitude: 8.5417,
  webrtcPolicy: "default_public_only",
  siteNotifications: "ask", siteCamera: "ask", siteMicrophone: "ask",
  siteLocation: "ask", sitePopups: "block", mediaAutoplay: false,
  pwnedPasswordCheck: false, extensionsInPrivate: false,
  reduceMotion: false, historyRetentionDays: 0,
  toolbarHidden: "", // csv of hidden toolbar data-act ids
  developerMode: false, pinnedExtensions: "",
  hardwareAcceleration: true, backgroundRunning: false,
  proxyMode: "system", proxyServer: "", proxyBypass: "",
  preloadPages: true, energySaver: false,
  acceptLanguages: "", spellcheckEnabled: true, spellcheckLanguages: "",
  offerSavePasswords: true, autofillPasswords: true,
  siteJavascript: "allow", siteImages: "allow",
  siteClipboard: "ask", siteAutoDownloads: "ask",
  profileName: "Default", profiles: "Default",
};
const IMPORT_SOURCES = [
  { id: "chrome", name: "Google Chrome", detail: "Bookmarks, history and more", available: null },
  { id: "firefox", name: "Mozilla Firefox", detail: "Bookmarks, history and more", available: null },
  { id: "brave", name: "Brave", detail: "Bookmarks, history and more", available: null },
  { id: "edge", name: "Microsoft Edge", detail: "Bookmarks, history and more", available: null },
  { id: "html", name: "Bookmarks HTML file", detail: "A file exported from any browser", available: null },
];

function demoState() {
  const now = Date.now(), H = 3600e3, D = 24 * H;
  return {
    version: "demo",
    tabs: [
      { id: 1, kind: "standard", title: "Home", url: "oxide://home", blocked: 0, spaceId: "main" },
      { id: 2, kind: "standard", title: "Example Domain", url: "https://example.com", blocked: 12, pageLang: "en", readerAvailable: true, blockedAds: 5, blockedTrackers: 7, group: 1, containerId: "work", spaceId: "main", audible: true },
      { id: 3, kind: "private", title: "Private", url: "oxide://private", blocked: 0, spaceId: "main" },
      { id: 4, kind: "standard", title: "Wikipedia", url: "https://www.wikipedia.org", blocked: 3, spaceId: "research", sleeping: true },
    ],
    containers: [
      { id: "work", name: "Work", color: "sky" },
      { id: "banking", name: "Banking", color: "sage" },
      { id: "personal", name: "Personal", color: "amber" },
    ],
    spaces: [
      { id: "main", name: "Main", color: "amber" },
      { id: "work", name: "Work", color: "sky" },
      { id: "research", name: "Research", color: "violet" },
    ],
    activeSpace: "main",
    reader: { available: true, title: "Example Domain", byline: "example.com · demo reader content",
      paragraphs: [
        "This domain is for use in illustrative examples in documents. You may use this domain in literature without prior coordination or asking for permission.",
        "Reader view strips navigation, ads and clutter so the article itself is easy to read — larger type, comfortable line length, nothing moving.",
        "In the product the core extracts the article locally; no page content is sent anywhere to build this view."] },
    translate: { detected: "English", target: "es", status: "idle" },
    vault: { exists: true, unlocked: false, items: [
      { id: "v1", site: "github.com", username: "q••••@example.com", masked: true },
      { id: "v2", site: "example-bank.com", username: "••••••42", masked: true },
    ] },
    extensions: [
      { id: "cjpalhdlnbpafiamejdnhcphjbkeiagm", name: "uBlock Origin", version: "1.61.0",
        description: "Efficient blocker. Easy on CPU and memory.", enabled: true,
        permissions: ["Read and change data on all sites"], source: "webstore", hostPermissions: ["<all_urls>"], siteAccess: "all" },
      { id: "demo-getrix", name: "Getrix", version: "0.1.0", source: "bundled", bundled: true,
        description: "Send downloads to the Getrix app.", enabled: true,
        permissions: ["downloads", "nativeMessaging"], hostPermissions: ["<all_urls>"], siteAccess: "all" },
      { id: "demo-dark-reader", name: "Dark Reader", version: "4.9.96",
        description: "Dark mode for every website.", enabled: false,
        permissions: ["Read and change data on all sites"], source: "unpacked", hostPermissions: ["<all_urls>"], siteAccess: "click" },
    ],
    mediaSession: null, // Home shows real media only, even in demo
    sync: { enabled: false, phrase: "", peers: [], lastSyncAt: null, status: "off" },
    activeId: 1,
    groups: [{ id: 1, name: "Research", color: "sky", collapsed: false }],
    split: null,
    shield: { level: "standard", blockedWeek: 1284, trackersWeek: 342,
              weekBars: [42, 68, 55, 90, 74, 120, 96], siteOverrides: {},
              ublockDefault: "on", ublockInstalled: true, standDown: true,
              lists: 12, listsUpdatedMs: now - 5 * H, updateStatus: "up to date" },
    history: [
      { id: 11, title: "Example Domain", url: "https://example.com", visitedAt: now - 20 * 60e3 },
      { id: 12, title: "Wikipedia — the free encyclopedia", url: "https://www.wikipedia.org", visitedAt: now - 2 * H },
      { id: 13, title: "GitHub", url: "https://github.com", visitedAt: now - 26 * H },
      { id: 14, title: "BBC News", url: "https://www.bbc.com/news", visitedAt: now - 3 * D },
    ],
    bookmarks: [
      { id: 21, title: "Wikipedia", url: "https://www.wikipedia.org", folder: "Bookmarks", addedAt: now - 9 * D },
      { id: 22, title: "GitHub", url: "https://github.com", folder: "Work", addedAt: now - 8 * D },
      { id: 23, title: "Example Domain", url: "https://example.com", folder: "Bookmarks", addedAt: now - 7 * D },
    ],
    downloads: [
      { id: 31, filename: "oxide-notes.pdf", url: "https://example.com/oxide-notes.pdf",
        size: 4_800_000, received: 2_976_000, status: "downloading", handoff: "oxide", startedAt: now - 5 * 60e3 },
      { id: 32, filename: "wallpaper-ember.jpg", url: "https://example.com/wallpaper-ember.jpg",
        size: 2_100_000, received: 2_100_000, status: "complete", handoff: "getrix", startedAt: now - 2 * H },
      { id: 33, filename: "archive.zip", url: "https://example.com/archive.zip",
        size: 96_000_000, received: 12_000_000, status: "failed", handoff: "oxide", startedAt: now - D },
    ],
    settings: { ...DEFAULT_SETTINGS },
    // Demo opens on Home; onboarding is reachable via Menu → Replay
    // onboarding. The real core pushes completed:false on first run.
    onboarding: { completed: true },
    import: { status: "idle", progress: 0, message: "",
      sources: IMPORT_SOURCES.map((s) => ({ ...s, available: s.id !== "edge" })) },
  };
}
function bridgeState() {
  // Bridge present: no invented user data. Core pushes real state;
  // onboarding stays hidden until the core says it is incomplete.
  return {
    version: "", activeId: 1,
    tabs: [{ id: 1, kind: MODE === "private" ? "private" : "standard",
             title: MODE === "private" ? "Private" : "Home",
             url: MODE && MODE !== "chrome" ? `oxide://${MODE}` : "oxide://home",
             blocked: 0 }],
    shield: { level: "standard", blockedWeek: null, trackersWeek: null, weekBars: [], siteOverrides: {} },
    history: [], bookmarks: [], downloads: [], groups: [], split: null,
    containers: [], spaces: [], activeSpace: null, reader: null, translate: null,
    vault: { exists: false, unlocked: false, items: [] }, extensions: [],
    sync: { enabled: false, phrase: "", peers: [], lastSyncAt: null, status: "off" },
    settings: { ...DEFAULT_SETTINGS },
    onboarding: { completed: true },
    import: { status: "idle", progress: 0, message: "", sources: IMPORT_SOURCES },
  };
}
let state = DEMO ? demoState() : bridgeState();

// ---- local UI collections/prefs (localStorage, shared origin) ----
// Reading list, notes, Home pins and toolbar choices are UI-owned
// until/unless the core pushes its own copies (see contract above).
const READING_KEY = "oxide.readingList.v1";
const NOTES_KEY = "oxide.notes.v1";
const NTP_KEY = "oxide.ntpShortcuts.v1";
const CUSTOM_WALLPAPER_KEY = "oxide.customWallpaper.v1";
const TOOLBAR_KEY = "oxide.toolbarHidden.v1";
const SIDE_PANEL_KEY = "oxide.sidePanel.v1";
function loadJSON(key, fallback) {
  try {
    const raw = localStorage.getItem(key);
    return raw == null ? fallback : JSON.parse(raw);
  } catch { return fallback; }
}
function saveJSON(key, value) {
  try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* private mode */ }
}
const DEFAULT_PINS = [
  { title: "YouTube", url: "https://youtube.com" },
  { title: "GitHub", url: "https://github.com" },
  { title: "X", url: "https://x.com" },
  { title: "Figma", url: "https://figma.com" },
  { title: "Reddit", url: "https://reddit.com" },
  { title: "Twitch", url: "https://twitch.tv" },
  { title: "Notion", url: "https://notion.so" },
  { title: "Linear", url: "https://linear.app" },
];
// Bundled shortcut logos: crisp vector brand marks shipped in
// ui/assets/shortcuts/ (transparent, one consistent optical box in
// CSS) so default pins show real logos with zero network requests
// and no blurry upscaled raster crops. User pins to these hosts get
// them too; any other pin uses the core-cached favicon, then a
// letter tile.
const PIN_LOGOS = {
  "youtube.com": "youtube", "github.com": "github", "x.com": "x",
  "twitter.com": "x", "figma.com": "figma", "reddit.com": "reddit",
  "twitch.tv": "twitch", "notion.so": "notion", "notion.com": "notion",
  "linear.app": "linear",
};
function pinLogo(url) {
  const host = hostOf(url).replace(/^www\./, "");
  return PIN_LOGOS[host] ? `assets/shortcuts/${PIN_LOGOS[host]}.svg` : "";
}
// Home shows real data only: real clock/date, the user's own (or
// clearly default) shortcuts, and honest empty widget states. No
// seeded/demo weather, focus, media or greeting values anywhere.
function loadReadingList() {
  const list = loadJSON(READING_KEY, null);
  if (Array.isArray(list)) return list;
  // Demo-only seed so the surface is reviewable without a bridge.
  return DEMO ? [
    { id: "demo-r1", title: "Example Domain (demo)", url: "https://example.com",
      addedAt: Date.now() - 3600e3, read: false },
    { id: "demo-r2", title: "Wikipedia (demo)", url: "https://www.wikipedia.org",
      addedAt: Date.now() - 86400e3, read: true },
  ] : [];
}
function loadNotes() {
  const list = loadJSON(NOTES_KEY, null);
  if (Array.isArray(list)) return list;
  return DEMO ? [{ id: "demo-n1", text: "Demo note — notes stay on this device.",
    title: "", url: "", createdAt: Date.now() - 3600e3 }] : [];
}
// Inbuilt calm HD wallpapers (bundled WebP, no network) + the user's
// own uploaded photo ("custom", stored only in this profile).
const WALLPAPER_DEFS = [
  { id: "ember", name: "Ember Hills", src: "assets/ember-hills.webp",
    thumb: "assets/wallpapers/thumbs/ember-hills.webp" },
  { id: "misty-lake", name: "Misty Lake", src: "assets/wallpapers/misty-lake.webp",
    thumb: "assets/wallpapers/thumbs/misty-lake.webp" },
  { id: "ocean-twilight", name: "Ocean Twilight", src: "assets/wallpapers/ocean-twilight.webp",
    thumb: "assets/wallpapers/thumbs/ocean-twilight.webp" },
  { id: "lavender-valley", name: "Lavender Valley", src: "assets/wallpapers/lavender-valley.webp",
    thumb: "assets/wallpapers/thumbs/lavender-valley.webp" },
  { id: "desert-stars", name: "Desert Stars", src: "assets/wallpapers/desert-stars.webp",
    thumb: "assets/wallpapers/thumbs/desert-stars.webp" },
];
const WALLPAPERS = [...WALLPAPER_DEFS.map((w) => w.id), "custom"];
// Old CSS-scene choices migrate to the nearest photo scene.
const LEGACY_WALLPAPERS = { dusk: "ocean-twilight", midnight: "desert-stars",
  dawn: "lavender-valley", plain: "ember" };
function loadCustomWallpaper() {
  const v = loadJSON(CUSTOM_WALLPAPER_KEY, null);
  return v && typeof v.dataUrl === "string" &&
    /^data:image\/(webp|jpeg|png);base64,/.test(v.dataUrl)
    ? { name: String(v.name || "Your photo").slice(0, 60), dataUrl: v.dataUrl }
    : null;
}
const HOME_WIDGETS = [
  ["clock", "Clock", "sun"], ["greeting", "Greeting", "sparkle"],
  ["date", "Date", "calendar"], ["search", "Search bar", "search"],
  ["shortcuts", "Shortcuts", "pin"],
  ["weather", "Weather widget", "moon"], ["focus", "Focus widget", "target"],
  ["nowPlaying", "Now Playing widget", "music"], ["topSites", "Top sites", "history"],
];
function defaultHomeWidgets() {
  // Concept layout by default; Top Sites stays available in Customize.
  return { clock: true, greeting: true, date: true, search: true,
           shortcuts: true, weather: true, focus: true,
           nowPlaying: true, topSites: false };
}
function loadNtp() {
  const v = loadJSON(NTP_KEY, null);
  if (v && Array.isArray(v.pinned)) {
    const widgets = { ...defaultHomeWidgets(), ...(v.widgets || {}) };
    // Clock used to cover greeting+date: keep them off if it was off.
    if (v.widgets && v.widgets.clock === false &&
        v.widgets.greeting === undefined) {
      widgets.greeting = false; widgets.date = false;
    }
    let wallpaper = LEGACY_WALLPAPERS[v.wallpaper] || v.wallpaper;
    if (!WALLPAPERS.includes(wallpaper) ||
        (wallpaper === "custom" && !loadCustomWallpaper()))
      wallpaper = "ember";
    return { pinned: v.pinned,
      hiddenTop: Array.isArray(v.hiddenTop) ? v.hiddenTop : [],
      wallpaper, widgets,
      weatherLocation: v.weatherLocation || "" };
  }
  return { pinned: DEFAULT_PINS.map((x) => ({ ...x })), hiddenTop: [],
    wallpaper: "ember", widgets: defaultHomeWidgets() };
}

// Local UI state (never sent over IPC except as explicit choices).
const ui = {
  panel: null, // history|bookmarks|downloads|settings|import|extensions
  historyQuery: "", bookmarksQuery: "", bookmarkFolder: "All",
  editingBookmarkId: null, armed: {}, // two-step destructive confirms
  importStep: 1, importSource: null, importTimer: null,
  onboardingOpen: MODE === "onboarding", obStep: 1, lastNotice: null,
  paletteOpen: MODE === "palette", paletteQuery: "", paletteSel: 0,
  extensionsQuery: "", vaultQuery: "", containerColor: "sky", extDetailsId: null, extPathMode: "load",
  readerFont: 18, readerSerif: true, readerWide: false,
  groupEditId: null, syncRevealed: false, seenTabs: new Set(), sig: {},
  closed: [], zoom: {}, bookmarksBar: false, findOpen: false,
  shortcutsQuery: "",
  omniSel: -1, omniItems: [], // omnibox switch-to-tab suggestions
  dlBubbleOpen: false, dlBubbleAuto: false, dlBubbleTimer: null,
  dlSeenIds: null, dlStatus: null, dlUnseenDone: new Set(),
  mediaOpen: false, permPromptId: null, permReturn: null,
  syncJoinCode: "", defaultBrowserBusy: false,
  sidePanelOpen: MODE === "sidepanel",
  sideSection: (loadJSON(SIDE_PANEL_KEY, {}) || {}).section || "bookmarks",
  readingList: loadReadingList(), notes: loadNotes(), ntp: loadNtp(),
  focus: null,
  tabPreviewTimer: null, tabPreviewId: null,
  obChoices: { shieldLevel: "standard", theme: "dark", searchEngine: "duckduckgo", importAfter: false,
    ublock: true, profileName: "", translateProvider: "google", sync: false },
};
let nextLocalId = 1000;
const PANELS = ["history", "bookmarks", "downloads", "settings", "import",
                "extensions", "menu", "shield", "containers", "spaces",
                "groups", "split", "reader", "translate", "vault", "palette",
                "shortcuts", "media", "reading", "notes", "sidepanel", "privacy"];
if (PANELS.includes(MODE)) ui.panel = MODE;
document.body.classList.toggle("mode-chrome", MODE === "chrome");
document.body.classList.toggle("content-mode", !!MODE && MODE !== "chrome" && MODE !== "share");
document.body.classList.toggle("mode-sidepanel", MODE === "sidepanel");

// ---- tab layout (top strip vs vertical rail) ----
// Persisted three ways, in precedence order: core-pushed
// settings.tabLayout, then localStorage (shared by the chrome/content
// CEF views on the same origin), then the "top" default. Toggling also
// reports through updateSettings({tabLayout}) and the optional
// setTabLayout bridge method so the core can resize its views; the
// slim mode=chrome view cannot host a rail until it does, so there the
// choice is saved + announced rather than clipped (see README).
const TAB_LAYOUT_KEY = "oxide.tabLayout";
function storedTabLayout() {
  try {
    const v = localStorage.getItem(TAB_LAYOUT_KEY);
    return v === "vertical" || v === "top" ? v : null;
  } catch { return null; }
}
function tabLayout() {
  const fromSettings = state.settings && state.settings.tabLayout;
  if (fromSettings === "vertical" || fromSettings === "top")
    return fromSettings;
  return storedTabLayout() || "top";
}
function applyTabLayout() {
  const vertical = tabLayout() === "vertical";
  document.body.classList.toggle("tabs-vertical", vertical);
  const strip = $("#tabstrip");
  if (strip) strip.setAttribute("aria-orientation",
    vertical && MODE !== "chrome" ? "vertical" : "horizontal");
  const btn = $("#tab-layout-btn");
  if (btn) {
    btn.setAttribute("aria-pressed", String(vertical));
    btn.title = vertical ? "Tabs on top" : "Vertical tabs";
    btn.setAttribute("aria-label", btn.title);
    const use = btn.querySelector("use");
    if (use) use.setAttribute("href", vertical ? "#i-panel-top" : "#i-panel-left");
  }
  syncSeg("set-tab-layout", "tabLayout", vertical ? "vertical" : "top");
  updateTabOverflow();
}
function setTabLayout(layout) {
  layout = layout === "vertical" ? "vertical" : "top";
  state.settings.tabLayout = layout;
  try { localStorage.setItem(TAB_LAYOUT_KEY, layout); } catch { /* private mode */ }
  call("setTabLayout", layout); // optional core hook; absent is fine
  call("updateSettings", { tabLayout: layout });
  ui.sig.tabs = null; // rail reflows every tab; rebuild once
  applyTabLayout();
  renderMenu(); // menu label flips Top/Vertical
  render();
  announce(layout === "vertical" ? "Vertical tabs on" : "Tabs on top");
  if (MODE === "chrome")
    showNotice("Tab layout saved. The rail appears once the core " +
      "gives the chrome view a sidebar — this build's chrome is a top strip.");
}
function toggleTabLayout() {
  setTabLayout(tabLayout() === "vertical" ? "top" : "vertical");
}

// Adopt a bridge injected after load; purge demo data when it appears.
function adoptBridge() {
  if (bridge || !window.oxide) return false;
  bridge = window.oxide;
  if (DEMO) {
    DEMO = false; state = bridgeState();
    ui.readingList = loadReadingList(); ui.notes = loadNotes();
    ui.sig.side = null; ui.sig.ntp = null;
    if (PANELS.includes(MODE)) ui.panel = MODE;
  }
  render();
  return true;
}
if (!bridge) {
  const started = Date.now();
  const poll = setInterval(() => {
    if (adoptBridge() || Date.now() - started > 60000) clearInterval(poll);
  }, 250);
}

function call(name, ...args) {
  adoptBridge();
  if (bridge && typeof bridge[name] === "function") { bridge[name](...args); return true; }
  return false;
}
function el(tag, cls, text) {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (text != null) n.textContent = text;
  return n;
}
function hostOf(url) { try { return new URL(url).hostname; } catch { return ""; } }
// Lucide-style inline SVG icon from the sprite in index.html.
function icon(name, cls) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("class", "icon" + (cls ? " " + cls : ""));
  svg.setAttribute("aria-hidden", "true");
  const use = document.createElementNS("http://www.w3.org/2000/svg", "use");
  use.setAttribute("href", "#i-" + name);
  svg.appendChild(use);
  return svg;
}
const COLOR_HEX = { amber: "#ff6b2b", ember: "#f0783c", sage: "#96c88c",
  sky: "#6eb4f0", violet: "#b496f0", rose: "#f08ca0" };
function colorHex(c) { return COLOR_HEX[c] || c || COLOR_HEX.amber; }
// Signature cache: state polls arrive every ~700ms; rebuilding lists/tabs
// each time would replay animations and steal hover/focus. Skip if same.
function sigChanged(key, value) {
  const v = JSON.stringify(value);
  if (ui.sig[key] === v) return false;
  ui.sig[key] = v; return true;
}
// Accessibility helpers: remember where focus was so Esc/close can
// return it there, and announce async changes to screen readers.
function rememberFocus(slot) {
  const a = document.activeElement;
  if (a && a !== document.body && a.getClientRects().length) ui[slot] = a;
}
function restoreFocus(slot) {
  const a = ui[slot]; ui[slot] = null;
  if (a && a.isConnected && a.getClientRects().length) { a.focus(); return true; }
  return false;
}
function announce(msg) {
  const live = $("#a11y-live");
  if (!live) return;
  live.textContent = "";
  requestAnimationFrame(() => { live.textContent = msg; });
}
function focusablesIn(root) {
  return [...root.querySelectorAll(
    'button:not([disabled]),input:not([disabled]),select,textarea,' +
    'a[href],[tabindex]:not([tabindex="-1"])')]
    .filter((n) => !n.hidden && n.getClientRects().length);
}
// Trap Tab inside a modal surface (palette / onboarding / panel while
// focus is inside it). Returns true when the key was consumed.
function trapTab(e, root) {
  const items = focusablesIn(root);
  if (!items.length) return false;
  const first = items[0], last = items[items.length - 1];
  const inside = items.includes(document.activeElement);
  if (e.shiftKey && (!inside || document.activeElement === first)) {
    e.preventDefault(); last.focus();
  } else if (!e.shiftKey && (!inside || document.activeElement === last)) {
    e.preventDefault(); first.focus();
  }
  else return false;
  return true;
}
function showNotice(msg) {
  ui.lastNotice = msg;
  const n = $("#notice");
  // Clear first so the aria-live region re-announces even a repeat.
  n.hidden = false; n.textContent = "";
  requestAnimationFrame(() => { n.textContent = msg; });
  clearTimeout(ui.noticeTimer);
  ui.noticeTimer = setTimeout(() => { n.hidden = true; }, 6000);
}
// New Phase-2 actions: optimistic locally only in demo or when the bridge
// actually accepted the call — never fake success in the product.
function sentOrDemo(sent, what) {
  if (sent || DEMO) return true;
  showNotice(`${what} isn't available in this build yet.`);
  return false;
}
// Site icon from the core cache (state.favicons, host -> data: URI).
// The chrome UI never fetches favicons itself: no third-party favicon
// service, no request to a site just because it sits in history or
// bookmarks. The core fetches the icon the page itself declares (CEF
// on_favicon_urlchange) once, caches it locally, and pushes data:
// URIs. Letter tile is the fallback everywhere.
function cachedFavicon(url) {
  const host = hostOf(url);
  if (!host || !state.favicons) return "";
  // Pins/bookmarks often use the bare host while the tab (and cache)
  // landed on www. — and vice versa.
  const uri = state.favicons[host]
    || state.favicons["www." + host]
    || (host.startsWith("www.") && state.favicons[host.slice(4)]);
  return uri && /^data:image\//.test(uri) ? uri : "";
}
function iconImg(uri, cls, fallback) {
  const img = el("img", cls);
  img.alt = ""; img.referrerPolicy = "no-referrer"; img.src = uri;
  img.onerror = () => { img.remove(); if (fallback) fallback(); };
  return img;
}
function favicon(url) {
  const box = el("span", "favicon");
  box.setAttribute("aria-hidden", "true");
  const internal = { "oxide://home": "home", "oxide://private": "eye",
    "oxide://history": "history", "oxide://bookmarks": "bookmark",
    "oxide://downloads": "download", "oxide://settings": "settings",
    "oxide://extensions": "puzzle", "oxide://vault": "key",
    "oxide://shortcuts": "command",
    "oxide://containers": "layers", "oxide://reader": "book-open",
    "oxide://reading": "book-open", "oxide://notes": "sticky-note",
    "oxide://sidepanel": "panel-right",
    "oxide://media": "film", "oxide://privacy": "shield" }[url];
  if (internal) box.appendChild(icon(internal));
  else {
    const uri = cachedFavicon(url);
    const letter = () => {
      box.textContent = (hostOf(url)[0] || "O").toUpperCase();
    };
    if (uri) box.appendChild(iconImg(uri, "favicon-img", letter));
    else letter();
  }
  return box;
}
function fmtBytes(n) {
  if (n == null || isNaN(n)) return "unknown size";
  const u = ["B", "KB", "MB", "GB"]; let i = 0;
  while (n >= 1000 && i < u.length - 1) { n /= 1000; i++; }
  return `${n >= 100 ? Math.round(n) : n.toFixed(1)} ${u[i]}`;
}
function fmtWhen(ts) {
  const d = new Date(ts);
  if (isNaN(d)) return "";
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const day = new Date(d); day.setHours(0, 0, 0, 0);
  const time = d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  if (day.getTime() === today.getTime()) return time;
  if (today - day === 86400e3) return `Yesterday ${time}`;
  return d.toLocaleDateString([], { day: "numeric", month: "short" }) + " " + time;
}
function activeTab() {
  return state.tabs.find((t) => t.id === state.activeId) ||
    visibleTabs()[0] || state.tabs[0];
}

// Mirrors oxide-core classify_omnibox, plus the cases the core mirror
// must also handle: bare domain with path/port/query/fragment
// (example.com/a?b, example.com:8080), localhost / IP literals, and
// internal schemes (chrome://extensions is a browser page, never a
// search query; same for oxide://).
function omniboxIntent(input) {
  const s = String(input || "").trim();
  if (!s) return { kind: "empty", url: "" };
  const scheme = s.match(/^([a-z][a-z0-9+.-]*):\/\/(.*)$/i);
  if (scheme) {
    const name = scheme[1].toLowerCase();
    if (name === "http" || name === "https")
      return { kind: name, url: name + "://" + scheme[2] };
    if (name === "chrome" || name === "oxide" || name === "about")
      return { kind: "internal", url: name + "://" + scheme[2].replace(/^\/+/, "") };
    // Unknown scheme (javascript:, data:, file: typed bare…) — search,
    // never navigate the chrome UI's guess into the tab.
    return { kind: "search", url: searchUrl(s) };
  }
  if (/^about:[a-z-]+$/i.test(s)) return { kind: "internal", url: s.toLowerCase() };
  if (!/\s/.test(s)) {
    // authority = up to the first path/query/fragment delimiter
    const authority = s.split(/[/?#]/)[0];
    const hostPort = authority.replace(/^[^@/]+@/, ""); // strip userinfo
    const bracketed = hostPort.match(/^\[([0-9a-f:]+)\](?::(\d{1,5}))?$/i);
    const plain = hostPort.match(/^([^:]+)(?::(\d{1,5}))?$/);
    const host = bracketed ? bracketed[1] : plain && plain[1];
    const port = bracketed ? bracketed[2] : plain && plain[2];
    if (host && (!port || +port <= 65535)) {
      const local = host === "localhost" || /^\d{1,3}(\.\d{1,3}){3}$/.test(host)
        || (bracketed && host.includes(":"));
      // dotted host with an alphabetic TLD (trailing root dot allowed);
      // a bare "notes.txt"-style name navigates, matching the core.
      const dotted = /^(?=.{1,253}\.?$)[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\.[a-z]{2,}\.?$/i
        .test(host);
      if (local) return { kind: "http", url: "http://" + s };
      if (dotted) return { kind: "https", url: "https://" + s };
    }
  }
  return { kind: "search", url: searchUrl(s) };
}
function searchUrl(s) {
  if (state.settings.searchEngine === "custom" &&
      (state.settings.customSearchUrl || "").includes("%s"))
    return state.settings.customSearchUrl.replace("%s", encodeURIComponent(s));
  const engine = SEARCH_ENGINES[state.settings.searchEngine] || SEARCH_ENGINES.duckduckgo;
  return engine + encodeURIComponent(s);
}
function classify(input) { return omniboxIntent(input).url; }

// ---- navigation / tabs ----
function activate(id) {
  closePopovers();
  if (ui.sidePanelOpen && MODE !== "sidepanel") setSidePanel(false);
  const t = state.tabs.find((x) => x.id === id);
  // Switch-to-tab may target another space: follow it there, or the
  // activated tab would be invisible in the current space's strip.
  if (t && t.spaceId && (state.spaces || []).length &&
      t.spaceId !== effectiveSpaceId()) {
    state.activeSpace = t.spaceId;
    call("switchSpace", t.spaceId);
  }
  state.activeId = id; ui.panel = null;
  if (t && t.sleeping) t.sleeping = false; // waking is just activation
  call("activateTab", id); render();
}
function newTab(kind) {
  const id = Math.max(0, ...state.tabs.map((t) => +t.id || 0)) + 1;
  state.tabs.push(kind === "private"
    ? { id, kind, title: "Private", url: "oxide://private", blocked: 0, spaceId: effectiveSpaceId() || undefined }
    : { id, kind: "standard", title: "Home", url: "oxide://home", blocked: 0, spaceId: effectiveSpaceId() || undefined });
  call("newTab", kind);
  ui.panel = null;
  activate(id);
  if (kind === "private") $("#private-search input").focus();
}
function closeTab(id) {
  const closing = state.tabs.find((t) => t.id === id);
  if (closing && closing.kind === "standard" && closing.url &&
      !closing.url.startsWith("oxide://")) {
    ui.closed.unshift({ title: closing.title, url: closing.url,
      containerId: closing.containerId, group: closing.group });
    ui.closed = ui.closed.slice(0, 25);
  }
  call("closeTab", id);
  state.tabs = state.tabs.filter((t) => t.id !== id);
  if (state.activeId === id) {
    // Stay in the closed tab's space: the core activates its most
    // recent tab there, or opens Home if it was the last one. Mirror
    // that here (the next state snapshot confirms the exact tab);
    // never jump to another space's tab.
    const spaceId = closing && closing.spaceId;
    const sameSpace = spaceId
      ? state.tabs.filter((t) => t.spaceId === spaceId)
      : state.tabs;
    if (sameSpace.length) {
      state.activeId = sameSpace[sameSpace.length - 1].id;
    } else {
      const nid = Math.max(0, ...state.tabs.map((t) => +t.id || 0)) + 1;
      state.tabs.push({ id: nid, kind: "standard", title: "Home",
        url: "oxide://home", blocked: 0, spaceId: spaceId || undefined });
      state.activeId = nid;
    }
  }
  render();
}
// ---- Phase 6 desktop behaviours: reopen, duplicate, pin, zoom, find,
// bookmarks bar, burn. Bridge contracts: reopenTab(url), duplicateTab(id),
// pinTab(id,pinned), setZoom(id,percent), findInPage(query,forward),
// stopFind(), burn({history,cookies,cache,downloads}), printPage(id).
// Without a bridge method the UI says so (sentOrDemo) — never fakes it,
// except demo mode where local state really changes. ----
function reopenClosed() {
  const item = ui.closed.shift();
  if (!item) { showNotice("No recently closed tabs."); return; }
  const sent = call("reopenTab", item.url);
  if (!sentOrDemo(sent, "Reopen closed tab")) { ui.closed.unshift(item); return; }
  const id = Math.max(0, ...state.tabs.map((t) => +t.id || 0)) + 1;
  state.tabs.push({ id, kind: "standard", title: item.title || item.url,
    url: item.url, blocked: 0, containerId: item.containerId,
    spaceId: effectiveSpaceId() || undefined });
  activate(id);
}
function duplicateTab(t) {
  if (!t) return;
  const sent = call("duplicateTab", t.id);
  if (!sentOrDemo(sent, "Duplicate tab")) return;
  const id = Math.max(0, ...state.tabs.map((x) => +x.id || 0)) + 1;
  state.tabs.push({ ...t, id, pinned: false });
  activate(id);
}
function pinTab(t) {
  if (!t) return;
  const pinned = !t.pinned;
  const sent = call("pinTab", t.id, pinned);
  if (!sentOrDemo(sent, "Pin tab")) return;
  t.pinned = pinned; ui.sig.tabs = null; render();
  showNotice(pinned ? "Tab pinned." : "Tab unpinned.");
}
const ZOOM_LEVELS = [50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300];
function zoomOf(t) { return (t && ui.zoom[t.id]) || 100; }
function setZoom(dir) {
  const t = activeTab(); if (!t) return;
  const cur = zoomOf(t);
  const next = dir === 0 ? 100
    : dir > 0 ? (ZOOM_LEVELS.find((z) => z > cur) || 300)
    : ([...ZOOM_LEVELS].reverse().find((z) => z < cur) || 50);
  const sent = call("setZoom", t.id, next);
  if (!sentOrDemo(sent, "Zoom")) return;
  ui.zoom[t.id] = next; updateZoomChip();
  showNotice(`Zoom ${next}%`);
}
function updateZoomChip() {
  const chip = $("#zoom-chip"); if (!chip) return;
  const z = zoomOf(activeTab());
  chip.hidden = z === 100; chip.textContent = z + "%";
}
function openFind() {
  ui.findOpen = true; syncChromeHeight();
  $("#find-bar").hidden = false;
  const input = $("#find-input"); input.focus(); input.select();
  if (input.value) doFind(true);
}
function closeFind() {
  ui.findOpen = false; syncChromeHeight();
  const bar = $("#find-bar"); if (bar) bar.hidden = true;
  call("stopFind");
}
function doFind(forward) {
  const q = $("#find-input").value;
  const count = $("#find-count");
  if (!q) { count.textContent = ""; call("stopFind"); return; }
  const sent = call("findInPage", q, forward !== false);
  if (sent) { count.textContent = "Searching…"; return; }
  if (!DEMO) { count.textContent = "Not available yet"; return; }
  // Demo: count in the visible page/home text (real product: CEF find).
  const text = (document.querySelector("main:not([hidden])") || document.body)
    .innerText.toLowerCase();
  const n = text.split(q.toLowerCase()).length - 1;
  count.textContent = n ? `${n} match${n === 1 ? "" : "es"}` : "No matches";
}
function syncChromeHeight() {
  if (MODE !== "chrome") return;
  const suggest = $("#omni-suggest");
  const suggestExtra = suggest && !suggest.hidden
    ? Math.min(124, 30 + ui.omniItems.length * 46) : 0;
  const banner = $("#permission-banner");
  const bannerExtra = banner && !banner.hidden
    ? Math.ceil(banner.getBoundingClientRect().height) + 36 : 0;
  const extra = (ui.bookmarksBar ? 34 : 0) + (ui.findOpen ? 46 : 0) +
    suggestExtra + bannerExtra;
  const sent = call("setChromeHeight", 96 + extra);
  ui.chromeHeightSent = sent;
  ui.chromeHeightFor = true; // standard header everywhere, Home included
}
function toggleBookmarksBar() {
  ui.bookmarksBar = !ui.bookmarksBar;
  renderBookmarksBar(); syncChromeHeight();
}
function renderBookmarksBar() {
  const bar = $("#bookmarks-bar"); if (!bar) return;
  bar.hidden = !ui.bookmarksBar;
  if (bar.hidden) return;
  if (!sigChanged("bmbar", [state.bookmarks, state.favicons])) return;
  bar.innerHTML = "";
  if (!state.bookmarks.length) {
    bar.appendChild(el("span", "muted small",
      "Bookmarks bar — press Ctrl+D to bookmark this page."));
    return;
  }
  for (const b of state.bookmarks.slice(0, 40)) {
    const btn = el("button", "bm-bar-item");
    btn.append(favicon(b.url), el("span", null, b.title || hostOf(b.url)));
    btn.title = b.url; btn.dataset.url = b.url;
    btn.onclick = () => navigate(b.url);
    bar.appendChild(btn);
  }
}
function openBurn() {
  if (MODE === "chrome") { openPanel("settings"); return; }
  closePopovers();
  $("#burn-pop").hidden = false;
  $("#burn-confirm").focus();
}
function doBurn() {
  const opts = { history: $("#burn-history").checked,
    cookies: $("#burn-cookies").checked, cache: $("#burn-cache").checked,
    downloads: $("#burn-downloads").checked };
  const sent = call("burn", opts);
  $("#burn-pop").hidden = true;
  if (!sentOrDemo(sent, "Burn")) return;
  if (opts.history) state.history = [];
  if (opts.downloads) state.downloads = [];
  ui.closed = []; ui.sig = {};
  render();
  showNotice(sent ? "Burning browsing data…" :
    "Demo: history/download list cleared locally.");
}
function openTabMenu(t, x, y) {
  const pop = $("#tab-pop"); if (!pop) return;
  pop.innerHTML = "";
  const items = [
    [t.muted ? "Unmute tab" : "Mute tab", () => toggleMuteTab(t)],
    ["Add to reading list", () => addToReadingList(t)],
    ["Clip to notes", () => { activate(t.id); saveNote("", true); }],
    ["Duplicate tab", () => duplicateTab(t)],
    [t.pinned ? "Unpin tab" : "Pin tab", () => pinTab(t)],
    ["Copy URL", async () => {
      try { await navigator.clipboard.writeText(t.url); showNotice("URL copied."); }
      catch { showNotice(t.url); }
    }],
    ["Reload tab", () => call("reload", t.id)],
    ["Bookmark tab", () => addBookmark(t.title, t.url)],
    ["Create QR code", () => openShare(t.url, t.title)],
    ["Send tab to your device", () => sendToDevice(t.url, t.title)],
    ["Group tab", () => { activate(t.id); groupTab(); }],
    ["Sleep tab", () => { activate(t.id); sleepActiveTab(); }],
    ["Close tab", () => closeTab(t.id)],
    ["Close other tabs", () => {
      for (const o of [...state.tabs])
        if (o.id !== t.id && !o.pinned) closeTab(o.id);
    }],
    ["Close tabs to the right", () => {
      const i = state.tabs.findIndex((o) => o.id === t.id);
      for (const o of state.tabs.slice(i + 1)) if (!o.pinned) closeTab(o.id);
    }],
  ];
  for (const [label, run] of items) {
    const b = el("button"); b.setAttribute("role", "menuitem");
    b.appendChild(el("span", "menu-label", label));
    b.onclick = () => { pop.hidden = true; run(); };
    pop.appendChild(b);
  }
  pop.hidden = false;
  pop.style.left = Math.min(x, innerWidth - 250) + "px";
  pop.style.top = Math.min(y, innerHeight - 320) + "px";
  const first = pop.querySelector("button"); if (first) first.focus();
}
// ---- tab groups + split view (Phase 2) ----
const GROUP_COLORS = ["amber", "ember", "sage", "sky", "violet", "rose"];
function groupTab() {
  const t = activeTab(); if (!t) return;
  const n = (state.groups || []).length + 1;
  const color = GROUP_COLORS[(n - 1) % GROUP_COLORS.length];
  call("createGroup", t.id, `Group ${n}`, color);
  render();
}
function ungroupTab() {
  const t = activeTab(); if (!t) return;
  call("ungroupTab", t.id); render();
}
function toggleSplit() {
  if (state.split) call("unsplit");
  else {
    const t = activeTab();
    const other = state.tabs.find((x) => x.id !== (t && t.id));
    if (other) call("splitWith", other.id);
  }
  render();
}
// ---- spaces ----
function effectiveSpaceId() {
  const spaces = state.spaces || [];
  if (!spaces.length) return null;
  return spaces.some((sp) => sp.id === state.activeSpace)
    ? state.activeSpace : spaces[0].id;
}
function visibleTabs() {
  const active = effectiveSpaceId();
  if (active == null) return state.tabs;
  // Each space has its own tabs: only the active space's tabs show.
  // The core claims unassigned tabs for the first space, so a tab
  // with no space here is a brief optimistic state, never shown in
  // every space.
  return state.tabs.filter((t) => t.spaceId === active);
}
function switchSpace(id) {
  if (id === effectiveSpaceId()) return;
  // Only switch to a space the core told us about; never invent ids.
  if (!(state.spaces || []).some((sp) => sp.id === id)) return;
  const sent = call("switchSpace", id);
  if (!sentOrDemo(sent, "Spaces")) return;
  state.activeSpace = id;
  const vis = visibleTabs();
  if (!vis.some((t) => t.id === state.activeId)) {
    if (vis.length) state.activeId = vis[vis.length - 1].id;
    else {
      // Empty space: the core opens a fresh Home tab in it (in demo
      // this local tab is the real one). Mirror it now so the strip
      // is never blank while the next snapshot arrives.
      const nid = Math.max(0, ...state.tabs.map((t) => +t.id || 0)) + 1;
      state.tabs.push({ id: nid, kind: "standard", title: "Home",
        url: "oxide://home", blocked: 0, spaceId: id });
      state.activeId = nid;
    }
  }
  ui.panel = null; render();
}
function createSpace(name) {
  name = String(name || "").trim(); if (!name) return;
  const sent = call("createSpace", name);
  if (!sentOrDemo(sent, "Spaces")) return;
  if (DEMO) {
    // Demo has no core: local state is the real state. Mirror the
    // core's rules — the first space keeps the open tabs, a new
    // space starts empty with its own Home tab.
    const colors = Object.keys(COLOR_HEX);
    const space = { id: "space-" + nextLocalId++, name,
      color: colors[(state.spaces || []).length % colors.length] };
    const first = !(state.spaces || []).length;
    state.spaces = [...(state.spaces || []), space];
    if (first)
      for (const t of state.tabs) if (!t.spaceId) t.spaceId = space.id;
    state.activeSpace = null; // so switchSpace does not early-return
    switchSpace(space.id);
    return;
  }
  // Real build: the core creates the space, makes it active and opens
  // its Home tab; the next state snapshot (polled) brings the real id.
  // Inventing a local id here used to send the core a switch it could
  // not parse, leaving both spaces showing the same tabs.
  ui.panel = null;
  showNotice(`Creating space “${name}”…`);
  render();
}
function sleepActiveTab() {
  const t = activeTab(); if (!t) return;
  const sent = call("sleepTab", t.id);
  if (!sentOrDemo(sent, "Sleeping tabs")) return;
  t.sleeping = true; render();
  showNotice("Tab sleeping — it will wake when you open it.");
}
// ---- split ratio ----
function splitRatio() {
  const r = state.split && state.split.ratio;
  if (r == null) return 0.5;
  const v = r > 1 ? r / 100 : r; // tolerate percent from the core
  return Math.max(0.2, Math.min(0.8, v));
}
function setSplitRatio(ratio, commit) {
  ratio = Math.max(0.2, Math.min(0.8, ratio));
  if (state.split) state.split = { ...state.split, ratio };
  else if (DEMO) state.split = { left: state.activeId, right: null, ratio };
  if (commit !== false) {
    const sent = call("setSplitRatio", ratio);
    if (!sent && !DEMO) showNotice("Split ratio isn't available in this build yet.");
  }
  renderSplitControls();
}
function navigate(input) {
  if (ui.sidePanelOpen && MODE !== "sidepanel") setSidePanel(false);
  closePopovers();
  const raw = String(input || "").trim();
  if (!raw) return;
  const internal = raw.toLowerCase().match(/^oxide:\/\/([a-z]+)\/?$/);
  if (internal) {
    const page = internal[1];
    if (PANELS.includes(page)) { openPanel(page); return; }
    if (page === "onboarding") { openOnboarding(); return; }
    if (!["home", "private"].includes(page)) {
      showNotice(`There's no oxide://${page} page in this build.`);
      return;
    }
    if (page === "home" || page === "private") {
      const t = activeTab(); if (!t) return;
      call("navigate", t.id, `oxide://${page}`);
      t.url = `oxide://${page}`; t.title = page === "private" ? "Private" : "Home";
      ui.panel = null; render(); return;
    }
  }
  const t = activeTab(); if (!t) return;
  const url = classify(raw);
  call("navigate", t.id, raw);
  t.url = url; t.title = hostOf(url) || url;
  ui.panel = null;
  if (DEMO && t.kind !== "private") {
    state.history.unshift({ id: nextLocalId++, title: t.title, url, visitedAt: Date.now() });
  }
  render();
}
function goHome() {
  const t = activeTab();
  navigate(t && t.kind === "private" ? "oxide://private" : "oxide://home");
}

// ---- side panel, reading list, notes/clippings, NTP, toolbar,
// tab mute + hover preview (UI-layer features; see contract at top) ----
const SIDE_SECTIONS = ["bookmarks", "reading", "history", "notes", "tools"];
function saveReadingList() { saveJSON(READING_KEY, ui.readingList); }
function saveNotes() { saveJSON(NOTES_KEY, ui.notes); }
function saveNtp() { saveJSON(NTP_KEY, ui.ntp); }
function currentWebTab() {
  const t = activeTab();
  return t && /^https?:\/\//.test(t.url || "") ? t : null;
}
function addToReadingList(tab) {
  const t = tab || activeTab();
  if (!t || !/^https?:\/\//.test(t.url || "")) {
    showNotice("Open a web page first — internal pages can't go on the reading list.");
    return false;
  }
  if (t.kind === "private" || t.kind === "tor") {
    showNotice("Private pages are never saved to the reading list.");
    return false;
  }
  if (ui.readingList.some((x) => x.url === t.url)) {
    showNotice("Already on your reading list.");
    return false;
  }
  const item = { id: "r" + Date.now().toString(36) + nextLocalId++,
    title: t.title || hostOf(t.url) || t.url, url: t.url,
    addedAt: Date.now(), read: false };
  ui.readingList.unshift(item);
  saveReadingList();
  call("readingListAdd", item); // optional core mirror; local copy is real
  ui.sig.side = null; ui.sig.reading = null;
  render();
  showNotice("Saved to your reading list.");
  return true;
}
function removeReadingItem(id) {
  ui.readingList = ui.readingList.filter((x) => x.id !== id);
  saveReadingList();
  call("readingListRemove", id);
  ui.sig.side = null; ui.sig.reading = null;
  render();
}
function toggleReadingRead(id) {
  const item = ui.readingList.find((x) => x.id === id);
  if (!item) return;
  item.read = !item.read;
  saveReadingList();
  ui.sig.side = null; ui.sig.reading = null;
  render();
}
function readingRow(item) {
  const row = el("div", "side-row" + (item.read ? " read" : ""));
  row.appendChild(favicon(item.url));
  const grow = el("button", "grow");
  grow.append(el("span", "t", item.title || item.url),
    el("span", "u", hostOf(item.url) + (item.read ? " · read" : "")));
  grow.onclick = () => navigate(item.url);
  const actions = el("span", "row-actions");
  const read = el("button", null, item.read ? "Unread" : "Read");
  read.onclick = () => toggleReadingRead(item.id);
  const del = el("button", "danger", "Remove");
  del.onclick = () => removeReadingItem(item.id);
  actions.append(read, del);
  row.append(grow, actions);
  return row;
}
function renderReadingInto(host) {
  if (!host) return;
  host.innerHTML = "";
  if (!ui.readingList.length) {
    host.appendChild(el("p", "side-empty",
      "Nothing saved yet. Add the current page and read it later — " +
      "the list stays on this device."));
    return;
  }
  for (const item of ui.readingList) host.appendChild(readingRow(item));
}
function saveNote(text, clip) {
  const t = activeTab();
  const body = String(text || "").trim();
  if (clip) {
    if (!t || !/^https?:\/\//.test(t.url || "")) {
      showNotice("Open a web page first — there's nothing to clip here.");
      return false;
    }
    if (t.kind === "private" || t.kind === "tor") {
      showNotice("Private pages are never clipped to notes.");
      return false;
    }
  } else if (!body) {
    showNotice("Write something first.");
    return false;
  }
  const note = { id: "n" + Date.now().toString(36) + nextLocalId++,
    text: body || (t.title || t.url),
    title: clip ? (t.title || "") : "",
    url: clip ? t.url : "",
    createdAt: Date.now() };
  ui.notes.unshift(note);
  saveNotes();
  call("notesSave", note); // optional core mirror; local copy is real
  ui.sig.side = null; ui.sig.notes = null;
  render();
  showNotice(clip ? "Clipped to notes (title + address)." : "Note saved on this device.");
  return true;
}
function deleteNote(id) {
  ui.notes = ui.notes.filter((x) => x.id !== id);
  saveNotes();
  call("notesDelete", id);
  ui.sig.side = null; ui.sig.notes = null;
  render();
}
function noteCard(note) {
  const card = el("article", "note-card-item");
  card.appendChild(el("p", null, note.text));
  if (note.url) {
    const src = el("button", "note-src",
      (note.title ? note.title + " · " : "") + note.url);
    src.title = "Open clipped page";
    src.onclick = () => navigate(note.url);
    card.appendChild(src);
  }
  const foot = el("div", "row-actions");
  foot.appendChild(el("span", "muted small", fmtWhen(note.createdAt)));
  const copy = el("button", null, "Copy");
  copy.onclick = async () => {
    try { await navigator.clipboard.writeText(note.text); showNotice("Note copied."); }
    catch { showNotice("Copy isn't available here."); }
  };
  const del = el("button", "danger", "Delete");
  del.onclick = () => deleteNote(note.id);
  foot.append(copy, del);
  card.appendChild(foot);
  return card;
}
function renderNotesInto(host) {
  if (!host) return;
  host.innerHTML = "";
  if (!ui.notes.length) {
    host.appendChild(el("p", "side-empty",
      "No notes yet. Jot one above, or clip the current page's title and address."));
    return;
  }
  for (const note of ui.notes) host.appendChild(noteCard(note));
}
async function copyCurrentLink() {
  const t = activeTab();
  if (!t || !t.url) { showNotice("No page address to copy."); return; }
  try {
    await navigator.clipboard.writeText(t.url);
    showNotice("Link copied.");
  } catch { showNotice(t.url); }
}
// Tab mute: only ever reflects a real bridge call (or demo state).
function toggleMuteTab(t) {
  if (!t) return;
  const muted = !t.muted;
  const sent = call("muteTab", t.id, muted) || call("setTabMuted", t.id, muted);
  if (!sentOrDemo(sent, "Tab muting")) return;
  t.muted = muted;
  if (muted) t.audible = true; // keep the speaker affordance visible
  ui.sig.tabs = null; ui.sig.side = null;
  render();
  showNotice(muted ? "Tab muted." : "Tab unmuted.");
}
// Side panel open/close. Combined/content views: overlay rail.
// mode=chrome: ask the core for a hosted side view; without that
// bridge method, load oxide://sidepanel in the content view rather
// than clipping an overlay inside the slim chrome strip.
function setSidePanel(open, section) {
  if (section && SIDE_SECTIONS.includes(section)) ui.sideSection = section;
  if (MODE === "chrome") {
    const sent = call("toggleSidePanel", !!open, ui.sideSection);
    if (!sent && open) {
      const t = activeTab();
      if (t) call("navigate", t.id, "oxide://sidepanel");
    }
    closePopovers();
    return;
  }
  ui.sidePanelOpen = !!open;
  saveJSON(SIDE_PANEL_KEY, { section: ui.sideSection });
  ui.sig.side = null;
  render();
  if (open) {
    const title = $("#side-panel-title");
    if (title && MODE !== "sidepanel") title.focus();
  }
}
function toggleSidePanel(section) {
  const open = section && section !== ui.sideSection ? true : !ui.sidePanelOpen;
  setSidePanel(open, section);
}
function sideListRow(title, sub, url, onclick) {
  const row = el("div", "side-row");
  row.appendChild(favicon(url));
  const grow = el("button", "grow");
  grow.append(el("span", "t", title), el("span", "u", sub));
  grow.onclick = onclick;
  row.appendChild(grow);
  return row;
}
function renderSideTools(host) {
  host.innerHTML = "";
  const t = activeTab();
  const tools = [
    ["book-open", "Reader view", () => menuAction("reader")],
    ["languages", "Translate", () => openPanel("translate")],
    ["film", "Download media", () => openPanel("media")],
    ["download", "Downloads", () => openPanel("downloads")],
    ["bookmark-plus", "Add to reading list", () => addToReadingList()],
    ["sticky-note", "Clip to notes", () => saveNote("", true)],
    ["link", "Copy link", () => copyCurrentLink()],
    [t && t.muted ? "volume" : "volume-x",
      t && t.muted ? "Unmute tab" : "Mute tab", () => toggleMuteTab(activeTab())],
    ["key", "Vault", () => openPanel("vault")],
    ["puzzle", "Extensions", () => openPanel("extensions")],
    ["layers", "Containers", () => openPanel("containers")],
    ["grid", "Spaces", () => openPanel("spaces")],
    ["sliders", "Customise toolbar", () => {
      openPanel("settings");
      const card = $("#set-appearance");
      if (card) card.scrollIntoView({ block: "start" });
    }],
    ["flame", "Burn browsing data", () => openBurn()],
  ];
  for (const [ic, label, run] of tools) {
    const b = el("button");
    b.append(icon(ic, "icon-sm"), el("span", null, label));
    b.onclick = run;
    host.appendChild(b);
  }
}
function renderSidePanel() {
  const panel = $("#side-panel");
  if (!panel) return;
  const open = ui.sidePanelOpen && MODE !== "chrome";
  panel.hidden = !open;
  document.body.classList.toggle("side-panel-open", open);
  const btn = $("#side-panel-btn");
  if (btn) {
    btn.setAttribute("aria-pressed", String(open));
    btn.classList.toggle("on", open);
  }
  if (!open) return;
  if (!SIDE_SECTIONS.includes(ui.sideSection)) ui.sideSection = "bookmarks";
  const t = activeTab();
  const sig = [ui.sideSection, state.bookmarks, state.history.slice(0, 30),
    ui.readingList, ui.notes, t && [t.id, t.url, t.title, t.kind, t.muted]];
  if (!sigChanged("side", sig)) return;
  document.querySelectorAll("[data-side-section]").forEach((b) =>
    b.setAttribute("aria-selected", String(b.dataset.sideSection === ui.sideSection)));
  document.querySelectorAll("[data-side-body]").forEach((n) =>
    n.hidden = n.dataset.sideBody !== ui.sideSection);
  const titles = { bookmarks: "Bookmarks", reading: "Reading list",
    history: "History", notes: "Notes", tools: "Tools" };
  const title = $("#side-panel-title");
  title.innerHTML = "";
  title.append(icon("panel-right"), document.createTextNode(" " + titles[ui.sideSection]));
  const bm = $("#side-bookmarks-list");
  bm.innerHTML = "";
  if (!state.bookmarks.length)
    bm.appendChild(el("p", "side-empty", "No bookmarks yet — use the star in the address bar."));
  for (const b of state.bookmarks.slice(0, 40))
    bm.appendChild(sideListRow(b.title || b.url, hostOf(b.url), b.url,
      () => navigate(b.url)));
  renderReadingInto($("#side-reading-list"));
  const hist = $("#side-history-list");
  hist.innerHTML = "";
  if (!state.history.length)
    hist.appendChild(el("p", "side-empty",
      "No history yet. Private windows are never recorded here."));
  for (const h of state.history.slice(0, 30))
    hist.appendChild(sideListRow(h.title || h.url,
      hostOf(h.url) + " · " + fmtWhen(h.visitedAt), h.url,
      () => navigate(h.url)));
  renderNotesInto($("#side-notes-list"));
  renderSideTools($("#side-tools"));
}
// ---- customisable toolbar ----
const TOOLBAR_BUTTONS = [
  ["back", "arrow-left", "Back"], ["forward", "arrow-right", "Forward"],
  ["reload", "rotate-cw", "Reload"], ["home", "home", "Home"],
  ["palette", "command", "Command palette"],
  ["extensions", "puzzle", "Extensions"], ["split", "columns", "Split view"],
  ["media", "film", "Download media"], ["downloads", "download", "Downloads"],
  ["private", "eye", "New private window"],
  ["sidepanel", "panel-right", "Side panel"],
  // "menu" is deliberately not customisable: it is the way back.
];
// Decluttered default (Qasim, 2026-12-23: right-hand icons crowded):
// palette / split / media / private live in the ⋮ menu by default —
// every one is already a menu item with its shortcut — and can be
// pinned back here. Kept in the bar: extensions, downloads, side
// panel, profile, menu (Chrome/Brave-shaped cluster).
const TOOLBAR_DEFAULT_HIDDEN = ["palette", "split", "media", "private"];
function toolbarHiddenSet() {
  const fromSettings = state.settings && state.settings.toolbarHidden;
  const raw = typeof fromSettings === "string" && fromSettings
    ? fromSettings
    : (loadJSON(TOOLBAR_KEY, []) || []).join(",");
  // "" = never customised (or pre-declutter profile) -> calm default.
  // "none" = user explicitly showed every button.
  if (!raw) return new Set(TOOLBAR_DEFAULT_HIDDEN);
  if (raw === "none") return new Set();
  return new Set(String(raw).split(",").map((x) => x.trim())
    .filter((x) => x && x !== "none"));
}
function applyToolbarCustomisation() {
  const hidden = toolbarHiddenSet();
  document.querySelectorAll(".toolbar [data-act]").forEach((b) => {
    const act = b.dataset.act;
    if (act === "split-ratio") return; // managed by split state
    // Reader/Translate live inside the address bar and are
    // contextual (renderOmniActions): only when actually needed.
    if (act === "reader" || act === "translate") return;
    // Download-media surfaces itself only when this page actually
    // has media, even when it is not pinned to the bar.
    const mediaFound = act === "media" &&
      (mediaItems() || []).length > 0;
    b.hidden = (hidden.has(act) && !mediaFound) ||
      (act === "home" && !state.settings.showHomeButton);
  });
}
function setToolbarButton(act, show) {
  const hidden = toolbarHiddenSet();
  if (show) hidden.delete(act); else hidden.add(act);
  const csv = hidden.size ? [...hidden].join(",") : "none";
  saveJSON(TOOLBAR_KEY, [...hidden]);
  // Mirror through settings so the core profile keeps it too; the
  // local copy above is what the chrome view reads on first paint.
  state.settings.toolbarHidden = csv;
  call("updateSettings", { toolbarHidden: csv });
  ui.sig.toolbarCustomise = null;
  applyToolbarCustomisation();
  renderSettings();
}
function renderToolbarCustomise() {
  const host = $("#toolbar-customise");
  if (!host) return;
  const hidden = toolbarHiddenSet();
  if (!sigChanged("toolbarCustomise",
      [[...hidden].sort(), state.settings.showHomeButton])) return;
  host.innerHTML = "";
  for (const [act, ic, label] of TOOLBAR_BUTTONS) {
    const row = el("label");
    const name = el("span");
    name.append(icon(ic, "icon-sm"), document.createTextNode(label));
    const toggle = el("input");
    toggle.type = "checkbox";
    toggle.checked = !hidden.has(act) &&
      (act !== "home" || !!state.settings.showHomeButton);
    toggle.setAttribute("aria-label", `Show ${label} button in toolbar`);
    toggle.onchange = () => {
      setToolbarButton(act, toggle.checked);
      // Home has its own long-standing setting; keep the two in sync.
      if (act === "home" && !!state.settings.showHomeButton !== toggle.checked)
        updateSettings({ showHomeButton: toggle.checked });
    };
    row.append(name, toggle);
    host.appendChild(row);
  }
}
// ---- NTP: pinned shortcuts + Top Sites from local history ----
function pinShortcut(title, url) {
  const clean = classify(url);
  if (!/^https?:\/\//.test(clean)) {
    showNotice("Shortcuts need a web address.");
    return false;
  }
  if (ui.ntp.pinned.some((x) => x.url === clean)) {
    showNotice("Already pinned on Home.");
    return false;
  }
  ui.ntp.pinned.push({ title: title || hostOf(clean) || clean, url: clean });
  ui.ntp.hiddenTop = ui.ntp.hiddenTop.filter((h) => h !== hostOf(clean));
  saveNtp();
  ui.sig.ntp = null;
  render();
  showNotice("Pinned to Home.");
  return true;
}
function unpinShortcut(url) {
  ui.ntp.pinned = ui.ntp.pinned.filter((x) => x.url !== url);
  saveNtp();
  ui.sig.ntp = null;
  render();
  showNotice("Unpinned from Home.");
}
function startEditShortcut(pin) {
  ui.editingShortcutUrl = pin.url;
  $("#shortcut-add-name").value = pin.title || "";
  $("#shortcut-add-url").value = pin.url;
  $("#shortcut-add-form").querySelector('[type="submit"]').textContent = "Save shortcut";
  $("#shortcut-add-form").hidden = false;
  $("#shortcut-add-name").focus();
}
function editShortcut(oldUrl, title, url) {
  const clean = classify(url);
  if (!/^https?:\/\//.test(clean)) {
    showNotice("Shortcuts need a web address."); return false;
  }
  if (ui.ntp.pinned.some((x) => x.url === clean && x.url !== oldUrl)) {
    showNotice("That address is already pinned."); return false;
  }
  const pin = ui.ntp.pinned.find((x) => x.url === oldUrl);
  if (!pin) return false;
  pin.title = title || hostOf(clean) || clean;
  pin.url = clean;
  saveNtp(); ui.sig.ntp = null; render();
  showNotice("Shortcut updated.");
  return true;
}
// Wallpaper + widget visibility (Customize Home / Settings Appearance).
// Photo wallpapers apply in both themes with a soft scrim so the clock,
// greeting and tiles stay readable; the choice mirrors to core settings
// (homeWallpaper, like tabLayout) and the custom photo itself stays in
// this profile's local storage — never uploaded, never synced.
function wallpaperSrc(id) {
  if (id === "custom") {
    const c = loadCustomWallpaper();
    return c ? c.dataUrl : "";
  }
  const def = WALLPAPER_DEFS.find((w) => w.id === id);
  return def ? def.src : "";
}
function applyHomePrefs() {
  const id = ui.ntp.wallpaper || "ember";
  document.documentElement.dataset.wallpaper = id;
  const src = wallpaperSrc(id);
  const wall = document.querySelector(".wallpaper");
  if (wall) {
    wall.style.backgroundImage = src
      ? `linear-gradient(180deg,rgba(8,6,10,.34),transparent 34%,transparent 62%,rgba(8,6,10,.42)),url("${src}")`
      : "";
    wall.style.backgroundSize = src ? "cover" : "";
    wall.style.backgroundPosition = src ? "center" : "";
    wall.style.backgroundRepeat = src ? "no-repeat" : "";
  }
  document.documentElement.classList.toggle("wallpaper-photo", !!src);
  const w = { ...defaultHomeWidgets(), ...(ui.ntp.widgets || {}) };
  const show = (sel, on) => { const n = $(sel); if (n) n.hidden = !on; };
  show("#clock", w.clock); show("#greeting", w.greeting);
  show("#home-date", w.date); show("#home-search", w.search);
  show("#tiles", w.shortcuts); show("#top-sites", w.topSites);
  show("#widget-weather", w.weather); show("#widget-focus", w.focus);
  show("#widget-nowplaying", w.nowPlaying);
  if (!w.weather) show("#weather-pill", false);
  const anyWidget = w.weather || w.focus || w.nowPlaying;
  const aside = document.querySelector(".widgets");
  if (aside) aside.hidden = !anyWidget;
  $("#home").classList.toggle("no-widgets", !anyWidget);
  document.querySelectorAll("[data-home-widget]").forEach((c) => {
    c.checked = !!w[c.dataset.homeWidget];
  });
}
function setWallpaper(name, mirror = true) {
  if (!WALLPAPERS.includes(name)) return;
  if (name === "custom" && !loadCustomWallpaper()) return;
  ui.ntp.wallpaper = name; saveNtp(); applyHomePrefs();
  renderWallpaperPickers();
  if (mirror) {
    ui.coreWallpaperSeen = name;
    call("updateSettings", { homeWallpaper: name });
    if (state.settings) state.settings.homeWallpaper = name;
  }
}
function removeCustomWallpaper() {
  try { localStorage.removeItem(CUSTOM_WALLPAPER_KEY); } catch { /* ignore */ }
  if (ui.ntp.wallpaper === "custom") setWallpaper("ember");
  else renderWallpaperPickers();
  showNotice("Your wallpaper photo was removed from this profile.");
}
async function handleWallpaperFile(file) {
  if (!file) return;
  if (!/^image\//.test(file.type || "")) {
    showNotice("Choose an image file for your wallpaper."); return;
  }
  if (file.size > 25 * 1024 * 1024) {
    showNotice("That image is over 25 MB — choose a smaller one."); return;
  }
  try {
    const bitmap = await createImageBitmap(file);
    const encode = (maxDim, quality) => {
      const scale = Math.min(1, maxDim / Math.max(bitmap.width, bitmap.height));
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round(bitmap.width * scale));
      canvas.height = Math.max(1, Math.round(bitmap.height * scale));
      canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
      let url = canvas.toDataURL("image/webp", quality);
      if (!url.startsWith("data:image/webp"))
        url = canvas.toDataURL("image/jpeg", quality);
      return url;
    };
    // HD copy first; shrink only if profile storage refuses it.
    let stored = false;
    for (const [dim, q] of [[2048, 0.85], [1600, 0.78], [1280, 0.72]]) {
      try {
        localStorage.setItem(CUSTOM_WALLPAPER_KEY, JSON.stringify(
          { name: file.name.replace(/\.[^.]+$/, "").slice(0, 60) || "Your photo",
            dataUrl: encode(dim, q) }));
        stored = true; break;
      } catch { /* quota: try smaller */ }
    }
    if (bitmap.close) bitmap.close();
    if (!stored) {
      showNotice("Couldn't save that photo in this profile — storage is full.");
      return;
    }
    setWallpaper("custom");
    showNotice("Wallpaper saved in this profile on this device.");
  } catch {
    showNotice("Oxide couldn't read that image — try a JPG, PNG or WebP.");
  }
}
function wallpaperTile(def, custom) {
  const selected = ui.ntp.wallpaper === def.id;
  const b = el("button", "wallpaper-swatch" + (custom && !custom.dataUrl ? " wp-upload" : ""));
  b.type = "button"; b.dataset.wallpaper = def.id;
  b.setAttribute("aria-pressed", String(selected));
  b.setAttribute("aria-label", custom && !custom.dataUrl
    ? "Upload your own wallpaper photo" : def.name + " wallpaper");
  b.title = def.name;
  const art = el("span", "wp-art");
  if (custom && !custom.dataUrl) {
    art.appendChild(icon("upload"));
  } else {
    const img = el("img", "wp-thumb");
    img.src = custom ? custom.dataUrl : def.thumb;
    img.alt = ""; img.loading = "lazy"; img.draggable = false;
    art.appendChild(img);
  }
  if (selected) {
    const check = el("span", "wp-check");
    check.appendChild(icon("check", "icon-sm"));
    art.appendChild(check);
  }
  b.append(art, el("span", "wp-name", def.name));
  b.onclick = () => {
    if (custom && !custom.dataUrl) $("#wallpaper-file").click();
    else setWallpaper(def.id);
  };
  return b;
}
function renderWallpaperPickers() {
  const custom = loadCustomWallpaper();
  const sig = ui.ntp.wallpaper + "|" + (custom ? custom.name + custom.dataUrl.length : "");
  for (const gridId of ["#wallpaper-grid", "#settings-wallpaper-grid"]) {
    const grid = $(gridId);
    if (!grid || grid.dataset.sig === sig) continue;
    grid.dataset.sig = sig;
    grid.innerHTML = "";
    for (const def of WALLPAPER_DEFS) grid.appendChild(wallpaperTile(def, null));
    grid.appendChild(wallpaperTile(
      { id: "custom", name: custom ? "Your photo" : "Upload" },
      custom || {}));
  }
  for (const hostId of ["#wallpaper-actions", "#settings-wallpaper-actions"]) {
    const host = $(hostId);
    if (!host || host.dataset.sig === sig) continue;
    host.dataset.sig = sig;
    host.innerHTML = "";
    const upload = el("button", "btn ghost wp-action");
    upload.type = "button";
    upload.append(icon("upload", "icon-sm"),
      document.createTextNode(custom ? "Replace photo" : "Upload your own"));
    upload.onclick = () => $("#wallpaper-file").click();
    host.appendChild(upload);
    if (custom) {
      const remove = el("button", "btn ghost wp-action");
      remove.type = "button";
      remove.append(icon("trash", "icon-sm"),
        document.createTextNode("Remove photo"));
      remove.onclick = removeCustomWallpaper;
      host.appendChild(remove);
    }
    if (ui.ntp.wallpaper !== "ember") {
      const reset = el("button", "btn ghost wp-action");
      reset.type = "button";
      reset.append(icon("rotate-cw", "icon-sm"),
        document.createTextNode("Reset to Ember Hills"));
      reset.onclick = () => setWallpaper("ember");
      host.appendChild(reset);
    }
  }
}
function renderHomeCustomize() {
  renderWallpaperPickers();
  const host = $("#home-widget-toggles");
  if (!host || host.childElementCount) { applyHomePrefs(); return; }
  for (const [key, label, ic] of HOME_WIDGETS) {
    const row = el("label", "home-widget-toggle");
    const span = el("span"); span.append(icon(ic, "icon-sm"), document.createTextNode(label));
    const box = el("input"); box.type = "checkbox"; box.dataset.homeWidget = key;
    box.setAttribute("aria-label", "Show " + label + " on Home");
    box.onchange = () => {
      ui.ntp.widgets = { ...defaultHomeWidgets(), ...(ui.ntp.widgets || {}) };
      ui.ntp.widgets[key] = box.checked;
      saveNtp(); applyHomePrefs();
    };
    row.append(span, box); host.appendChild(row);
  }
  applyHomePrefs();
}
function topSites() {
  const pinnedHosts = new Set(ui.ntp.pinned.map((x) => hostOf(x.url)));
  const byHost = new Map();
  for (const h of state.history || []) {
    if (!/^https?:\/\//.test(h.url || "")) continue;
    const host = hostOf(h.url);
    if (!host || pinnedHosts.has(host) || ui.ntp.hiddenTop.includes(host))
      continue;
    const cur = byHost.get(host) || { host, title: h.title || host,
      url: h.url, count: 0, last: 0 };
    cur.count++;
    const when = new Date(h.visitedAt).getTime() || 0;
    if (when >= cur.last) { cur.last = when; cur.title = h.title || host; cur.url = h.url; }
    byHost.set(host, cur);
  }
  return [...byHost.values()]
    .sort((a, b) => b.count - a.count || b.last - a.last).slice(0, 6);
}
function renderTiles() {
  const tiles = $("#tiles");
  if (!tiles) return;
  const tops = topSites();
  if (!sigChanged("ntp", [ui.ntp, tops, state.favicons])) return;
  tiles.innerHTML = "";
  ui.ntp.pinned.forEach((pin, i) => {
    const wrap = el("span", "tile-wrap");
    const b = el("button", "tile");
    b.style.animationDelay = (i * 55) + "ms";
    const letter = el("i", null, (pin.title || hostOf(pin.url) || "O")[0].toUpperCase());
    letter.setAttribute("aria-hidden", "true");
    const logo = pinLogo(pin.url);
    const pinIcon = logo || cachedFavicon(pin.url);
    if (pinIcon) {
      letter.textContent = "";
      const img = iconImg(pinIcon, logo ? "tile-logo-img" : "tile-favicon-img", () => {
        letter.textContent = (pin.title || hostOf(pin.url) || "O")[0].toUpperCase();
      });
      if (logo) img.dataset.logo = logo.split("/").pop().replace(".svg", "");
      letter.appendChild(img);
    }
    b.append(letter, document.createTextNode(pin.title && !/^https?:\/\//.test(pin.title) ? pin.title : hostOf(pin.url)));
    b.title = pin.url;
    b.setAttribute("aria-label", `Open ${pin.title || pin.url}`);
    b.onclick = () => navigate(pin.url);
    const edit = el("button", "tile-edit");
    edit.appendChild(icon("pencil"));
    edit.title = `Edit ${pin.title || pin.url}`;
    edit.setAttribute("aria-label", edit.title);
    edit.onclick = () => startEditShortcut(pin);
    const unpin = el("button", "tile-pin");
    unpin.appendChild(icon("x"));
    unpin.title = `Unpin ${pin.title || pin.url}`;
    unpin.setAttribute("aria-label", unpin.title);
    unpin.onclick = () => unpinShortcut(pin.url);
    wrap.append(b, edit, unpin);
    tiles.appendChild(wrap);
  });
  const addWrap = el("span", "tile-wrap");
  const add = el("button", "tile tile-add");
  const plus = el("i");
  plus.setAttribute("aria-hidden", "true");
  plus.appendChild(icon("plus"));
  add.append(plus, document.createTextNode("Add"));
  add.setAttribute("aria-label", "Add shortcut");
  add.onclick = () => {
    ui.editingShortcutUrl = null;
    $("#shortcut-add-name").value = ""; $("#shortcut-add-url").value = "";
    $("#shortcut-add-form").querySelector('[type="submit"]').textContent = "Pin shortcut";
    const form = $("#shortcut-add-form");
    form.hidden = false;
    $("#shortcut-add-url").focus();
  };
  addWrap.appendChild(add);
  tiles.appendChild(addWrap);
  const host = $("#top-sites");
  host.innerHTML = "";
  host.appendChild(el("h3", null, "Top sites"));
  if (!tops.length) {
    host.appendChild(el("p", "top-sites-empty",
      "Your most-visited sites will appear here, counted from history " +
      "on this device only."));
    return;
  }
  const list = el("div", "top-sites-list");
  for (const site of tops) {
    const chip = el("span", "top-site");
    const open = el("button", "ts-open");
    const siteTitle = site.title && site.title !== site.host &&
      !/^https?:\/\//.test(site.title) ? site.title : site.host;
    const tsGrow = el("span", "ts-grow");
    tsGrow.append(el("span", "ts-title", siteTitle),
      el("span", "ts-host", site.host));
    open.append(favicon(site.url), tsGrow,
      el("span", "ts-count", site.count + (site.count === 1 ? " visit" : " visits")));
    open.title = siteTitle + " — " + site.url;
    open.setAttribute("aria-label", `Open ${siteTitle}`);
    open.onclick = () => navigate(site.url);
    const pin = el("button", "ts-btn");
    pin.appendChild(icon("pin"));
    pin.title = `Pin ${site.host} to Home shortcuts`;
    pin.setAttribute("aria-label", pin.title);
    pin.onclick = () => pinShortcut(site.title && site.title !== site.host ? site.title : site.host, site.url);
    const hide = el("button", "ts-btn");
    hide.appendChild(icon("x"));
    hide.title = `Hide ${site.host} from Top Sites`;
    hide.setAttribute("aria-label", hide.title);
    hide.onclick = () => {
      ui.ntp.hiddenTop.push(site.host);
      saveNtp();
      ui.sig.ntp = null;
      render();
    };
    chip.append(open, pin, hide);
    list.appendChild(chip);
  }
  host.appendChild(list);
}
// ---- tab hover preview (honest: only core-reported extras) ----
function tabMemoryText(t) {
  if (t.memoryBytes != null && !isNaN(t.memoryBytes))
    return fmtBytes(t.memoryBytes) + " memory";
  if (t.memoryMB != null && !isNaN(t.memoryMB))
    return Math.round(t.memoryMB) + " MB memory";
  if (typeof t.memory === "string" && t.memory) return t.memory;
  return "Memory not reported by this build";
}
function hideTabPreview() {
  clearTimeout(ui.tabPreviewTimer);
  ui.tabPreviewId = null;
  const pop = $("#tab-preview");
  if (pop) pop.hidden = true;
}
function showTabPreview(t, anchor) {
  if (MODE === "chrome" || !t || !anchor) return; // slim view: title tooltip
  const pop = $("#tab-preview");
  if (!pop) return;
  pop.innerHTML = "";
  pop.appendChild(el("h3", null, t.title || t.url));
  pop.appendChild(el("p", "tp-url", t.url));
  const thumb = el("div", "tp-thumb");
  if (t.thumbnail && /^data:image\//.test(t.thumbnail)) {
    const img = el("img");
    img.alt = "";
    img.src = t.thumbnail;
    thumb.appendChild(img);
  } else {
    thumb.textContent = "No preview image reported by this build";
  }
  pop.appendChild(thumb);
  const meta = el("div", "tp-meta");
  const pill = (text) => meta.appendChild(el("span", "pill muted-pill", text));
  pill(tabMemoryText(t));
  if (t.blocked) pill(t.blocked + " blocked");
  if (t.sleeping) pill("Sleeping");
  if (t.pinned) pill("Pinned");
  if (t.muted) pill("Muted");
  else if (t.audible) pill("Playing audio");
  if (t.kind && t.kind !== "standard") pill(t.kind);
  pop.appendChild(meta);
  const r = anchor.getBoundingClientRect();
  pop.hidden = false;
  const width = Math.min(300, innerWidth - 16);
  pop.style.left = Math.max(8, Math.min(r.left, innerWidth - width - 8)) + "px";
  pop.style.top = Math.max(8, Math.min(r.bottom + 8, innerHeight - 240)) + "px";
  ui.tabPreviewId = t.id;
}
function armTabPreview(t, anchor) {
  clearTimeout(ui.tabPreviewTimer);
  ui.tabPreviewTimer = setTimeout(() => showTabPreview(t, anchor), 450);
}

// ---- panels / popovers ----
const PANEL_TITLES = { history: "History", bookmarks: "Bookmarks", downloads: "Downloads",
  settings: "Settings", import: "Import from another browser", extensions: "Extensions",
  menu: "Menu", shield: "Oxide Shield", containers: "Containers", spaces: "Spaces",
  groups: "Tab groups", split: "Split view", reader: "Reader view",
  translate: "Translate", vault: "Vault", palette: "Command palette",
  shortcuts: "Keyboard shortcuts", media: "Download media",
  reading: "Reading list", notes: "Notes", sidepanel: "Side panel",
  privacy: "Privacy Policy" };
function openPanel(name) {
  if (name === "sidepanel") { setSidePanel(true); return; }
  if (MODE === "sidepanel") { navigate(`oxide://${name}`); return; }
  if (name === "palette" && MODE !== "chrome") { openPalette(); return; }
  if (MODE === "chrome") {
    // Panels/popovers would clip in the slim chrome view: load the
    // screen as an oxide:// page in the active tab's content view.
    const t = activeTab();
    if (t) call("navigate", t.id, `oxide://${name}`);
    closePopovers();
    return;
  }
  if (!ui.panel) rememberFocus("panelReturn");
  if (ui.sidePanelOpen && MODE !== "sidepanel") setSidePanel(false);
  ui.panel = name;
  closePopovers();
  if (name === "import" && state.import.status !== "running") resetImport();
  render();
  $("#panel-title").focus();
}
function closePanel() {
  if (MODE === "sidepanel") { navigate("oxide://home"); return; }
  ui.panel = null;
  if (ui.paletteOpen) closePalette();
  if (PANELS.includes(MODE)) { navigate("oxide://home"); return; }
  render();
  restoreFocus("panelReturn");
}
function closePopovers() {
  $("#shield-pop").hidden = true; $("#menu-pop").hidden = true;
  const sharePop = $("#share-pop"); if (sharePop) sharePop.hidden = true;
  const ctxPop = $("#ctx-pop"); if (ctxPop) ctxPop.hidden = true;
  const shareBtn = $("#share-btn");
  if (shareBtn) shareBtn.setAttribute("aria-expanded", "false");
  $("#group-pop").hidden = true; $("#split-pop").hidden = true;
  ui.mediaOpen = false;
  const mediaPop = $("#media-pop"); if (mediaPop) mediaPop.hidden = true;
  const mediaBtn = $("#media-btn");
  if (mediaBtn) mediaBtn.setAttribute("aria-expanded", "false");
  ui.dlBubbleOpen = false; ui.dlBubbleAuto = false;
  clearTimeout(ui.dlBubbleTimer);
  const dlPop = $("#downloads-pop"); if (dlPop) dlPop.hidden = true;
  for (const id of ["#ext-toolbar-pop", "#media-controls-pop", "#profile-pop"]) {
    const pop = $(id); if (pop) pop.hidden = true;
  }
  for (const id of ["#extensions-btn", "#media-controls-btn", "#profile-btn"]) {
    const b = $(id); if (b) b.setAttribute("aria-expanded", "false");
  }
  const dlBtn = $("#downloads-btn");
  if (dlBtn) dlBtn.setAttribute("aria-expanded", "false");
  hideTabPreview();
  $("#shield-btn").setAttribute("aria-expanded", "false");
  $("#menu-btn").setAttribute("aria-expanded", "false");
  const ratio = $("#split-ratio-btn");
  if (ratio) ratio.setAttribute("aria-expanded", "false");
}
// Esc/click-away close: also put focus back on the trigger.
function dismissPopovers() {
  const wasOpen = ["#shield-pop", "#menu-pop", "#group-pop", "#split-pop",
                   "#downloads-pop", "#media-pop", "#ext-toolbar-pop",
                   "#media-controls-pop", "#profile-pop", "#share-pop", "#ctx-pop"]
    .some((id) => !$(id).hidden);
  closePopovers();
  if (wasOpen) restoreFocus("popReturn");
}

// ---- bookmarks / history / downloads actions ----
function isBookmarked(url) { return state.bookmarks.some((b) => b.url === url); }
function addBookmark(title, url) {
  const bm = { id: nextLocalId++, title: title || hostOf(url) || url, url,
               folder: "Bookmarks", addedAt: Date.now() };
  state.bookmarks.unshift(bm);
  call("addBookmark", { title: bm.title, url: bm.url, folder: bm.folder });
  render();
}
function deleteBookmark(id) {
  state.bookmarks = state.bookmarks.filter((b) => b.id !== id);
  call("deleteBookmark", id); render();
}
function toggleBookmarkCurrent() {
  const t = activeTab();
  if (!t || !/^https?:\/\//.test(t.url)) return;
  const existing = state.bookmarks.find((b) => b.url === t.url);
  if (existing) deleteBookmark(existing.id); else addBookmark(t.title, t.url);
}
function armOrRun(key, btn, label, fn) {
  // Two-step confirm for destructive actions (no native dialogs in CEF chrome).
  if (ui.armed[key]) { ui.armed[key] = false; btn.textContent = label; fn(); return; }
  ui.armed[key] = true; btn.textContent = "Click again to confirm";
  setTimeout(() => { ui.armed[key] = false; if (btn.isConnected) btn.textContent = label; }, 4000);
}
function clearHistory() {
  state.history = []; call("clearHistory"); render();
}
const DL_ACTIONS = {
  downloading: [["pause", "Pause"], ["getrix", "Send to Getrix"], ["cancel", "Cancel"]],
  paused: [["resume", "Resume"], ["getrix", "Send to Getrix"], ["cancel", "Cancel"]],
  complete: [["open", "Open"], ["folder", "Show in folder"], ["remove", "Remove"]],
  failed: [["retry", "Retry"], ["getrix", "Send to Getrix"], ["remove", "Remove"]],
  cancelled: [["retry", "Retry"], ["remove", "Remove"]],
};
function dlPct(d) {
  return d.percent != null ? Math.max(0, Math.min(100, Math.round(d.percent)))
    : d.size ? Math.min(100, Math.round(((d.received || 0) / d.size) * 100)) : 0;
}
function downloadAction(act, d) {
  const map = { pause: ["pauseDownload", "paused"], resume: ["resumeDownload", "downloading"],
    cancel: ["cancelDownload", "cancelled"], retry: ["retryDownload", "downloading"] };
  if (act === "open") call("openDownload", d.id);
  else if (act === "folder") call("showDownloadInFolder", d.id);
  else if (act === "getrix") {
    const sent = call("sendDownloadToGetrix", d.id);
    if (!sentOrDemo(sent, "Getrix handoff")) return;
    d.handoff = "getrix";
    showNotice(sent ? `Sending “${d.filename}” to Getrix…`
      : "Demo: marked as handed to Getrix.");
  }
  else if (act === "remove") {
    call("removeDownload", d.id);
    state.downloads = state.downloads.filter((x) => x.id !== d.id);
  } else if (map[act]) {
    call(map[act][0], d.id); d.status = map[act][1];
    if (act === "retry") d.received = 0;
  }
  render();
}

// ---- Shield (Brave-parity popover + oxide://shield screen) ----
function ublockDefaultOn() {
  const v = state.shield.ublockDefault ?? state.settings.ublockDefault;
  // Core tri-state: "never" = not chosen yet and uBlock is wanted;
  // only an explicit opt-out turns the default off.
  return !(v === false || v === "off" || v === "false" || v === "0");
}
function ublockStatusText() {
  const sh = state.shield || {};
  if (!ublockDefaultOn())
    return "uBlock Origin is off by default — Shield is doing the blocking.";
  if (sh.standDown === true)
    return "Shield is standing down: uBlock Origin is handling blocking, " +
      "so the count above may not include everything uBlock stops.";
  if (sh.ublockInstalled === true)
    return "uBlock Origin is installed and on by default; Shield has not " +
      "reported standing down, so both may be active.";
  if (sh.ublockInstalled === false)
    return sh.ublockQueued
      ? "uBlock Origin is queued to install in the background — Shield is blocking until it lands."
      : "uBlock Origin isn't installed yet — Shield is blocking until it is.";
  return "uBlock Origin is on by default. This build hasn't reported " +
    "whether it is installed or whether Shield has stood down yet.";
}
function setUblockDefault(on) {
  const sent = call("setUblockDefault", on ? "on" : "off");
  if (!sent && !DEMO) {
    // Never fake it: revert the switch and say why.
    renderShield();
    showNotice("The uBlock default isn't available in this build yet — " +
      "Shield stays on either way.");
    return;
  }
  state.shield.ublockDefault = on ? "on" : "off";
  state.settings.ublockDefault = on ? "on" : "off";
  if (DEMO) state.shield.standDown = on && state.shield.ublockInstalled === true;
  render();
  showNotice(on ? "uBlock Origin will be on by default."
    : "uBlock Origin off by default — Shield keeps blocking.");
}
function shieldBreakdown(t) {
  if (!t) return "";
  const parts = [];
  if (t.blockedTrackers != null) parts.push(`${t.blockedTrackers} trackers`);
  if (t.blockedAds != null) parts.push(`${t.blockedAds} ads`);
  if (t.blockedScripts != null) parts.push(`${t.blockedScripts} scripts`);
  return parts.join(" · ");
}
function renderShield() {
  const t = activeTab();
  const host = t ? hostOf(t.url) : "";
  const internal = !host;
  const overrides = state.shield.siteOverrides || {};
  const siteOn = internal || overrides[host] !== false;
  const status = internal
    ? "Oxide page — Shield has nothing to block here."
    : siteOn ? `Shields are up for ${host}.`
    : `Shields are down for ${host} — ads and trackers are not blocked here.`;
  const breakdown = shieldBreakdown(t);
  const lists = state.shield.lists
    ? `${state.shield.lists} lists · updated ${state.shield.listsUpdatedMs
        ? new Date(state.shield.listsUpdatedMs).toLocaleDateString() : "not yet"}` +
      (state.shield.updateStatus ? ` · ${state.shield.updateStatus}` : "")
    : (state.shield.updateStatus || "not reported yet");
  const set = (id, text) => { const n = document.getElementById(id);
    if (n) n.textContent = text; };
  set("shield-site", host || "This site");
  set("shield-screen-site", host || "This site");
  set("shield-site-status", status);
  set("shield-screen-status", status);
  set("shield-blocked", t ? t.blocked || 0 : 0);
  set("shield-screen-blocked", t ? t.blocked || 0 : 0);
  set("shield-breakdown", breakdown);
  set("shield-screen-breakdown", breakdown);
  for (const id of ["shield-breakdown-row", "shield-screen-breakdown-row"]) {
    const n = document.getElementById(id); if (n) n.hidden = !breakdown;
  }
  const weekRow = $("#shield-week-row");
  if (weekRow) {
    weekRow.hidden = state.shield.blockedWeek == null;
    set("shield-week", state.shield.blockedWeek == null ? "—"
      : state.shield.blockedWeek.toLocaleString());
  }
  set("shield-level-note", state.shield.level === "aggressive"
    ? "Aggressive blocks more, including some first-party ads. A few sites may break."
    : "Standard blocks ads and known trackers. Sites work as expected.");
  set("shield-lists-pop", lists);
  set("shield-lists-status", lists);
  const ublockText = ublockStatusText();
  set("shield-ublock-status", ublockText);
  set("shield-screen-ublock-status", ublockText);
  set("set-ublock-status", ublockText);
  for (const id of ["shield-site-toggle", "shield-screen-toggle"]) {
    const n = document.getElementById(id);
    if (n) { n.checked = siteOn; n.disabled = internal;
      n.title = internal ? "No site to shield on an Oxide page" : ""; }
  }
  for (const id of ["shield-ublock-toggle", "shield-screen-ublock",
                    "set-ublock-default"]) {
    const n = document.getElementById(id);
    // The just-clicked switch already shows the choice; renderShield is
    // also the revert path when the bridge lacks setUblockDefault.
    if (n) n.checked = ublockDefaultOn();
  }
  renderShieldListsAll();
  syncSeg("shield-level", "level", state.shield.level);
  syncSeg("shield-screen-level", "level", state.shield.level);
  const btn = $("#shield-btn");
  if (btn) {
    btn.classList.toggle("off", !siteOn && !internal);
    btn.title = internal ? "Oxide Shield"
      : siteOn ? `Oxide Shield — up for ${host}` : `Oxide Shield — down for ${host}`;
  }
}
function setShieldSite(on) {
  const host = hostOf(activeTab() ? activeTab().url : "");
  if (!host) { renderShield(); return; }
  state.shield.siteOverrides =
    { ...(state.shield.siteOverrides || {}), [host]: on };
  call("setShieldSite", host, on);
  render();
  announce(on ? `Shields up for ${host}` : `Shields down for ${host}`);
}

// ---- core-state surfaces (permission / media / shield lists /
// vault autofill / default browser) ----
// Every field is optional: absent state renders an honest empty /
// "not reported yet" surface, and an absent bridge method produces a
// notice instead of a faked success (sentOrDemo). See header contract.
function originLabel(origin) {
  const raw = String(origin || "").trim();
  if (!raw) return "This site";
  return hostOf(raw) || raw.replace(/^https?:\/\//i, "").replace(/\/.*$/, "") || raw;
}
const PERMISSION_KINDS = {
  camera: ["video", "use your camera"],
  microphone: ["mic", "use your microphone"],
  mic: ["mic", "use your microphone"],
  audio: ["mic", "use your microphone"],
  location: ["map-pin", "know your location"],
  geolocation: ["map-pin", "know your location"],
  notifications: ["bell", "send you notifications"],
  notification: ["bell", "send you notifications"],
  clipboard: ["clipboard", "read your clipboard"],
  "clipboard-read": ["clipboard", "read your clipboard"],
  midi: ["music", "use MIDI devices"],
  usb: ["puzzle", "connect to a USB device"],
  serial: ["puzzle", "connect to a serial device"],
  bluetooth: ["wifi", "connect to a Bluetooth device"],
  "display-capture": ["monitor", "share your screen"],
  screen: ["monitor", "share your screen"],
  "file-system": ["folder", "access files on this device"],
  filesystem: ["folder", "access files on this device"],
  popups: ["grid", "open pop-up windows"],
  "automatic-downloads": ["download", "download multiple files"],
};
function permissionPrompt() {
  const p = state.permissionPrompt;
  return p && typeof p === "object" && p.id != null ? p : null;
}
function renderPermissionPrompt() {
  const banner = $("#permission-banner");
  if (!banner) return;
  const prompt = permissionPrompt();
  if (!prompt) {
    if (!banner.hidden) {
      banner.hidden = true;
      if (banner.contains(document.activeElement)) restoreFocus("permReturn");
      ui.permPromptId = null;
      syncChromeHeight();
    }
    return;
  }
  const kind = String(prompt.kind || "").toLowerCase();
  const [ic, verb] = PERMISSION_KINDS[kind] ||
    ["shield", kind ? `use ${kind.replace(/[-_]/g, " ")}` : "use a device feature"];
  const origin = originLabel(prompt.origin);
  const label = String(prompt.label || "").trim();
  $("#permission-icon-use").setAttribute("href", "#i-" + ic);
  $("#permission-title").textContent = label || `${origin} wants to ${verb}`;
  $("#permission-desc").textContent =
    `${origin} is asking for permission. Block is the safe choice — ` +
    "you can change remembered choices in Settings → Site settings.";
  const wasHidden = banner.hidden;
  const isNew = ui.permPromptId !== prompt.id;
  banner.hidden = false;
  if (isNew) {
    ui.permPromptId = prompt.id;
    $("#permission-remember").checked = false;
    rememberFocus("permReturn");
    announce($("#permission-title").textContent +
      ". Choose Allow or Block in the permission banner.");
    // Move focus to the banner itself (not Allow) so keyboard and
    // screen-reader users land on the decision without a preselected
    // dangerous default; Tab reaches Remember / Block / Allow.
    banner.focus({ preventScroll: true });
  }
  if (isNew || wasHidden) requestAnimationFrame(syncChromeHeight);
}
function renderExtInstallPrompt() {
  const banner = $("#ext-install-banner");
  if (!banner) return;
  const p = state.pendingExtension;
  if (!p || !p.id) { banner.hidden = true; return; }
  const extIcon = $("#ext-install-icon");
  if (extIcon) {
    extIcon.replaceChildren();
    if (p.icon && /^data:image\//.test(p.icon))
      extIcon.appendChild(iconImg(p.icon, "entity-icon-img", () => {
        extIcon.textContent = (p.name || "E")[0].toUpperCase();
      }));
    else extIcon.textContent = (p.name || "E")[0].toUpperCase();
  }
  $("#ext-install-title").textContent =
    `Add \u201C${p.name || "extension"}\u201D to Oxide?`;
  $("#ext-install-desc").textContent =
    `Version ${p.version || "?"} \u00B7 risk: ${p.risk || "unknown"}. ` +
    "It can:" ;
  const list = $("#ext-install-perms");
  list.replaceChildren(...(p.permissions && p.permissions.length
    ? p.permissions : ["No special permissions"])
    .map((line) => el("li", "", String(line))));
  if (banner.hidden) { banner.hidden = false; banner.focus({ preventScroll: true }); }
}
function decideExtInstall(confirm) {
  const p = state.pendingExtension;
  if (!p || !p.id) return;
  call(confirm ? "webstoreConfirm" : "webstoreCancel", p.id);
  state.pendingExtension = null;
  renderExtInstallPrompt();
  announce(confirm ? `Adding ${p.name || "extension"} to Oxide.`
    : "Extension install cancelled.");
}
function decidePermission(decision) {
  const prompt = permissionPrompt();
  if (!prompt) return;
  const remember = !!$("#permission-remember").checked;
  const sent = call("permissionDecision", prompt.id, decision, remember);
  if (!sentOrDemo(sent, "Site permissions")) return; // keep banner up
  state.permissionPrompt = null;
  ui.permPromptId = null;
  renderPermissionPrompt();
  announce(decision === "allow"
    ? `Allowed for ${originLabel(prompt.origin)}${remember ? ", remembered" : ""}.`
    : `Blocked for ${originLabel(prompt.origin)}${remember ? ", remembered" : ""}.`);
  render();
}

// ---- media panel / popover ----
function mediaItems() {
  if (!Array.isArray(state.mediaItems)) return null; // not reported
  return state.mediaItems.map((item) =>
    typeof item === "string" ? { url: item } : item)
    .filter((item) => item && item.url);
}
function mediaKindIcon(item) {
  const kind = String(item.kind || item.type || "").toLowerCase();
  if (kind.includes("audio") || /\.(mp3|m4a|ogg|opus|wav|flac)(\?|#|$)/i.test(item.url))
    return "music";
  if (kind.includes("image") || /\.(jpe?g|png|gif|webp|avif)(\?|#|$)/i.test(item.url))
    return "image";
  return "film";
}
function mediaMeta(item) {
  const parts = [];
  const kind = String(item.kind || item.type || "").trim();
  if (kind) parts.push(kind);
  if (item.format) parts.push(String(item.format));
  if (item.quality) parts.push(String(item.quality));
  if (item.size != null) parts.push(fmtBytes(item.size));
  if (item.duration) parts.push(String(item.duration));
  const host = hostOf(item.url);
  if (host) parts.push(host);
  return parts.join(" · ");
}
function renderMediaList(host) {
  if (!host) return;
  const items = mediaItems();
  const sig = JSON.stringify(items);
  if (host.dataset.sig === sig && host.childNodes.length) return;
  host.dataset.sig = sig;
  host.innerHTML = "";
  if (items === null) {
    host.appendChild(el("p", "surface-note",
      "Media detection hasn't been reported by this build yet. When the " +
      "core finds downloadable video, audio or images on a page, they " +
      "will be listed here — nothing is fetched to build this list."));
    return;
  }
  if (!items.length) {
    host.appendChild(el("p", "surface-note",
      "No downloadable media found on this page."));
    return;
  }
  for (const item of items) {
    const row = el("div", "media-row");
    const tile = el("span", "media-kind");
    tile.setAttribute("aria-hidden", "true");
    tile.appendChild(icon(mediaKindIcon(item)));
    const grow = el("span", "grow");
    const title = el("span", "t",
      item.title || item.name || hostOf(item.url) || "Media file");
    title.title = item.url;
    grow.append(title, el("span", "u", mediaMeta(item) || item.url));
    const btn = el("button", "btn");
    btn.type = "button";
    const downloadable = item.downloadable !== false &&
      item.class !== "stream" && item.class !== "session-only";
    if (!downloadable) {
      btn.disabled = true;
      btn.textContent = item.class === "session-only"
        ? "Session only" : "Stream — can't download";
    } else {
      btn.append(icon("download", "icon-sm"),
        document.createTextNode("Download"));
    }
    btn.setAttribute("aria-label",
      `Download ${item.title || item.name || "media"} from ${hostOf(item.url) || "this page"}`);
    btn.onclick = () => {
      const sent = call("downloadMedia", item.url);
      if (!sentOrDemo(sent, "Media download")) return;
      showNotice(DEMO ? "Demo: no media was downloaded."
        : "Downloading media — see Downloads for progress.");
      if (!DEMO) announce("Media download started.");
    };
    row.append(tile, grow, btn);
    host.appendChild(row);
  }
}
function renderMedia() {
  const items = mediaItems();
  const count = items ? items.length : 0;
  const badge = $("#media-badge");
  if (badge) { badge.hidden = !count; badge.textContent = count > 99 ? "99+" : count; }
  const btn = $("#media-btn");
  if (btn) btn.setAttribute("aria-label", items === null
    ? "Download media on this page"
    : count ? `Download media on this page, ${count} found`
    : "Download media on this page, none found");
  renderMediaList($("#media-pop-list"));
  renderMediaList($("#media-screen-list"));
  const status = $("#media-screen-status");
  if (status) status.textContent = items === null
    ? "Media detection hasn't been reported by this build yet."
    : count ? `${count} media item${count === 1 ? "" : "s"} found on this page. ` +
        "Downloads are saved on this device (or handed to Getrix if you enabled that)."
    : "Play a video or audio on this page and Oxide will list it here.";
}
function openMediaPopover(anchor) {
  if (MODE === "chrome") { openPanel("media"); return; }
  const pop = $("#media-pop"), show = pop.hidden;
  closePopovers();
  pop.hidden = !show;
  ui.mediaOpen = show;
  $("#media-btn").setAttribute("aria-expanded", String(show));
  if (show) {
    ui.popReturn = anchor || $("#media-btn");
    renderMedia();
    const first = pop.querySelector(
      "#media-pop-list button:not([disabled]), button:not([disabled])");
    if (first) first.focus();
  }
}

// ---- per-list Shield toggles ----
function shieldLists() {
  if (Array.isArray(state.shieldLists)) return state.shieldLists;
  if (state.shield && Array.isArray(state.shield.lists)) return state.shield.lists;
  return null; // not reported (shield.lists may be a plain count)
}
function renderShieldLists(host) {
  if (!host) return;
  const lists = shieldLists();
  const sig = JSON.stringify(lists);
  if (host.dataset.sig === sig && host.childNodes.length) return;
  // Rebuilding must not drop keyboard focus from the toggle in use.
  const activeId = host.contains(document.activeElement)
    ? document.activeElement.dataset.listId : null;
  host.dataset.sig = sig;
  host.innerHTML = "";
  if (lists === null) {
    host.appendChild(el("p", "surface-note",
      "Per-list controls haven't been reported by this build yet — " +
      "Shield still applies its lists as a whole."));
    return;
  }
  if (!lists.length) {
    host.appendChild(el("p", "surface-note",
      "No filter lists reported yet. Lists download at runtime and " +
      "update daily; they are never bundled."));
    return;
  }
  for (const list of lists) {
    const id = list.id != null ? list.id : (list.name || list.title || "");
    const name = list.name || list.title || String(id) || "Filter list";
    const row = el("div", "shield-list-row");
    const label = el("label");
    const grow = el("span", "grow");
    const meta = [list.description, list.category,
      list.rules != null ? `${Number(list.rules).toLocaleString()} rules` : "",
      list.updatedMs ? `updated ${fmtWhen(list.updatedMs)}` : ""]
      .filter(Boolean).join(" · ");
    grow.append(el("span", "t", name));
    if (meta) grow.appendChild(el("span", "u", meta));
    const toggle = el("input");
    toggle.type = "checkbox";
    toggle.checked = list.enabled !== false;
    toggle.dataset.listId = String(id);
    toggle.setAttribute("aria-label", `${name} filter list`);
    toggle.onchange = () => {
      const enabled = toggle.checked;
      const sent = call("shieldListToggle", id, enabled);
      if (!sentOrDemo(sent, "Per-list Shield controls")) {
        toggle.checked = !enabled; // revert, never fake it
        return;
      }
      list.enabled = enabled;
      for (const h of document.querySelectorAll(
          "#shield-list-toggles-pop,#shield-list-toggles-screen," +
          "#shield-list-toggles-settings"))
        h.dataset.sig = "";
      renderShieldListsAll();
      announce(`${name} list ${enabled ? "on" : "off"}.`);
    };
    label.append(grow, toggle);
    row.appendChild(label);
    host.appendChild(row);
  }
  if (activeId != null) {
    const again = host.querySelector(
      `input[data-list-id="${CSS.escape(activeId)}"]`);
    if (again) again.focus({ preventScroll: true });
  }
}
function renderShieldListsAll() {
  renderShieldLists($("#shield-list-toggles-pop"));
  renderShieldLists($("#shield-list-toggles-screen"));
  renderShieldLists($("#shield-list-toggles-settings"));
}

// ---- vault autofill ----
function vaultAutofillInfo() {
  const raw = (state.vault && state.vault.autofill) ?? state.vaultAutofill;
  if (raw == null) return null; // not reported
  if (typeof raw === "boolean") return { available: raw };
  if (typeof raw === "string") return { status: raw };
  return typeof raw === "object" ? raw : null;
}
function vaultAutofillStatus() {
  const vault = state.vault || {};
  const info = vaultAutofillInfo();
  const host = hostOf(activeTab() ? activeTab().url : "");
  if (info && info.status) return String(info.status);
  if (!vault.exists)
    return "No vault yet — create one to autofill logins on this device.";
  if (!vault.unlocked)
    return "Vault is locked — unlock it to autofill this page.";
  if (info && (info.available === false || info.count === 0))
    return host ? `No saved login for ${host}.`
      : "No saved login for this page.";
  if (info && (info.available || info.count > 0 || info.site || info.username))
    return `Ready to autofill${info.site || host ? ` for ${info.site || host}` : ""}` +
      `${info.username ? ` as ${info.username}` : ""}. ` +
      "Passwords stay in the encrypted local vault until you confirm.";
  return "Autofill status not reported yet — unlock the vault, then " +
    "use the key button in the address bar on a login page.";
}
function renderVaultAutofill() {
  const info = vaultAutofillInfo();
  const vault = state.vault || {};
  const ready = !!(vault.unlocked && info &&
    (info.available || info.count > 0 || info.site || info.username));
  const btn = $("#vault-autofill-btn");
  if (btn) {
    btn.classList.toggle("ready", ready);
    btn.setAttribute("aria-disabled", String(!ready));
    btn.title = vaultAutofillStatus();
    btn.setAttribute("aria-label", `Autofill from vault. ${vaultAutofillStatus()}`);
  }
  const status = $("#set-vault-autofill-status");
  if (status) status.textContent = vaultAutofillStatus();
}
function runVaultAutofill() {
  const vault = state.vault || {};
  const info = vaultAutofillInfo();
  if (!vault.exists || !vault.unlocked) {
    showNotice(vaultAutofillStatus());
    openPanel("vault");
    return;
  }
  if (info && (info.available === false || info.count === 0)) {
    showNotice(vaultAutofillStatus());
    return;
  }
  const sent = call("vaultAutofill");
  if (!sentOrDemo(sent, "Vault autofill")) return;
  showNotice(DEMO ? "Demo: nothing was autofilled."
    : "Autofilling from your local vault…");
}

// ---- default browser ----
function defaultBrowserInfo() {
  const raw = state.defaultBrowser;
  if (raw == null) return null; // not reported
  if (typeof raw === "boolean") return { isDefault: raw };
  if (typeof raw === "string")
    return { isDefault: raw === "default" || raw === "yes",
      status: { default: "Oxide is your default browser.",
        "not-default": "Another browser is your default browser.",
        unknown: "Default-browser status could not be read." }[raw] || raw };
  return typeof raw === "object" ? raw : null;
}
function renderDefaultBrowser() {
  const status = $("#default-browser-status");
  const btn = $("#default-browser-btn");
  if (!status || !btn) return;
  const info = defaultBrowserInfo();
  const isDefault = !!(info && (info.isDefault ?? info.default));
  status.textContent = ui.defaultBrowserBusy
    ? "Opening your system default-browser settings… Oxide becomes " +
      "the default only when you confirm there."
    : info === null ? "Not reported by this build yet. Oxide never " +
        "changes the OS default without your click."
    : info.status ? String(info.status)
    : isDefault ? "Oxide is your default browser."
    : `${info.name || "Another browser"} is your default browser.`;
  btn.disabled = isDefault || ui.defaultBrowserBusy ||
    (info && info.canSet === false);
  btn.textContent = isDefault ? "Oxide is default" : "Make Oxide default";
}
function makeDefaultBrowser() {
  const sent = call("makeDefaultBrowser");
  if (!sentOrDemo(sent, "Setting the default browser")) return;
  if (DEMO) { showNotice("Demo: the OS default was not changed."); return; }
  // Never claim success: the OS owns this choice; state.defaultBrowser
  // confirming isDefault is the only proof.
  ui.defaultBrowserBusy = true;
  renderDefaultBrowser();
  showNotice("Confirm Oxide in your system default-browser settings.");
  setTimeout(() => { ui.defaultBrowserBusy = false; renderDefaultBrowser(); },
    15000);
}

// ---- downloads bubble (toolbar badge + popover) ----
function openDownloadsBubble(auto) {
  if (MODE === "chrome") { openPanel("downloads"); return; }
  const wasOpen = ui.dlBubbleOpen;
  closePopovers();
  ui.dlBubbleOpen = true; ui.dlBubbleAuto = !!auto;
  ui.dlUnseenDone.clear();
  $("#downloads-pop").hidden = false;
  $("#downloads-btn").setAttribute("aria-expanded", "true");
  renderDownloadsBubble(true);
  renderDownloadBadge();
  if (auto) {
    // Notification-style: never steal focus, fade away if untouched.
    announce("Download started — details in the downloads bubble");
    clearTimeout(ui.dlBubbleTimer);
    ui.dlBubbleTimer = setTimeout(() => {
      const pop = $("#downloads-pop");
      if (ui.dlBubbleAuto && pop && !pop.contains(document.activeElement) &&
          !pop.matches(":hover")) closePopovers();
    }, 12000);
  } else if (!wasOpen) {
    ui.popReturn = $("#downloads-btn");
    const first = $("#downloads-pop").querySelector(
      ".dl-pop-actions button, #downloads-pop-open");
    if (first) first.focus();
  }
}
function renderDownloadBadge() {
  if (ui.panel === "downloads") ui.dlUnseenDone.clear();
  const active = state.downloads.filter((d) => d.status === "downloading");
  const badge = $("#downloads-badge");
  const unseen = ui.dlUnseenDone.size;
  badge.hidden = !active.length && !unseen;
  badge.textContent = active.length ? active.length : unseen;
  badge.classList.toggle("done", !active.length && !!unseen);
  const btn = $("#downloads-btn");
  btn.setAttribute("aria-label", active.length
    ? `Downloads, ${active.length} in progress` +
      (active.length === 1 ? `, ${dlPct(active[0])} percent` : "")
    : unseen ? `Downloads, ${unseen} finished` : "Downloads");
  btn.title = active.length === 1
    ? `Downloads — ${active[0].filename} ${dlPct(active[0])}%`
    : "Downloads (Ctrl+J)";
}
function renderDownloadsBubble(force) {
  const pop = $("#downloads-pop");
  if (!pop || pop.hidden) return;
  if (!force && !sigChanged("dl-bubble", state.downloads)) return;
  ui.sig["dl-bubble"] = JSON.stringify(state.downloads);
  const list = $("#downloads-pop-list");
  // Progress pushes rebuild rows; keep keyboard focus on the same action.
  const focused = document.activeElement;
  const focusKey = focused && pop.contains(focused)
    ? focused.dataset.dlKey : null;
  list.innerHTML = "";
  if (!state.downloads.length) {
    list.appendChild(el("p", "muted small dl-pop-empty",
      "No downloads yet. Files you download will appear here."));
  }
  for (const d of state.downloads.slice(0, 5)) {
    const row = el("div", "dl-pop-row");
    row.appendChild(favicon(d.url));
    const grow = el("span", "grow");
    grow.appendChild(el("span", "t", d.filename));
    grow.appendChild(el("span", "u",
      (d.size != null ? `${fmtBytes(d.received || 0)} of ${fmtBytes(d.size)} · ` : "") +
      `${hostOf(d.url) || d.path || ""}` +
      (d.handoff === "getrix" ? " · via Getrix" : "")));
    if (d.status === "downloading" || d.status === "paused") {
      const bar = el("div", "progress dl-progress");
      bar.setAttribute("role", "progressbar");
      bar.setAttribute("aria-label", `Downloading ${d.filename}`);
      bar.setAttribute("aria-valuemin", "0");
      bar.setAttribute("aria-valuemax", "100");
      bar.setAttribute("aria-valuenow", String(dlPct(d)));
      const fill = el("span"); fill.style.width = dlPct(d) + "%";
      bar.appendChild(fill); grow.appendChild(bar);
    }
    const status = el("span", `status ${d.status}`,
      d.status === "downloading" ? `${dlPct(d)}%` : d.status);
    const actions = el("span", "row-actions dl-pop-actions");
    for (const [act, label] of DL_ACTIONS[d.status] || []) {
      const b = el("button", act === "remove" || act === "cancel" ? "danger" : "",
        label);
      b.dataset.dlKey = `${act}:${d.id}`;
      b.setAttribute("aria-label", `${label}: ${d.filename}`);
      b.onclick = () => { ui.dlBubbleAuto = false; downloadAction(act, d); };
      actions.appendChild(b);
    }
    row.append(grow, status, actions);
    list.appendChild(row);
  }
  if (state.downloads.length > 5)
    list.appendChild(el("p", "muted small dl-pop-empty",
      `+ ${state.downloads.length - 5} more in All downloads`));
  if (focusKey) {
    const again = list.querySelector(`[data-dl-key="${CSS.escape(focusKey)}"]`);
    if (again) again.focus();
  }
}
// New-download detection on every render (not just the downloads
// panel): badge, announcements and the auto-showing bubble.
function checkDownloadChanges() {
  const ids = new Set(state.downloads.map((d) => String(d.id)));
  if (!ui.dlSeenIds) { // first render seeds; existing files don't pop
    ui.dlSeenIds = ids;
    ui.dlStatus = Object.fromEntries(
      state.downloads.map((d) => [d.id, d.status]));
    return;
  }
  let fresh = false;
  for (const d of state.downloads) {
    const prev = ui.dlStatus ? ui.dlStatus[d.id] : undefined;
    if (!ui.dlSeenIds.has(String(d.id))) {
      if (d.status === "downloading" || d.status === "paused") fresh = true;
    } else if (prev && prev !== d.status &&
        ["complete", "failed", "cancelled", "paused"].includes(d.status)) {
      announce(`Download ${d.status}: ${d.filename}`);
      if (d.status === "complete" && !ui.dlBubbleOpen &&
          ui.panel !== "downloads") ui.dlUnseenDone.add(String(d.id));
    }
  }
  ui.dlSeenIds = ids;
  ui.dlStatus = Object.fromEntries(state.downloads.map((d) => [d.id, d.status]));
  if (fresh) {
    const badge = $("#downloads-badge");
    if (badge) { badge.classList.remove("pulse");
      void badge.offsetWidth; badge.classList.add("pulse"); }
    if (MODE !== "chrome" && ui.panel !== "downloads" && !ui.paletteOpen)
      openDownloadsBubble(true);
    else announce("Download started");
  }
}

// ---- settings ----
function updateSettings(patch) {
  Object.assign(state.settings, patch);
  if (patch.shieldLevel) state.shield.level = patch.shieldLevel;
  if (patch.ublockDefault) state.shield.ublockDefault = patch.ublockDefault;
  call("updateSettings", patch);
  render();
}
function setShieldLevel(level) {
  state.shield.level = level; state.settings.shieldLevel = level;
  call("setShieldLevel", level); render();
}
function applyTheme(choice) {
  const resolved = choice === "system"
    ? (window.matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark")
    : choice;
  document.documentElement.dataset.theme = resolved === "light" ? "light" : "dark";
}

// ---- onboarding ----
function openOnboarding() {
  if (MODE === "chrome") {
    const t = activeTab();
    if (t) call("navigate", t.id, "oxide://onboarding");
    closePopovers();
    return;
  }
  rememberFocus("obReturn");
  ui.onboardingOpen = true; ui.obStep = 1;
  ui.obChoices = { shieldLevel: state.shield.level, theme: state.settings.theme,
    searchEngine: state.settings.searchEngine, importAfter: false,
    ublock: ublockDefaultOn(), profileName: "",
    translateProvider: state.settings.translateProvider || "google", sync: false };
  closePopovers(); render();
  $("#ob-next").focus();
}
function finishOnboarding(skipped) {
  const choices = { ...ui.obChoices, skipped: !!skipped };
  ui.onboardingOpen = false;
  state.onboarding.completed = true;
  if (!skipped) {
    const patch = { theme: choices.theme, searchEngine: choices.searchEngine,
      shieldLevel: choices.shieldLevel,
      translateProvider: choices.translateProvider };
    const profile = (choices.profileName || "").trim();
    if (profile) {
      patch.profileName = profile;
      const names = profileNames();
      if (!names.includes(profile)) patch.profiles = [...names, profile].join(",");
    }
    updateSettings(patch);
    call("setShieldLevel", choices.shieldLevel);
    call("setUblockDefault", choices.ublock ? "on" : "off");
    state.settings.ublockDefault = choices.ublock ? "on" : "off";
    state.shield.ublockDefault = state.settings.ublockDefault;
  }
  call("completeOnboarding", choices);
  render();
  if (!skipped && choices.importAfter) openPanel("import");
  else if (!skipped && choices.sync) openPanel("settings");
  else restoreFocus("obReturn");
}

// ---- import wizard ----
function resetImport() {
  ui.importStep = 1;
  const sources = state.import.sources || IMPORT_SOURCES;
  const first = sources.find((s) => s.available !== false);
  ui.importSource = first ? first.id : null;
  if (state.import.status !== "running")
    state.import = { ...state.import, status: "idle", progress: 0, message: "" };
}
function startImport() {
  const selections = {
    bookmarks: $("#import-bookmarks").checked,
    history: $("#import-history").checked,
    searchEngine: $("#import-search").checked,
    passwords: $("#import-passwords").checked,
  };
  ui.importStep = 3;
  const sent = call("startImport", ui.importSource, selections);
  state.import = { ...state.import, status: "running", progress: 0,
    message: sent ? "Waiting for Oxide core…" : "" };
  render();
  if (!sent) { // demo simulation, labelled as such in the UI
    clearInterval(ui.importTimer);
    ui.importTimer = setInterval(() => {
      state.import.progress = Math.min(100, state.import.progress + 14);
      if (state.import.progress >= 100) {
        clearInterval(ui.importTimer);
        state.import.status = "complete";
        state.import.message = "Demo import finished — no files were read.";
      }
      renderImportProgress();
    }, 280);
  }
}

// ---- rendering ----
function renderSpaces() {
  const bar = $("#spaces-bar");
  const spaces = state.spaces || [];
  if (!sigChanged("spaces", [spaces, effectiveSpaceId()])) return;
  const hadFocus = bar.contains(document.activeElement);
  const focusName = hadFocus && document.activeElement.getAttribute("aria-label");
  bar.innerHTML = "";
  if (!spaces.length) {
    const b = el("button", "space-btn");
    b.append(icon("grid", "icon-sm"), el("span", "space-name", "Spaces"));
    b.title = "Spaces — separate tab sets";
    b.setAttribute("aria-label", "Spaces");
    b.onclick = () => openPanel("spaces");
    bar.appendChild(b);
    return;
  }
  for (const sp of spaces) {
    const b = el("button", "space-btn" + (sp.id === effectiveSpaceId() ? " on" : ""));
    const dot = el("span", "dot"); dot.style.background = colorHex(sp.color);
    b.append(dot, el("span", "space-name", sp.name));
    b.title = `Space: ${sp.name}`;
    b.setAttribute("aria-label", `Space: ${sp.name}`);
    b.setAttribute("aria-pressed", String(sp.id === effectiveSpaceId()));
    b.onclick = () => switchSpace(sp.id);
    bar.appendChild(b);
  }
  const add = el("button", "space-add");
  add.appendChild(icon("plus"));
  add.title = "New space"; add.setAttribute("aria-label", "New space");
  add.onclick = () => openPanel("spaces");
  bar.appendChild(add);
  if (hadFocus && focusName) {
    const again = [...bar.querySelectorAll("button")]
      .find((b) => b.getAttribute("aria-label") === focusName);
    if (again) again.focus();
  }
}
function tabFavicon(t) {
  if (t.loading) {
    const sp = el("span", "spinner");
    sp.title = "Loading…"; return sp;
  }
  const box = el("span", "tab-favicon");
  box.setAttribute("aria-hidden", "true");
  const internal = { "oxide://home": "home", "oxide://private": "eye",
    "oxide://history": "history", "oxide://bookmarks": "bookmark",
    "oxide://downloads": "download", "oxide://settings": "settings",
    "oxide://extensions": "puzzle", "chrome://extensions": "puzzle",
    "oxide://shortcuts": "command",
    "oxide://privacy": "shield" }[t.url];
  const letter = () => {
    box.textContent = (hostOf(t.url)[0] || (t.title || "O")[0] || "O").toUpperCase();
  };
  if (t.kind === "private") box.appendChild(icon("eye"));
  else if (internal) box.appendChild(icon(internal));
  // Real favicon only when the core supplies one (page-declared icon,
  // fetched once by the core and cached locally as a data: URI) — the
  // chrome never requests favicons itself. Private/Tor tabs keep the
  // eye/letter: their icons are never fetched or cached.
  else if (t.kind !== "tor" && ((t.favicon && /^data:image\//.test(t.favicon))
      || cachedFavicon(t.url))) {
    box.appendChild(iconImg(
      /^data:image\//.test(t.favicon || "") ? t.favicon : cachedFavicon(t.url),
      "tab-favicon-img", letter));
  } else letter();
  return box;
}
// Overflow affordances for many tabs: edge scroll buttons + count pill
// appear only when the strip actually overflows.
function updateTabOverflow() {
  const strip = $("#tabstrip"); if (!strip) return;
  if (document.body.classList.contains("tabs-vertical") &&
      MODE !== "chrome") {
    // Rail scrolls vertically; edge buttons + fades are top-strip only.
    for (const id of ["#tabs-scroll-left", "#tabs-scroll-right"]) {
      const b = $(id); if (b) b.hidden = true;
    }
    strip.classList.remove("overflow-left", "overflow-right");
    return;
  }
  const max = strip.scrollWidth - strip.clientWidth;
  const over = max > 4;
  const left = $("#tabs-scroll-left"), right = $("#tabs-scroll-right");
  if (left) { left.hidden = !over; left.disabled = strip.scrollLeft <= 2; }
  if (right) { right.hidden = !over; right.disabled = strip.scrollLeft >= max - 2; }
  strip.classList.toggle("overflow-left", over && strip.scrollLeft > 2);
  strip.classList.toggle("overflow-right", over && strip.scrollLeft < max - 2);
}
function renderTabs() {
  renderSpaces();
  const containers = new Map((state.containers || []).map((c) => [c.id, c]));
  if (!sigChanged("tabs", [visibleTabs(), state.groups, state.split,
      state.activeId, state.containers])) {
    updateTabOverflow(); renderSplitControls(); return;
  }
  const strip = $("#tabstrip");
  // Rebuilding the strip must not drop keyboard focus (state polls
  // re-render on title/blocked changes while the user tabs through).
  const focusedTab = document.activeElement &&
    document.activeElement.closest ? document.activeElement.closest(".tab") : null;
  const focusedTabId = focusedTab && strip.contains(focusedTab)
    ? focusedTab.dataset.tabId : null;
  strip.innerHTML = "";
  const groups = new Map((state.groups || []).map((g) => [g.id, g]));
  const seenGroups = new Set();
  for (const t of [...visibleTabs()].sort((a, b) => (b.pinned ? 1 : 0) - (a.pinned ? 1 : 0))) {
    const g = t.group ? groups.get(t.group) : null;
    if (g && !seenGroups.has(g.id)) {
      seenGroups.add(g.id);
      const members = state.tabs.filter((x) => x.group === g.id).length;
      const chip = el("button", `group-chip ${g.color}` + (g.collapsed ? " collapsed" : ""));
      chip.append(icon("chevron-down"), document.createTextNode(g.name),
        el("span", "count", String(members)));
      chip.title = `${g.name} — click to ${g.collapsed ? "expand" : "collapse"}, right-click to rename / recolour`;
      chip.setAttribute("aria-label",
        `Tab group ${g.name}, ${members} tabs, ${g.collapsed ? "collapsed" : "expanded"}`);
      chip.setAttribute("aria-expanded", String(!g.collapsed));
      chip.setAttribute("aria-controls", "group-pop");
      chip.onclick = () => { call("toggleGroup", g.id); g.collapsed = !g.collapsed; render(); };
      chip.oncontextmenu = (e) => { e.preventDefault(); openGroupEditor(g.id, chip); };
      strip.appendChild(chip);
    }
    if (g && g.collapsed && t.id !== state.activeId) continue;
    const inSplit = state.split && (state.split.left === t.id || state.split.right === t.id);
    const isNew = !ui.seenTabs.has(t.id); ui.seenTabs.add(t.id);
    const tab = el("div", "tab" + (t.pinned ? " pinned" : "") + (t.id === state.activeId ? " active" : "")
      + (inSplit ? " in-split" : "") + (t.sleeping ? " sleeping" : "")
      + (isNew ? " enter" : ""));
    tab.setAttribute("role", "tab");
    tab.dataset.tabId = t.id;
    // Roving tabindex: one Tab stop for the strip, arrows move within.
    tab.tabIndex = t.id === state.activeId ? 0 : -1;
    tab.setAttribute("aria-selected", String(t.id === state.activeId));
    tab.setAttribute("aria-controls", "home private-home page panel");
    tab.setAttribute("aria-label", (t.title || t.url)
      + (t.kind === "private" ? ", private tab" : "")
      + (t.sleeping ? ", sleeping" : "")
      + (t.muted ? ", muted" : t.audible ? ", playing audio" : "")
      + (inSplit ? ", in split view" : ""));
    const container = t.containerId ? containers.get(t.containerId) : null;
    // Native tooltip only in the slim chrome view; elsewhere the
    // hover preview card replaces it (no double tooltip).
    tab.title = MODE === "chrome"
      ? (t.title || t.url)
        + (container ? ` — ${container.name} container` : "")
        + (t.sleeping ? " (sleeping)" : "")
      : "";
    if (g) {
      const dot = el("span", `group-dot ${g.color}`);
      dot.title = g.name;
      tab.appendChild(dot);
    }
    tab.appendChild(tabFavicon(t));
    if (t.kind !== "standard") tab.appendChild(el("span", "kind", t.kind));
    tab.appendChild(el("span", "title",
      t.url === "oxide://home" ? "New Tab" : (t.title || t.url)));
    if (t.sleeping) {
      const m = el("span", "sleep-mark"); m.appendChild(icon("moon"));
      m.title = "Sleeping tab"; tab.appendChild(m);
    }
    if (inSplit) {
      const m = el("span", "split-mark"); m.appendChild(icon("columns"));
      m.title = "In split view"; tab.appendChild(m);
    }
    if (t.audible || t.muted) {
      const mute = el("button", "tab-mute");
      mute.appendChild(icon(t.muted ? "volume-x" : "volume"));
      mute.tabIndex = -1;
      mute.title = t.muted ? "Unmute tab" : "Mute tab";
      mute.setAttribute("aria-label",
        `${t.muted ? "Unmute" : "Mute"} tab: ${t.title || t.url}`);
      mute.setAttribute("aria-pressed", String(!!t.muted));
      mute.onclick = (e) => { e.stopPropagation(); toggleMuteTab(t); };
      tab.appendChild(mute);
    }
    const close = el("button", "close");
    close.appendChild(icon("x"));
    close.tabIndex = -1; // Delete / Ctrl+W close the focused tab
    close.setAttribute("aria-label", `Close tab: ${t.title || t.url}`);
    close.onclick = (e) => { e.stopPropagation(); closeTab(t.id); };
    tab.appendChild(close);
    if (container) {
      const bar = el("span", "container-bar");
      bar.style.background = colorHex(container.color);
      tab.appendChild(bar);
    }
    tab.onclick = () => { hideTabPreview(); activate(t.id); };
    tab.onmouseenter = () => armTabPreview(t, tab);
    tab.onmouseleave = hideTabPreview;
    tab.onfocus = () => armTabPreview(t, tab);
    tab.onblur = hideTabPreview;
    tab.oncontextmenu = (e) => { e.preventDefault(); hideTabPreview(); openTabMenu(t, e.clientX, e.clientY); };
    tab.onauxclick = (e) => { if (e.button === 1) closeTab(t.id); };
    strip.appendChild(tab);
  }
  if (focusedTabId != null) {
    const again = strip.querySelector(`.tab[data-tab-id="${CSS.escape(focusedTabId)}"]`)
      || strip.querySelector(".tab.active");
    if (again) again.focus();
  }
  // Many tabs: shrink tab chrome (density classes in CSS) and keep the
  // active tab visible when it changes — without fighting a user who
  // scrolled the strip to look at other tabs.
  const visCount = visibleTabs().length;
  strip.classList.toggle("many", visCount > 8);
  strip.classList.toggle("crowded", visCount > 14);
  const count = $("#tab-count");
  if (count) {
    count.hidden = visCount <= 8;
    count.textContent = visCount + " tabs";
    count.title = visCount + " open tabs in this space";
  }
  if (ui.lastActiveTabId !== state.activeId) {
    ui.lastActiveTabId = state.activeId;
    const activeEl = strip.querySelector(".tab.active");
    if (activeEl) activeEl.scrollIntoView({ block: "nearest", inline: "nearest" });
  }
  requestAnimationFrame(updateTabOverflow);
  renderSplitControls();
}
function renderSplitControls() {
  const splitBtn = $("#split-btn");
  if (splitBtn) {
    splitBtn.classList.toggle("on", !!state.split);
    splitBtn.setAttribute("aria-pressed", String(!!state.split));
  }
  const ratioBtn = $("#split-ratio-btn");
  if (ratioBtn) {
    ratioBtn.hidden = !state.split;
    $("#split-ratio-label").textContent = Math.round(splitRatio() * 100) + "%";
  }
}
// ---- group rename / recolour ----
function renameGroup(id, name) {
  name = String(name || "").trim(); if (!name) return;
  const sent = call("renameGroup", id, name);
  if (!sentOrDemo(sent, "Group editing")) return;
  const g = (state.groups || []).find((x) => x.id === id);
  if (g) g.name = name;
  render();
}
function recolorGroup(id, color) {
  const sent = call("recolorGroup", id, color);
  if (!sentOrDemo(sent, "Group editing")) return;
  const g = (state.groups || []).find((x) => x.id === id);
  if (g) g.color = color;
  render();
}
function swatchRow(current, onPick) {
  const row = el("span", "swatches");
  for (const [name, hex] of Object.entries(COLOR_HEX)) {
    const b = el("button", "swatch" + (name === current ? " on" : ""));
    b.type = "button"; b.style.background = hex;
    b.title = name; b.setAttribute("role", "radio");
    b.setAttribute("aria-checked", String(name === current));
    b.setAttribute("aria-label", `Colour ${name}`);
    if (name === current) b.appendChild(icon("check"));
    b.onclick = () => onPick(name);
    row.appendChild(b);
  }
  return row;
}
function openGroupEditor(groupId, anchor) {
  if (MODE === "chrome") { openPanel("groups"); return; }
  const g = (state.groups || []).find((x) => x.id === groupId);
  if (!g) { openPanel("groups"); return; }
  ui.groupEditId = groupId;
  const pop = $("#group-pop"); pop.innerHTML = "";
  const h = el("h3"); h.append(icon("palette"), document.createTextNode("Edit group"));
  const form = el("form", "inline-form");
  const input = el("input"); input.type = "text"; input.value = g.name;
  input.maxLength = 40; input.setAttribute("aria-label", "Group name");
  const save = el("button", "btn primary", "Rename"); save.type = "submit";
  form.append(input, save);
  form.onsubmit = (e) => { e.preventDefault(); renameGroup(groupId, input.value); openGroupEditor(groupId, anchor); };
  const colorRow = el("div", "row");
  colorRow.append(el("span", null, "Colour"),
    swatchRow(g.color, (c) => { recolorGroup(groupId, c); openGroupEditor(groupId, anchor); }));
  const foot = el("div", "preset-row");
  const del = el("button", "btn danger-ghost", "Delete group");
  del.onclick = (e) => armOrRun("del-group-" + groupId, e.currentTarget, "Delete group", () => {
    call("deleteGroup", groupId);
    state.groups = (state.groups || []).filter((x) => x.id !== groupId);
    state.tabs.forEach((t) => { if (t.group === groupId) delete t.group; });
    dismissPopovers(); render();
  });
  const done = el("button", "btn ghost", "Done");
  done.onclick = dismissPopovers;
  foot.append(del, done);
  pop.append(h, form, colorRow, foot);
  if (anchor && !pop.contains(document.activeElement)) ui.popReturn = anchor;
  closePopovers(); pop.hidden = false;
  if (anchor) {
    const r = anchor.getBoundingClientRect();
    pop.style.left = Math.max(8, Math.min(r.left, innerWidth - 336)) + "px";
    pop.style.top = (r.bottom + 10) + "px";
  }
  input.focus(); input.select();
}
function miniRow(title, sub, url, onclick) {
  const b = el("button", "mini-row");
  b.appendChild(favicon(url));
  const grow = el("span", "grow");
  grow.appendChild(el("span", "t", title));
  grow.appendChild(el("span", "u", sub));
  b.appendChild(grow); b.onclick = onclick;
  return b;
}
// ---- Home widgets: Weather / Focus / Now Playing ----
// Weather: only core-pushed real data (state.weather); otherwise the
// card keeps its layout and says so honestly (Oxide makes no weather
// requests, and no forecast is ever invented).
// Focus: the user's own local timer + tasks in localStorage.
// Now Playing: real state.mediaSession only, else honest empty.
const FOCUS_KEY = "oxide.focus.v1";
function loadFocus() {
  const today = new Date().toDateString();
  const v = loadJSON(FOCUS_KEY, null);
  if (v && v.date === today) return v;
  return { date: today, focusedSec: 0, runningSince: null, goalMin: 180,
           session: "Deep work session",
           tasks: v && Array.isArray(v.tasks) ? v.tasks : [] };
}
function saveFocus() { saveJSON(FOCUS_KEY, ui.focus); }
function focusElapsed() {
  const f = ui.focus;
  return f.focusedSec + (f.runningSince
    ? Math.max(0, Math.floor((Date.now() - f.runningSince) / 1000)) : 0);
}
function weatherData() {
  return state.weather && state.weather.temp != null ? state.weather : null;
}
function renderWeather() {
  const w = weatherData();
  const pill = $("#weather-pill");
  const widgetsOn = { ...defaultHomeWidgets(), ...(ui.ntp.widgets || {}) }.weather;
  if (pill) {
    pill.hidden = !w || !widgetsOn;
    if (w) {
      pill.innerHTML = "";
      pill.append(icon("moon"),
        el("strong", null, `${Math.round(w.temp)}°`),
        document.createTextNode(
          `${(w.condition || "").split(" ")[0] || ""} · ${w.pillPlace || w.place || ""}`));
      pill.title = "Weather";
      pill.setAttribute("aria-label",
        `Weather: ${Math.round(w.temp)} degrees, ${w.condition || ""}, ${w.place || ""}`);
    }
  }
  $("#weather-temp").textContent = w ? `${Math.round(w.temp)}°` : "—";
  $("#weather-cond").textContent = w ? (w.condition || "")
    : (ui.ntp.weatherLocation
        ? "No weather source connected"
        : "Weather is off — no forecast invented");
  const chart = $("#weather-chart"), hours = $("#weather-hours");
  const hourly = w && Array.isArray(w.hourly) ? w.hourly.slice(0, 7) : [];
  if (sigChanged("weather-chart", hourly)) {
    chart.innerHTML = ""; hours.innerHTML = "";
    if (hourly.length > 1) {
      const temps = hourly.map((h) => h[1]);
      const min = Math.min(...temps) - 1, max = Math.max(...temps) + 1;
      const pts = hourly.map((h, i) => [
        4 + (i / (hourly.length - 1)) * 292,
        44 - ((h[1] - min) / (max - min)) * 36]);
      const NS = "http://www.w3.org/2000/svg";
      const svg = document.createElementNS(NS, "svg");
      svg.setAttribute("viewBox", "0 0 300 52");
      svg.setAttribute("preserveAspectRatio", "none");
      const line = document.createElementNS(NS, "polyline");
      line.setAttribute("points", pts.map((q) => q.join(",")).join(" "));
      line.setAttribute("fill", "none");
      line.setAttribute("stroke", "#ff8a4d");
      line.setAttribute("stroke-width", "2");
      line.setAttribute("vector-effect", "non-scaling-stroke");
      svg.appendChild(line);
      for (const [x, y] of pts) {
        const c = document.createElementNS(NS, "circle");
        c.setAttribute("cx", x); c.setAttribute("cy", y); c.setAttribute("r", "3");
        c.setAttribute("fill", "#ffb27a");
        svg.appendChild(c);
      }
      chart.appendChild(svg);
      chart.setAttribute("aria-label",
        "Hourly: " + hourly.map((h) => `${h[0]} ${h[1]}°`).join(", "));
      for (const [label, temp] of hourly.filter((h) => h[0])) {
        const span = el("span");
        span.append(document.createTextNode(label + " "),
          el("b", null, `${Math.round(temp)}°`));
        hours.appendChild(span);
      }
    } else {
      chart.setAttribute("aria-label", "No hourly forecast");
    }
  }
  $("#weather-place").textContent = w ? (w.place || "")
    : (ui.ntp.weatherLocation || "No location");
  $("#weather-hilo").textContent = w && w.high != null
    ? `H:${Math.round(w.high)}°  L:${Math.round(w.low)}°` : "";
  $("#weather-add-location").hidden = !!w;
}
function renderFocus() {
  if (!ui.focus) ui.focus = loadFocus();
  const f = ui.focus;
  const elapsed = focusElapsed();
  const pct = Math.min(100, Math.round((elapsed / (f.goalMin * 60)) * 100));
  $("#focus-pct").textContent = pct + "%";
  $("#focus-ring-fill").style.strokeDashoffset =
    String(226.2 * (1 - pct / 100));
  $("#focus-ring").setAttribute("aria-label",
    `Focus progress ${pct} percent of ${f.goalMin} minute goal`);
  $("#focus-session").textContent = f.session || "Deep work session";
  const h = Math.floor(elapsed / 3600), m = Math.floor((elapsed % 3600) / 60);
  $("#focus-today").textContent = `${h ? h + "h " : ""}${m}m focused today`;
  const running = !!f.runningSince;
  const resume = $("#focus-resume");
  resume.innerHTML = "";
  resume.append(icon(running ? "pause" : "play", "icon-sm"),
    el("span", null, running ? "Pause" : "Resume"));
  resume.setAttribute("aria-label", running ? "Pause focus timer" : "Resume focus timer");
  const host = $("#focus-tasks");
  const tasks = f.tasks;
  if (!sigChanged("focus-tasks", [tasks])) return;
  host.innerHTML = "";
  if (!tasks.length) {
    host.appendChild(el("p", "focus-empty",
      "No tasks yet — add one with New task."));
    return;
  }
  tasks.forEach((task, i) => {
    const row = el("div", "focus-task" + (task.done ? " done" : ""));
    row.setAttribute("role", "checkbox");
    row.setAttribute("aria-checked", String(!!task.done));
    row.tabIndex = 0;
    const box = el("span", "box");
    if (task.done) box.appendChild(icon("check"));
    row.append(box, el("span", "txt", task.text));
    if (i === tasks.length - 1) {
      const plus = el("span", "plus"); plus.appendChild(icon("plus", "icon-sm"));
      row.appendChild(plus);
    }
    const toggle = () => {
      f.tasks[i].done = !f.tasks[i].done; saveFocus();
      ui.sig["focus-tasks"] = null; renderFocus();
    };
    row.onclick = toggle;
    row.onkeydown = (e) => {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); toggle(); }
    };
    host.appendChild(row);
  });
}
function renderNowPlaying() {
  // Real media session only (core page probe): any tab's video/audio,
  // playing or paused. No session = honest empty state, controls off.
  const ms = state.mediaSession;
  const has = !!(ms && ms.title);
  const tab = has ? state.tabs.find((t) => t.id === ms.tabId) : null;
  $("#np-title").textContent = has ? ms.title : "Nothing playing";
  $("#np-title").title = has ? ms.title + " — open tab" : "";
  const source = has
    ? [ms.artist, ms.album, hostOf((tab || {}).url || "")]
        .filter(Boolean).filter((v, i, a) => a.indexOf(v) === i).join(" · ")
    : "";
  $("#np-artist").textContent = has
    ? (source || (ms.playing ? "Playing" : "Paused")) +
      (ms.playing ? "" : " · Paused")
    : "Play a video or song in any tab and it will appear here";
  const art = $("#np-art"), thumbIcon = $("#np-thumb-icon");
  const artSrc = has && typeof ms.artwork === "string" &&
    /^(https?:|data:image\/)/.test(ms.artwork) ? ms.artwork : "";
  if (artSrc && art.dataset.src !== artSrc) {
    art.dataset.src = artSrc;
    art.onerror = () => { art.hidden = true; thumbIcon.hidden = false; };
    art.onload = () => { art.hidden = false; thumbIcon.hidden = true; };
    art.src = artSrc;
  } else if (!artSrc) {
    art.hidden = true; art.dataset.src = ""; thumbIcon.hidden = false;
    const use = thumbIcon.querySelector("use");
    if (use) use.setAttribute("href", has && ms.video ? "#i-video" : "#i-music");
  }
  const dur = has && ms.duration > 0 ? ms.duration : 0;
  const pos = has ? Math.min(ms.position || 0, dur || ms.position || 0) : 0;
  const seek = $("#np-seek");
  seek.max = String(Math.floor(dur));
  if (!ui.npSeeking) seek.value = String(Math.floor(pos));
  seek.disabled = !dur;
  seek.setAttribute("aria-valuetext",
    dur ? fmtTime(pos) + " of " + fmtTime(dur) : "No media");
  $("#np-pos").textContent = fmtTime(ui.npSeeking ? Number(seek.value) : pos);
  $("#np-dur").textContent = dur ? fmtTime(dur) : "0:00";
  const play = $("#np-play");
  play.innerHTML = "";
  play.appendChild(icon(has && ms.playing ? "pause" : "play"));
  play.title = has && ms.playing ? "Pause" : "Play";
  play.setAttribute("aria-label", play.title);
  for (const id of ["#np-shuffle", "#np-prev", "#np-next", "#np-heart"])
    $(id).disabled = !has;
  play.disabled = !has;
  const liked = has && (loadJSON("oxide.likedTracks.v1", {}) || {})[ms.title];
  $("#np-heart").classList.toggle("liked", !!liked);
  $("#np-heart").setAttribute("aria-pressed", String(!!liked));
}
function renderWidgets() {
  renderWeather();
  renderFocus();
  renderNowPlaying();
}
function emptyState(title, text, ic, actionLabel, actionFn) {
  const d = el("div", "empty");
  const badge = el("div", "empty-icon");
  badge.appendChild(icon(ic || "sparkle", "icon-lg"));
  d.append(badge, el("h3", null, title), el("p", "muted", text));
  if (actionLabel && actionFn) {
    const b = el("button", "btn primary", actionLabel);
    b.onclick = actionFn;
    d.appendChild(b);
  }
  return d;
}
function renderHistory() {
  if (!sigChanged("history", [state.history, ui.historyQuery, state.favicons])) return;
  const list = $("#history-list"); list.innerHTML = "";
  const q = ui.historyQuery.toLowerCase();
  const items = state.history.filter((h) =>
    !q || (h.title + " " + h.url).toLowerCase().includes(q));
  if (!items.length) {
    list.appendChild(emptyState(q ? "No matches" : "No history yet",
      q ? "Try a different search." : "Pages you visit in standard windows will appear here, stored only on this device."));
    return;
  }
  const groups = [["Today", []], ["Yesterday", []], ["Earlier", []]];
  const startToday = new Date(); startToday.setHours(0, 0, 0, 0);
  for (const h of items) {
    const t = new Date(h.visitedAt).getTime();
    groups[t >= startToday ? 0 : t >= startToday - 86400e3 ? 1 : 2][1].push(h);
  }
  for (const [label, group] of groups) {
    if (!group.length) continue;
    list.appendChild(el("h3", "group-title", label));
    for (const h of group) {
      const row = el("div", "list-row");
      row.appendChild(favicon(h.url));
      const grow = el("button", "grow");
      grow.append(el("span", "t", h.title || h.url), el("span", "u", h.url));
      grow.onclick = () => navigate(h.url);
      const actions = el("span", "row-actions");
      const del = el("button", "danger", "Delete");
      del.onclick = () => {
        state.history = state.history.filter((x) => x.id !== h.id);
        call("deleteHistoryItem", h.id); render();
      };
      actions.appendChild(del);
      row.append(grow, el("span", "meta", fmtWhen(h.visitedAt)), actions);
      list.appendChild(row);
    }
  }
}
function renderBookmarks() {
  if (!sigChanged("bookmarks", [state.bookmarks, ui.bookmarksQuery,
      ui.bookmarkFolder, ui.editingBookmarkId, state.favicons])) return;
  const folders = ["All", ...new Set(state.bookmarks.map((b) => b.folder || "Bookmarks"))];
  const chips = $("#bookmark-folders"); chips.innerHTML = "";
  for (const f of folders) {
    const c = el("button", f === ui.bookmarkFolder ? "on" : "", f);
    c.setAttribute("aria-pressed", String(f === ui.bookmarkFolder));
    c.onclick = () => { ui.bookmarkFolder = f; renderBookmarks(); };
    chips.appendChild(c);
  }
  const list = $("#bookmarks-list"); list.innerHTML = "";
  const q = ui.bookmarksQuery.toLowerCase();
  const items = state.bookmarks.filter((b) =>
    (ui.bookmarkFolder === "All" || (b.folder || "Bookmarks") === ui.bookmarkFolder) &&
    (!q || (b.title + " " + b.url).toLowerCase().includes(q)));
  if (!items.length) {
    list.appendChild(emptyState(q ? "No matches" : "No bookmarks yet",
      "Use the star in the address bar, or “Bookmark current page”, to save a page here."));
    return;
  }
  for (const b of items) {
    const row = el("div", "list-row");
    row.appendChild(favicon(b.url));
    if (ui.editingBookmarkId === b.id) {
      const input = el("input"); input.type = "text"; input.value = b.title;
      input.setAttribute("aria-label", "Bookmark title");
      const grow = el("span", "grow"); grow.appendChild(input);
      const actions = el("span", "row-actions");
      const save = el("button", null, "Save");
      save.onclick = () => {
        b.title = input.value.trim() || b.title;
        ui.editingBookmarkId = null;
        call("updateBookmark", b.id, { title: b.title }); render();
      };
      const cancel = el("button", null, "Cancel");
      cancel.onclick = () => { ui.editingBookmarkId = null; render(); };
      actions.append(save, cancel);
      row.append(grow, actions);
      list.appendChild(row);
      input.focus(); input.select();
      continue;
    }
    const grow = el("button", "grow");
    grow.append(el("span", "t", b.title || b.url), el("span", "u", b.url));
    grow.onclick = () => navigate(b.url);
    const actions = el("span", "row-actions");
    const edit = el("button", null, "Rename");
    edit.onclick = () => { ui.editingBookmarkId = b.id; render(); };
    const del = el("button", "danger", "Delete");
    del.onclick = () => deleteBookmark(b.id);
    actions.append(edit, del);
    row.append(grow, el("span", "meta", b.folder || "Bookmarks"), actions);
    list.appendChild(row);
  }
}
function renderDownloads() {
  $("#downloads-getrix-toggle").checked = !!state.settings.sendDownloadsToGetrix;
  ui.dlUnseenDone.clear(); // panel is the full list; badge can rest
  if (!sigChanged("downloads", [state.downloads, state.favicons])) return;
  const list = $("#downloads-full-list"); list.innerHTML = "";
  if (!state.downloads.length) {
    list.appendChild(emptyState("No downloads", "Files you download will appear here."));
    return;
  }
  const ACTIONS = DL_ACTIONS;
  for (const d of state.downloads) {
    const row = el("div", "list-row");
    row.appendChild(favicon(d.url));
    const grow = el("span", "grow");
    const pct = dlPct(d);
    grow.appendChild(el("span", "t", d.filename));
    grow.appendChild(el("span", "u",
      (d.size != null ? `${fmtBytes(d.received)} of ${fmtBytes(d.size)} · ` : "") +
      `${d.path || hostOf(d.url)}` +
      (d.handoff === "getrix" ? " · via Getrix" : "")));
    if (d.status === "downloading" || d.status === "paused") {
      const bar = el("div", "progress dl-progress");
      bar.setAttribute("role", "progressbar");
      bar.setAttribute("aria-label", `Downloading ${d.filename}`);
      bar.setAttribute("aria-valuemin", "0");
      bar.setAttribute("aria-valuemax", "100");
      bar.setAttribute("aria-valuenow", String(pct));
      const fill = el("span"); fill.style.width = pct + "%";
      bar.appendChild(fill); grow.appendChild(bar);
    }
    const status = el("span", `status ${d.status}`,
      d.status === "downloading" ? `${pct}%` : d.status);
    const actions = el("span", "row-actions");
    for (const [act, label] of ACTIONS[d.status] || []) {
      const b = el("button", act === "remove" || act === "cancel" ? "danger" : "", label);
      b.onclick = () => downloadAction(act, d);
      actions.appendChild(b);
    }
    row.append(grow, status, actions);
    list.appendChild(row);
  }
}
function syncSeg(id, attr, value) {
  document.querySelectorAll(`#${id} button`).forEach((b) => {
    const on = b.dataset[attr] === value;
    b.classList.toggle("on", on);
    b.setAttribute("aria-pressed", String(on));
  });
}
function syncControl(id, value) {
  const n = document.getElementById(id);
  if (n && document.activeElement !== n) {
    if (n.type === "checkbox") n.checked = !!value; else n.value = value;
  }
}
function renderSettings() {
  const s = state.settings;
  syncControl("set-startup", s.startup);
  syncControl("set-home-button", s.showHomeButton);
  syncControl("set-homepage", s.homepage);
  syncControl("set-third-party-cookies", s.blockThirdPartyCookies);
  syncControl("set-gpc", s.globalPrivacyControl);
  syncControl("set-clear-on-exit", s.clearOnExit);
  syncControl("set-download-dir", s.downloadDir);
  syncControl("set-ask-download", s.askDownloadLocation);
  syncControl("set-getrix", s.sendDownloadsToGetrix);
  syncSeg("set-theme", "themeChoice", s.theme);
  syncSeg("set-shield-level", "level", state.shield.level);
  syncSeg("set-translate-provider", "provider", s.translateProvider || "google");
  syncSeg("set-tab-layout", "tabLayout", tabLayout());
  syncSeg("set-identity-preset", "identityPreset", s.identityPreset || "balanced");
  const ipd = $("#identity-preset-desc");
  if (ipd) ipd.textContent =
    s.identityPreset === "maximum"
      ? "Maximum mocks everything, including language, UTC time, media list and voices. Some sites may behave differently."
      : s.identityPreset === "custom"
        ? "Your own mix. Change any switch below."
        : "Balanced mocks device, screen, graphics, fonts and battery. Language and time stay yours.";
  const city = $("#set-mock-city");
  if (city && document.activeElement !== city) {
    const v = `${s.mockLatitude},${s.mockLongitude}`;
    city.value = [...city.options].some((o) => o.value === v) ? v : "custom";
  }
  document.querySelectorAll("[data-set]").forEach((n) => {
    if (document.activeElement === n) return;
    const v = s[n.dataset.set];
    if (v === undefined) return;
    if (n.type === "checkbox") n.checked = !!v; else n.value = v;
  });
  document.documentElement.dataset.glass = s.glassIntensity || "subtle";
  document.documentElement.dataset.reduceMotion = s.reduceMotion ? "1" : "";
  document.documentElement.style.setProperty("--ui-font-size",
    (s.fontSize || 16) + "px");
  const vault = state.vault || {};
  $("#set-vault-status").textContent = !vault.exists
    ? "No vault yet — create one to store logins encrypted on this device."
    : vault.unlocked ? "Vault is unlocked."
    : "Vault is locked. Encrypted on this device, no account, no recovery.";
  renderToolbarCustomise();
  renderProfiles();
  renderBergamotPacks($("#bergamot-packs"));
  renderDefaultBrowser();
  renderVaultAutofill();
  renderSync();
  renderSettingsShortcuts();
}
function renderImport() {
  if (!sigChanged("import", [state.import.sources, ui.importStep, ui.importSource])) {
    renderImportProgress(); return;
  }
  document.querySelectorAll("#import-steps li").forEach((li) => {
    const on = +li.dataset.step === ui.importStep;
    li.classList.toggle("on", on);
    if (on) li.setAttribute("aria-current", "step");
    else li.removeAttribute("aria-current");
  });
  for (const n of [1, 2, 3]) $(`#import-step-${n}`).hidden = ui.importStep !== n;
  const grid = $("#import-sources"); grid.innerHTML = "";
  for (const s of state.import.sources || IMPORT_SOURCES) {
    const b = el("button", "choice" + (s.id === ui.importSource ? " on" : ""));
    b.setAttribute("role", "radio");
    b.setAttribute("aria-checked", String(s.id === ui.importSource));
    b.append(el("strong", null, s.name),
      el("span", null, s.available === false ? "Not found on this device" : s.detail));
    b.disabled = s.available === false;
    b.onclick = () => { ui.importSource = s.id; renderImport(); };
    grid.appendChild(b);
  }
  const src = (state.import.sources || []).find((s) => s.id === ui.importSource);
  $("#import-source-name").textContent = src ? src.name : "—";
  $("#import-next-1").disabled = !ui.importSource;
  renderImportProgress();
}
function renderImportProgress() {
  const imp = state.import;
  const pct = Math.max(0, Math.min(100, imp.progress || 0));
  $("#import-progress-bar").style.width = pct + "%";
  $("#import-progress").setAttribute("aria-valuenow", String(pct));
  $("#import-status").textContent =
    imp.status === "complete" ? "Import complete" :
    imp.status === "failed" ? "Import failed" : "Importing…";
  $("#import-detail").textContent = imp.message ||
    (DEMO ? "Demo mode: progress is simulated." : "");
  $("#import-done").hidden = !(imp.status === "complete" || imp.status === "failed");
  $("#import-cancel-running").hidden = imp.status !== "running";
}
function renderOnboarding() {
  if (state.onboarding.completed) ui.onboardingOpen = false;
  const show = ui.onboardingOpen || state.onboarding.completed === false;
  $("#onboarding").hidden = !show;
  if (!show) return;
  document.querySelectorAll("[data-ob-step]").forEach((s) =>
    s.hidden = +s.dataset.obStep !== ui.obStep);
  document.querySelectorAll("#ob-dots span").forEach((d, i) =>
    d.classList.toggle("on", i === ui.obStep - 1));
  $("#ob-back").hidden = ui.obStep === 1;
  $("#ob-next").textContent = ui.obStep === 6 ? "Get started" : "Continue";
  document.querySelectorAll("[data-ob-shield]").forEach((b) => {
    const on = b.dataset.obShield === ui.obChoices.shieldLevel;
    b.classList.toggle("on", on); b.setAttribute("aria-checked", String(on));
  });
  syncSeg("ob-theme", "obTheme", ui.obChoices.theme);
  syncSeg("ob-translate", "obTranslate", ui.obChoices.translateProvider);
  syncControl("ob-search", ui.obChoices.searchEngine);
  syncControl("ob-import", ui.obChoices.importAfter);
  syncControl("ob-ublock", ui.obChoices.ublock);
  syncControl("ob-sync", ui.obChoices.sync);
  syncControl("ob-profile", ui.obChoices.profileName);
  const summary = $("#ob-summary"); summary.innerHTML = "";
  const engineName = { duckduckgo: "DuckDuckGo", brave: "Brave Search", startpage: "Startpage", google: "Google", bing: "Bing" };
  for (const [iconName, k, v] of [
    [ui.obChoices.shieldLevel === "aggressive" ? "zap" : "shield", "Shield", ui.obChoices.shieldLevel === "aggressive" ? "Aggressive" : "Standard"],
    [ui.obChoices.theme === "light" ? "sun" : ui.obChoices.theme === "system" ? "monitor" : "moon", "Theme", ui.obChoices.theme[0].toUpperCase() + ui.obChoices.theme.slice(1)],
    ["search", "Search", engineName[ui.obChoices.searchEngine] || ui.obChoices.searchEngine],
    ["puzzle", "uBlock Origin Lite", ui.obChoices.ublock ? "On by default" : "Off — Shield alone"],
    ["user", "Profile", (ui.obChoices.profileName || "").trim() || state.settings.profileName || "Default"],
    [ui.obChoices.translateProvider === "bergamot" ? "hard-drive" : "languages", "Translate", ui.obChoices.translateProvider === "bergamot" ? "Local models (private)" : "Google (default)"],
    ["refresh-cw", "Sync", ui.obChoices.sync ? "Pair in Settings → LAN sync" : "Off — enable any time"],
    ["import", "Import", ui.obChoices.importAfter ? "We'll open the import wizard next" : "Skipped — import any time from the menu"],
  ]) {
    const li = el("li");
    const chipEl = el("span", "ob-icon"); chipEl.setAttribute("aria-hidden", "true");
    chipEl.appendChild(icon(iconName));
    const text = el("span", "ob-point-text");
    text.append(el("strong", null, k), el("span", null, v));
    li.append(chipEl, text);
    summary.appendChild(li);
  }
}

// ---- share / QR / send-to-device / context menus (Phase 11) ----
// QR is generated locally (ui/qr.js, ECC M, Oxide ember on cream).
// Send-to-device rides paired LAN sync (sent_tabs payload); no server.
function sendToDevice(url, title) {
  const t = activeTab();
  if (t && t.kind === "private") {
    showNotice("Send to device is unavailable in private/Tor tabs."); return;
  }
  if (!/^https?:\/\//.test(url || "") || /\.onion(\/|$)/.test(url || "")) {
    showNotice("Only http/https pages can be sent to a device."); return;
  }
  const sent = call("sendToDevice", url, title || url);
  if (!sentOrDemo(sent, "Send to device")) return;
  showNotice(DEMO ? "Demo: nothing was sent."
    : "Sending to your device on this Wi-Fi…");
}
function drawQr(text) {
  const canvas = $("#qr-canvas"); if (!canvas) return false;
  const note = $("#qr-note");
  const qr = window.OxideQR && window.OxideQR.encode(text || "");
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#fff8ec"; ctx.fillRect(0, 0, canvas.width, canvas.height);
  if (!qr) {
    if (note) note.textContent =
      "This link is too long for a QR code (max 213 bytes). Copy the link instead.";
    return false;
  }
  const quiet = 4, total = qr.size + quiet * 2;
  const cell = Math.floor(canvas.width / total);
  const off = Math.floor((canvas.width - cell * total) / 2);
  ctx.fillStyle = "#2a1608"; // deep ember-brown modules on cream
  for (let r = 0; r < qr.size; r++)
    for (let c = 0; c < qr.size; c++)
      if (qr.modules[r][c])
        ctx.fillRect(off + (c + quiet) * cell, off + (r + quiet) * cell, cell, cell);
  // Oxide flame dot in the centre (ECC M tolerates it).
  ctx.fillStyle = "#e86a17";
  const mid = canvas.width / 2;
  ctx.beginPath(); ctx.arc(mid, mid, cell * 1.1, 0, Math.PI * 2); ctx.fill();
  if (note) note.textContent = "Scan with your phone camera to open this page.";
  return true;
}
let shareUrl = "";
function openShare(url, title) {
  const t = activeTab();
  url = url || (t && t.url) || "";
  if (!/^https?:\/\//.test(url)) {
    showNotice("Open a web page first to share it."); return;
  }
  shareUrl = url;
  const pop = $("#share-pop"); if (!pop) return;
  closePopovers(); pop.hidden = false;
  const btn = $("#share-btn");
  if (btn) btn.setAttribute("aria-expanded", "true");
  const input = $("#share-url"); input.value = url;
  drawQr(url);
  $("#share-send-device").onclick = () => { pop.hidden = true; sendToDevice(input.value, title); };
  $("#share-copy-link").onclick = async () => {
    try { await navigator.clipboard.writeText(input.value); showNotice("Link copied."); }
    catch { showNotice(input.value); }
  };
  $("#qr-download").onclick = () => {
    if (!drawQr(input.value)) return;
    const a = document.createElement("a");
    a.href = $("#qr-canvas").toDataURL("image/png");
    a.download = "oxide-qr-" + (hostOf(input.value) || "page") + ".png";
    a.click(); showNotice("QR code downloaded.");
  };
  $("#qr-copy").onclick = async () => {
    if (!drawQr(input.value)) return;
    try {
      const blob = await new Promise((res) => $("#qr-canvas").toBlob(res, "image/png"));
      await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })]);
      showNotice("QR code copied.");
    } catch { showNotice("Couldn't copy the QR image here — download it instead."); }
  };
  input.oninput = () => drawQr(input.value);
  $("#share-close").onclick = () => { pop.hidden = true; };
  input.focus(); input.select();
}
// Generic Oxide context menu (tab/bookmark/omnibox/history).
// items: [label, run, icon?] or "-" for separator.
function openCtxMenu(items, x, y) {
  const pop = $("#ctx-pop"); if (!pop) return;
  pop.innerHTML = "";
  for (const item of items) {
    if (item === "-") { pop.appendChild(el("div", "menu-sep")); continue; }
    const [label, run, ic] = item;
    const b = el("button"); b.setAttribute("role", "menuitem");
    if (ic) b.appendChild(icon(ic));
    b.appendChild(el("span", "menu-label", label));
    b.onclick = () => { pop.hidden = true; run(); };
    pop.appendChild(b);
  }
  pop.hidden = false;
  pop.style.left = Math.max(4, Math.min(x, innerWidth - 270)) + "px";
  pop.style.top = Math.max(4, Math.min(y, innerHeight - 420)) + "px";
  const first = pop.querySelector("button"); if (first) first.focus();
}
function bookmarkCtxItems(b) {
  return [
    ["Open", () => navigate(b.url), "arrow-right"],
    ["Open in new tab", () => { call("newTab", "standard"); setTimeout(() => navigate(b.url), 60); }, "plus"],
    ["Open in private tab", () => { newTab("private"); setTimeout(() => navigate(b.url), 60); }, "eye"],
    "-",
    ["Copy URL", async () => {
      try { await navigator.clipboard.writeText(b.url); showNotice("URL copied."); }
      catch { showNotice(b.url); } }, "copy"],
    ["Create QR code", () => openShare(b.url, b.title), "qr"],
    ["Send to your device", () => sendToDevice(b.url, b.title), "send"],
    "-",
    ["Delete bookmark", () => deleteBookmark(b.id), "trash"],
  ];
}
document.addEventListener("contextmenu", (e) => {
  const omni = e.target.closest && e.target.closest("#omnibox");
  if (omni) {
    e.preventDefault();
    const t = activeTab();
    const sel = omni.value.slice(omni.selectionStart, omni.selectionEnd);
    openCtxMenu([
      ["Cut", () => document.execCommand("cut"), "copy"],
      ["Copy", () => document.execCommand("copy"), "copy"],
      ["Paste", async () => {
        try { const txt = await navigator.clipboard.readText();
          document.execCommand("insertText", false, txt); }
        catch { showNotice("Paste with Ctrl+V here."); } }, "copy"],
      ["Paste and go", async () => {
        try { navigate(await navigator.clipboard.readText()); }
        catch { showNotice("Clipboard unavailable here."); } }, "arrow-right"],
      ["Select all", () => omni.select(), "check"],
      "-",
      ["Copy page URL", () => copyCurrentLink(), "link"],
      ["Create QR code for this page", () => openShare(t && t.url, t && t.title), "qr"],
      ["Send to your device", () => sendToDevice(t && t.url, t && t.title), "send"],
      ["Bookmark this page", () => toggleBookmarkCurrent(), "bookmark"],
    ], e.clientX, e.clientY);
    return;
  }
  const bm = e.target.closest && e.target.closest(".bm-bar-item");
  if (bm && bm.dataset.url) {
    e.preventDefault();
    const b = state.bookmarks.find((x) => x.url === bm.dataset.url) ||
      { id: bm.dataset.url, url: bm.dataset.url, title: bm.title };
    openCtxMenu(bookmarkCtxItems(b), e.clientX, e.clientY);
  }
});
document.addEventListener("click", (e) => {
  const pop = $("#ctx-pop");
  if (pop && !pop.hidden && !pop.contains(e.target)) pop.hidden = true;
  const share = $("#share-pop");
  if (share && !share.hidden && !share.contains(e.target) &&
      !e.target.closest("#share-btn")) share.hidden = true;
});

// ---- menu (one definition: popover + oxide://menu screen) ----
const MENU = [
  ["Tab", [
    ["new-tab", "plus", "New tab", "Ctrl+T"],
    ["private", "eye", "New private window", "Ctrl+Shift+N"],
    ["group-tab", "layers", "Group this tab", "Ctrl+Shift+G"],
    ["rename-group", "pencil", "Rename / recolour group…", ""],
    ["ungroup-tab", "x", "Remove tab from group", ""],
    ["sleep-tab", "moon", "Sleep this tab", ""],
    ["split", "columns", "Split view", "Ctrl+\\"],
    ["split-ratio", "sliders", "Split ratio…", ""],
    ["reopen-closed", "history", "Reopen closed tab", "Ctrl+Shift+T"],
    ["duplicate-tab", "copy", "Duplicate tab", ""],
    ["vertical-tabs", "panel-left", "Vertical tabs", ""],
  ]],
  ["Share", [
    ["share-qr", "qr", "Create QR code", ""],
    ["send-device", "send", "Send to your device", ""],
    ["copy-link", "link", "Copy link", ""],
    ["save-page", "download", "Save page as…", "Ctrl+S"],
  ]],
  ["Browse", [
    ["palette", "command", "Command palette", "Ctrl+K"],
    ["reader", "book-open", "Reader view", ""],
    ["translate", "languages", "Translate this page", ""],
    ["media", "film", "Download media", ""],
    ["history", "history", "History", "Ctrl+H"],
    ["bookmarks", "bookmark", "Bookmarks", ""],
    ["downloads", "download", "Downloads", "Ctrl+J"],
    ["find", "search", "Find in page", "Ctrl+F"],
    ["zoom-in", "plus", "Zoom in", "Ctrl++"],
    ["zoom-out", "search", "Zoom out", "Ctrl+-"],
    ["zoom-reset", "monitor", "Reset zoom", "Ctrl+0"],
    ["bookmarks-bar", "bookmark", "Bookmarks bar", "Ctrl+Shift+B"],
    ["side-panel", "panel-right", "Side panel", "Ctrl+Shift+S"],
    ["reading", "book-open", "Reading list", ""],
    ["add-reading", "bookmark-plus", "Add page to reading list", ""],
    ["notes", "sticky-note", "Notes & clippings", ""],
    ["clip-note", "sticky-note", "Clip page to notes", ""],
    ["mute-tab", "volume-x", "Mute / unmute tab", "Ctrl+Shift+M"],
    ["bookmark-all", "bookmark", "Bookmark all tabs", "Ctrl+Shift+D"],
    ["print", "file", "Print…", "Ctrl+P"],
    ["fullscreen", "monitor", "Full screen", "F11"],
  ]],
  ["Oxide", [
    ["containers", "layers", "Containers", ""],
    ["spaces", "grid", "Spaces", ""],
    ["vault", "key", "Vault", ""],
    ["extensions", "puzzle", "Extensions", ""],
    ["import", "import", "Import from another browser…", ""],
    ["settings", "settings", "Settings", ""],
    ["burn", "flame", "Burn browsing data…", "Ctrl+Shift+Del"],
    ["onboarding", "sparkle", "Replay onboarding", ""],
  ]],
  ["Help", [
    ["shortcuts", "command", "Keyboard shortcuts", "Ctrl+/"],
    ["about", "help", "About Oxide", ""],
    ["privacy", "shield", "Privacy Policy", ""],
    ["known-limits", "help", "Known limits", ""],
  ]],
];
function menuButton([act, ic, label, kbd], inMenu) {
  const b = el("button");
  b.dataset.menu = act;
  if (act === "vertical-tabs")
    label = tabLayout() === "vertical" ? "Tabs on top" : "Vertical tabs";
  if (inMenu) b.setAttribute("role", "menuitem");
  b.append(icon(ic), el("span", "menu-label", label));
  if (kbd) b.appendChild(el("kbd", null, kbd));
  return b;
}
function renderMenu() {
  for (const hostId of ["menu-pop", "menu-list"]) {
    const host = document.getElementById(hostId);
    if (!host) continue;
    host.innerHTML = "";
    for (const [section, items] of MENU) {
      const head = el("div", "menu-section", section);
      if (hostId === "menu-pop") head.setAttribute("role", "presentation");
      host.appendChild(head);
      for (const item of items)
        host.appendChild(menuButton(item, hostId === "menu-pop"));
    }
    if (hostId === "menu-pop") {
      const foot = el("p", "menu-foot muted");
      foot.id = "menu-foot";
      host.appendChild(foot);
    }
  }
}

// ---- split ratio popover + panel ----
function splitSlider(onCommit) {
  const wrap = el("div");
  const row = el("div", "split-slider-row");
  const slider = el("input"); slider.type = "range";
  slider.min = "20"; slider.max = "80"; slider.step = "1";
  slider.value = String(Math.round(splitRatio() * 100));
  slider.setAttribute("aria-label", "Left pane share, percent");
  const out = el("output", null, slider.value + "%");
  slider.oninput = () => {
    out.textContent = slider.value + "%";
    setSplitRatio(+slider.value / 100, false);
    if (onCommit) onCommit(+slider.value / 100, false);
  };
  slider.onchange = () => setSplitRatio(+slider.value / 100, true);
  row.append(slider, out);
  const presets = el("div", "preset-row");
  for (const pct of [30, 50, 70]) {
    const b = el("button", "btn ghost", pct + " / " + (100 - pct));
    b.onclick = () => {
      slider.value = String(pct); out.textContent = pct + "%";
      setSplitRatio(pct / 100, true);
      if (onCommit) onCommit(pct / 100, true);
    };
    presets.appendChild(b);
  }
  const swap = el("button", "btn ghost");
  swap.append(icon("swap", "icon-sm"), document.createTextNode("Swap sides"));
  swap.onclick = () => {
    const sent = call("swapSplit");
    if ((sent || DEMO) && state.split)
      state.split = { ...state.split, left: state.split.right, right: state.split.left };
    render();
  };
  presets.appendChild(swap);
  wrap.append(row, presets);
  return wrap;
}
function openSplitPopover(anchor) {
  if (MODE === "chrome") { openPanel("split"); return; }
  const pop = $("#split-pop"); pop.innerHTML = "";
  const h = el("h3");
  h.append(icon("columns"), document.createTextNode("Split view ratio"));
  pop.append(h, splitSlider());
  if (anchor) ui.popReturn = anchor;
  closePopovers(); pop.hidden = false;
  $("#split-ratio-btn").setAttribute("aria-expanded", "true");
  const r = (anchor || $("#split-ratio-btn")).getBoundingClientRect();
  pop.style.left = Math.max(8, Math.min(r.left - 120, innerWidth - 336)) + "px";
  pop.style.top = (r.bottom + 10) + "px";
  const slider = pop.querySelector('input[type="range"]');
  if (slider) slider.focus();
}
function renderSplitPanel() {
  const body = $("#split-body");
  // Ratio excluded from the signature: rebuilding mid-drag would kill the drag.
  if (!sigChanged("split-panel", [state.split && [state.split.left, state.split.right],
      state.tabs.map((t) => [t.id, t.title])])) return;
  body.innerHTML = "";
  if (!state.split) {
    body.appendChild(emptyState("Split view is off",
      "Split puts two tabs side by side — handy for comparing pages or writing with a reference open.",
      "columns", "Start split view", toggleSplit));
    return;
  }
  const left = state.tabs.find((t) => t.id === state.split.left);
  const right = state.tabs.find((t) => t.id === state.split.right);
  const designer = el("div", "split-designer");
  const pane = (t, label) => {
    const d = el("div", "split-pane");
    const inner = el("div");
    inner.append(icon("columns"), el("strong", null, t ? (t.title || t.url) : label),
      el("span", null, t ? t.url : ""));
    d.appendChild(inner);
    return d;
  };
  const lp = pane(left, "Left tab"), rp = pane(right, "Right tab");
  const divider = el("div", "split-divider");
  divider.title = "Drag to resize, or focus and use arrow keys";
  divider.setAttribute("role", "separator");
  divider.setAttribute("aria-label", "Split divider, left pane share");
  divider.setAttribute("aria-orientation", "vertical");
  divider.setAttribute("aria-valuemin", "20");
  divider.setAttribute("aria-valuemax", "80");
  divider.setAttribute("aria-valuenow", String(Math.round(splitRatio() * 100)));
  divider.tabIndex = 0;
  divider.addEventListener("keydown", (e) => {
    const step = e.shiftKey ? 0.1 : 0.02;
    let r = null;
    if (e.key === "ArrowLeft") r = splitRatio() - step;
    else if (e.key === "ArrowRight") r = splitRatio() + step;
    else if (e.key === "Home") r = 0.2;
    else if (e.key === "End") r = 0.8;
    if (r == null) return;
    e.preventDefault();
    r = Math.max(0.2, Math.min(0.8, r));
    apply(r); setSplitRatio(r, true);
    divider.setAttribute("aria-valuenow", String(Math.round(r * 100)));
  });
  const apply = (ratio) => {
    lp.style.flex = `0 0 calc(${ratio * 100}% - 7px)`;
    rp.style.flex = "1 1 auto";
  };
  apply(splitRatio());
  divider.addEventListener("pointerdown", (e) => {
    divider.setPointerCapture(e.pointerId);
    divider.classList.add("dragging");
    const move = (ev) => {
      const rect = designer.getBoundingClientRect();
      const ratio = Math.max(0.2, Math.min(0.8, (ev.clientX - rect.left) / rect.width));
      apply(ratio); setSplitRatio(ratio, false);
    };
    const up = () => {
      divider.classList.remove("dragging");
      divider.removeEventListener("pointermove", move);
      divider.removeEventListener("pointerup", up);
      setSplitRatio(splitRatio(), true);
      ui.sig["split-panel"] = null; renderSplitPanel();
    };
    divider.addEventListener("pointermove", move);
    divider.addEventListener("pointerup", up);
  });
  designer.append(lp, divider, rp);
  const card = el("article", "card");
  card.append(el("h3", null, "Ratio"), splitSlider((ratio) => apply(ratio)));
  const off = el("button", "btn danger-ghost", "Turn off split view");
  off.onclick = toggleSplit;
  body.append(designer, card, off);
}

// ---- containers ----
function renderContainers() {
  const host = $("#containers-list");
  const list = state.containers || [];
  if (!sigChanged("containers", [list, state.tabs.map((t) => t.containerId)])) return;
  host.innerHTML = "";
  if (!list.length) {
    host.appendChild(emptyState("No containers yet",
      "Create one below — for example Work, Banking or Shopping — then open tabs in it. " +
      "Each container has its own cookies and site storage.", "layers"));
    return;
  }
  const grid = el("div", "card-grid");
  for (const c of list) {
    const count = state.tabs.filter((t) => t.containerId === c.id).length;
    const card = el("article", "entity-card");
    const head = el("div", "entity-head");
    const ic = el("span", "entity-icon"); ic.setAttribute("aria-hidden", "true");
    ic.style.color = colorHex(c.color);
    ic.appendChild(icon("layers"));
    const grow = el("span", "grow");
    grow.append(el("span", "t", c.name),
      el("span", "u", count === 1 ? "1 open tab" : `${count} open tabs`));
    const dot = el("span", "color-dot"); dot.style.background = colorHex(c.color);
    head.append(ic, grow, dot);
    const actions = el("div", "entity-actions");
    const open = el("button", "btn primary", "Open tab");
    open.onclick = () => {
      const sent = call("openContainerTab", c.id);
      if (!sentOrDemo(sent, "Containers")) return;
      const id = Math.max(0, ...state.tabs.map((t) => +t.id || 0)) + 1;
      state.tabs.push({ id, kind: "standard", title: "Home", url: "oxide://home",
        blocked: 0, containerId: c.id, spaceId: effectiveSpaceId() || undefined });
      activate(id);
    };
    const del = el("button", "btn danger-ghost", "Delete");
    del.onclick = (e) => armOrRun("del-container-" + c.id, e.currentTarget, "Delete", () => {
      const sent = call("deleteContainer", c.id);
      if (!sentOrDemo(sent, "Containers")) return;
      state.containers = list.filter((x) => x.id !== c.id);
      render();
    });
    actions.append(open, del);
    card.append(head, actions);
    grid.appendChild(card);
  }
  host.appendChild(grid);
}
function renderContainerColors() {
  const host = $("#container-colors");
  host.innerHTML = "";
  host.appendChild(swatchRow(ui.containerColor, (c) => {
    ui.containerColor = c; renderContainerColors();
  }));
}

// ---- spaces panel ----
function renderSpacesPanel() {
  const host = $("#spaces-list");
  const list = state.spaces || [];
  if (!sigChanged("spaces-panel", [list, effectiveSpaceId(),
      state.tabs.map((t) => t.spaceId)])) return;
  host.innerHTML = "";
  if (!list.length) {
    host.appendChild(emptyState("No spaces yet",
      "Spaces keep separate tab sets for work, research and personal browsing. " +
      "Create your first one below.", "grid"));
    return;
  }
  const grid = el("div", "card-grid");
  for (const sp of list) {
    const count = state.tabs.filter((t) => t.spaceId === sp.id).length;
    const card = el("article", "entity-card" + (sp.id === effectiveSpaceId() ? " active-card" : ""));
    const head = el("div", "entity-head");
    const ic = el("span", "entity-icon"); ic.setAttribute("aria-hidden", "true");
    ic.style.color = colorHex(sp.color);
    ic.appendChild(icon("grid"));
    const grow = el("span", "grow");
    grow.append(el("span", "t", sp.name),
      el("span", "u", count === 1 ? "1 tab" : `${count} tabs`));
    head.append(ic, grow);
    if (sp.id === effectiveSpaceId()) head.appendChild(el("span", "pill", "Current"));
    const actions = el("div", "entity-actions");
    const go = el("button", "btn" + (sp.id === effectiveSpaceId() ? " ghost" : " primary"),
      sp.id === effectiveSpaceId() ? "Current space" : "Switch to space");
    go.disabled = sp.id === effectiveSpaceId();
    go.onclick = () => switchSpace(sp.id);
    actions.appendChild(go);
    card.append(head, actions);
    grid.appendChild(card);
  }
  host.appendChild(grid);
}

// ---- groups panel ----
function renderGroupsPanel() {
  const host = $("#groups-list");
  const list = state.groups || [];
  if (!sigChanged("groups-panel", [list, state.tabs.map((t) => t.group)])) return;
  host.innerHTML = "";
  if (!list.length) {
    host.appendChild(emptyState("No tab groups yet",
      "Group related tabs with Ctrl+Shift+G or Menu → Group this tab, then rename " +
      "and recolour the group here.", "layers"));
    return;
  }
  for (const g of list) {
    const members = state.tabs.filter((t) => t.group === g.id);
    const card = el("article", "card");
    const head = el("div", "entity-head");
    const dot = el("span", "color-dot"); dot.style.background = colorHex(g.color);
    dot.style.width = "14px"; dot.style.height = "14px";
    const grow = el("span", "grow");
    grow.append(el("span", "t", g.name),
      el("span", "u", members.map((t) => t.title || t.url).join(" · ") || "No tabs"));
    head.append(dot, grow);
    const form = el("form", "inline-form");
    const input = el("input"); input.type = "text"; input.value = g.name;
    input.maxLength = 40; input.setAttribute("aria-label", `Rename group ${g.name}`);
    const save = el("button", "btn", "Rename"); save.type = "submit";
    form.append(input, save, swatchRow(g.color, (c) => recolorGroup(g.id, c)));
    form.onsubmit = (e) => { e.preventDefault(); renameGroup(g.id, input.value); };
    card.append(head, form);
    host.appendChild(card);
  }
}

// ---- extensions (Chrome-style page) ----
function developerMode() { return !!state.settings.developerMode; }
function pinnedExtensionIds() {
  return String(state.settings.pinnedExtensions || "").split(",")
    .map((x) => x.trim()).filter(Boolean);
}
function extIcon(x, cls) {
  const ic = el("span", cls || "entity-icon", (x.name || "E")[0].toUpperCase());
  ic.setAttribute("aria-hidden", "true");
  if (x.icon && /^data:image\//.test(x.icon)) {
    ic.textContent = "";
    ic.appendChild(iconImg(x.icon, "entity-icon-img", () => {
      ic.textContent = (x.name || "E")[0].toUpperCase();
    }));
  }
  return ic;
}
function extSourceLabel(x) {
  return x.source === "bundled" || x.bundled ? "Bundled with Oxide"
    : x.source === "webstore" ? "Chrome Web Store" : "Unpacked (local)";
}
function renderExtensionsStatus() {
  const host = $("#extensions-status");
  if (!host) return;
  const dev = developerMode();
  const sig = [dev, DEMO, (state.extensions || []).length];
  if (!sigChanged("extensions-status", sig)) return;
  host.innerHTML = "";
  const h = el("h3");
  h.append(icon("store", "icon-sm"),
    document.createTextNode("Chrome Web Store — Add to Oxide"));
  host.appendChild(h);
  host.appendChild(el("p", "muted small",
    "The store opens in an Oxide tab. Add to Oxide shows the extension's " +
    "permissions first, then installs the signed package into Oxide; " +
    "restart finishes the install and it updates from the store. " +
    "Bundled Getrix is on by default and hands downloads to the Getrix app." +
    (dev ? " Developer mode is on: Load unpacked, Load packed (.zip/.crx), " +
      "Pack extension and Update are above." :
      " Turn on Developer mode (top right) to load unpacked or packed extensions.")));
  if (DEMO) host.appendChild(el("p", "muted small",
    "Demo data below — no extensions are really installed."));
}
function renderExtensionDetails() {
  const host = $("#extension-details");
  if (!host) return;
  const x = (state.extensions || []).find((y) => y.id === ui.extDetailsId);
  host.hidden = !x;
  if (!x) { host.innerHTML = ""; return; }
  const sig = [x, developerMode(), pinnedExtensionIds()];
  if (!sigChanged("ext-details", sig)) return;
  host.innerHTML = "";
  const card = el("article", "card ext-details-card");
  const back = el("button", "text-btn");
  back.append(icon("arrow-left", "icon-sm"), document.createTextNode(" All extensions"));
  back.onclick = () => { ui.extDetailsId = null; ui.sig["ext-details"] = null; renderExtensions(); };
  const head = el("div", "entity-head");
  const grow = el("span", "grow");
  grow.append(el("span", "t", x.name),
    el("span", "u", `Version ${x.version || "—"} · ${extSourceLabel(x)}`));
  head.append(extIcon(x), grow);
  card.append(back, head);
  if (x.description) card.appendChild(el("p", "muted", x.description));
  const rows = [
    ["ID", x.id],
    ["Permission risk", x.risk || "—"],
    ["Permissions", (x.permissions || []).join(", ") || "None"],
    ["Site access requested", (x.hostPermissions || []).join(", ") || "None"],
  ];
  for (const [k, v] of rows) {
    const row = el("div", "row");
    row.append(el("span", null, k), el("span", "muted ext-detail-val", v));
    card.appendChild(row);
  }
  // Site access (Chrome Details): all / specific / on click.
  const accessRow = el("label", "row");
  accessRow.appendChild(el("span", null, "Site access"));
  const sel = el("select");
  sel.setAttribute("aria-label", `Site access for ${x.name}`);
  for (const [v, label] of [["all", "On all sites"],
      ["specific", "On specific sites"], ["click", "On click"]]) {
    const o = el("option", null, label); o.value = v;
    o.selected = (x.siteAccess || "all") === v;
    sel.appendChild(o);
  }
  accessRow.appendChild(sel);
  card.appendChild(accessRow);
  const patternsRow = el("div", "row");
  patternsRow.hidden = sel.value !== "specific";
  const patterns = el("input");
  patterns.type = "text"; patterns.spellcheck = false;
  patterns.placeholder = "https://*.example.com/*, https://example.org/*";
  patterns.value = (x.sitePatterns || []).join(", ");
  patterns.setAttribute("aria-label", "Specific sites");
  const saveAccess = el("button", "btn", "Save site access");
  saveAccess.onclick = () => {
    const sent = call("extensionSiteAccess", x.id, sel.value, patterns.value);
    if (!sentOrDemo(sent, "Site access")) return;
    x.siteAccess = sel.value;
    x.sitePatterns = patterns.value.split(",").map((v) => v.trim()).filter(Boolean);
    showNotice("Site access saved — restart Oxide to apply.");
    ui.sig["ext-details"] = null; renderExtensions();
  };
  sel.onchange = () => { patternsRow.hidden = sel.value !== "specific"; };
  patternsRow.append(patterns, saveAccess);
  card.appendChild(patternsRow);
  const pinRow = el("label", "row");
  pinRow.appendChild(el("span", null, "Pin to toolbar"));
  const pin = el("input"); pin.type = "checkbox";
  pin.checked = pinnedExtensionIds().includes(x.id);
  pin.onchange = () => {
    let ids = pinnedExtensionIds();
    ids = pin.checked ? [...new Set([...ids, x.id])]
      : ids.filter((id) => id !== x.id);
    updateSettings({ pinnedExtensions: ids.join(",") });
    renderPinnedExtensions();
  };
  pinRow.appendChild(pin);
  card.appendChild(pinRow);
  const privRow = el("label", "row");
  privRow.appendChild(el("span", null, "Allow in private tabs"));
  const priv = el("input"); priv.type = "checkbox";
  priv.checked = !!state.settings.extensionsInPrivate;
  priv.onchange = () => updateSettings({ extensionsInPrivate: priv.checked });
  privRow.appendChild(priv);
  card.appendChild(privRow);
  if (developerMode() && x.source === "unpacked") {
    const reload = el("button", "btn");
    reload.append(icon("rotate-cw", "icon-sm"),
      document.createTextNode("Reload extension"));
    reload.onclick = () => {
      const sent = call("extensionReload", x.id);
      if (sentOrDemo(sent, "Reload")) showNotice("Reloading from folder — restart to run new code.");
    };
    card.appendChild(reload);
  }
  host.appendChild(card);
}
function renderExtensions() {
  renderExtensionsStatus();
  const devToggle = $("#developer-mode");
  if (devToggle && document.activeElement !== devToggle)
    devToggle.checked = developerMode();
  const devBar = $("#dev-toolbar");
  if (devBar) devBar.hidden = !developerMode();
  renderExtensionDetails();
  const host = $("#extensions-list");
  if (!host) return;
  host.hidden = !!ui.extDetailsId;
  const q = ui.extensionsQuery.toLowerCase();
  const list = (state.extensions || []).filter((x) =>
    !q || (x.name + " " + (x.description || "")).toLowerCase().includes(q));
  if (!sigChanged("extensions", [list, q, developerMode()])) return;
  host.innerHTML = "";
  if (!list.length) {
    host.appendChild(emptyState(q ? "No matches" : "No extensions installed",
      q ? "Try a different search."
        : "Install from the Chrome Web Store (Add to Oxide), or turn on " +
          "Developer mode to load an unpacked or packed extension. " +
          "Oxide's Shield already blocks ads and trackers.",
      "puzzle"));
    return;
  }
  const grid = el("div", "card-grid ext-grid");
  for (const x of list) {
    const card = el("article", "entity-card ext-card");
    const head = el("div", "entity-head");
    const grow = el("span", "grow");
    grow.append(el("span", "t", x.name),
      el("span", "u", x.version ? `Version ${x.version}` : x.id));
    head.append(extIcon(x), grow);
    if (developerMode() && x.source === "unpacked") {
      const reload = el("button", "icon-btn ext-reload");
      reload.title = `Reload ${x.name}`;
      reload.setAttribute("aria-label", reload.title);
      reload.appendChild(icon("rotate-cw", "icon-sm"));
      reload.onclick = () => {
        const sent = call("extensionReload", x.id);
        if (sentOrDemo(sent, "Reload")) showNotice("Reloading from folder — restart to run new code.");
      };
      head.appendChild(reload);
    }
    card.appendChild(head);
    if (x.description) card.appendChild(el("p", "muted small ext-desc", x.description));
    if (developerMode())
      card.appendChild(el("p", "muted small ext-id", `ID: ${x.id}`));
    const meta = el("div", "perm-list");
    meta.appendChild(el("span", "pill muted-pill", extSourceLabel(x)));
    if (x.risk) meta.appendChild(el("span",
      "pill" + (/high|critical/i.test(x.risk) ? " danger-pill" : " muted-pill"),
      `Risk: ${x.risk}`));
    card.appendChild(meta);
    const actions = el("div", "entity-actions ext-actions");
    const details = el("button", "btn ghost", "Details");
    details.onclick = () => {
      ui.extDetailsId = x.id; ui.sig["ext-details"] = null; renderExtensions();
    };
    const remove = el("button", "btn ghost danger-ghost",
      x.bundled ? "Turn off" : "Remove");
    remove.onclick = (e) => armOrRun("rm-ext-" + x.id, e.currentTarget,
      x.bundled ? "Turn off" : "Remove", () => {
      const sent = call("extensionRemove", x.id);
      if (!sentOrDemo(sent, "Extensions")) return;
      if (x.bundled) { x.enabled = false; state.settings.getrixExtensionEnabled = false; }
      else state.extensions = (state.extensions || []).filter((y) => y.id !== x.id);
      render();
    });
    const spacer = el("span", "spacer");
    const isEnabled = x.enabled != null ? !!x.enabled : !x.disabled;
    const toggle = el("input"); toggle.type = "checkbox"; toggle.checked = isEnabled;
    toggle.setAttribute("aria-label", `Enable ${x.name}`);
    toggle.onchange = () => {
      const sent = call("extensionToggle", x.id, toggle.checked);
      if (!sentOrDemo(sent, "Extensions")) { toggle.checked = isEnabled; return; }
      x.enabled = toggle.checked; render();
    };
    actions.append(details, remove, spacer, toggle);
    card.appendChild(actions);
    grid.appendChild(card);
  }
  host.appendChild(grid);
}
// Pinned extension icons in the toolbar (Chrome puzzle menu + pins).
function renderPinnedExtensions() {
  const host = $("#pinned-extensions");
  if (!host) return;
  const ids = pinnedExtensionIds();
  // Cap visible pins so the header never crowds again; the rest stay
  // one click away in the Extensions (puzzle) menu, Chrome-style.
  const list = (state.extensions || []).filter((x) =>
    ids.includes(x.id) && x.enabled !== false).slice(0, 3);
  const sig = JSON.stringify(list.map((x) => [x.id, x.name, x.icon || ""]));
  if (host.dataset.sig === sig) return;
  host.dataset.sig = sig;
  host.innerHTML = "";
  for (const x of list) {
    const b = el("button", "icon-btn pinned-ext");
    b.title = x.name;
    b.setAttribute("aria-label", x.name);
    if (x.icon && /^data:image\//.test(x.icon))
      b.appendChild(iconImg(x.icon, "pinned-ext-img", () => {}));
    else b.appendChild(icon("puzzle"));
    b.onclick = (e) => openExtToolbarPop(e.currentTarget, x.id);
    host.appendChild(b);
  }
}
function openExtToolbarPop(anchor, focusId) {
  const pop = $("#ext-toolbar-pop");
  if (!pop) return;
  if (MODE === "chrome") { openPanel("extensions"); return; }
  const show = pop.hidden || focusId;
  closePopovers();
  if (!show) return;
  pop.innerHTML = "";
  pop.appendChild(el("h3", "pop-title", "Extensions"));
  const list = (state.extensions || []).filter((x) => x.enabled !== false);
  if (!list.length)
    pop.appendChild(el("p", "muted small", "No enabled extensions."));
  for (const x of list) {
    const row = el("div", "ext-pop-row");
    row.appendChild(extIcon(x, "entity-icon ext-pop-icon"));
    const grow = el("span", "grow");
    grow.append(el("span", "t", x.name),
      el("span", "u", extSourceLabel(x)));
    const pin = el("button", "icon-btn");
    const pinned = pinnedExtensionIds().includes(x.id);
    pin.title = pinned ? `Unpin ${x.name} from toolbar` : `Pin ${x.name} to toolbar`;
    pin.setAttribute("aria-label", pin.title);
    pin.setAttribute("aria-pressed", String(pinned));
    pin.appendChild(icon("pin", "icon-sm"));
    pin.classList.toggle("on", pinned);
    pin.onclick = () => {
      let ids = pinnedExtensionIds();
      ids = pinned ? ids.filter((id) => id !== x.id) : [...ids, x.id];
      updateSettings({ pinnedExtensions: ids.join(",") });
      renderPinnedExtensions();
      openExtToolbarPop(anchor, x.id);
    };
    row.append(grow, pin);
    pop.appendChild(row);
    if (focusId === x.id) {
      // Extension popup area: Oxide cannot host the extension's own
      // popup page in CEF Alloy; show its actions honestly instead.
      const actions = el("div", "ext-pop-actions");
      const manage = el("button", "btn ghost", "Manage extension");
      manage.onclick = () => {
        closePopovers(); ui.extDetailsId = x.id; openPanel("extensions");
      };
      actions.appendChild(manage);
      pop.appendChild(actions);
    }
  }
  const foot = el("button", "btn ghost pop-foot", "Manage extensions");
  foot.onclick = () => { closePopovers(); openPanel("extensions"); };
  pop.appendChild(foot);
  pop.hidden = false;
  ui.popReturn = anchor || $("#extensions-btn");
  const btn = $("#extensions-btn");
  if (btn) btn.setAttribute("aria-expanded", "true");
}
// ---- media controls (Chrome toolbar media icon) ----
function fmtTime(sec) {
  sec = Math.max(0, Math.floor(sec || 0));
  const m = Math.floor(sec / 60), r = sec % 60;
  return m + ":" + String(r).padStart(2, "0");
}
function renderMediaControls() {
  const ms = state.mediaSession;
  const btn = $("#media-controls-btn");
  if (btn) btn.hidden = !(ms && (ms.playing || ms.audible || ms.title));
  const pop = $("#media-controls-pop");
  if (!pop || pop.hidden) return;
  const sig = JSON.stringify(ms || {});
  if (pop.dataset.sig === sig && pop.childNodes.length) return;
  pop.dataset.sig = sig;
  pop.innerHTML = "";
  pop.appendChild(el("h3", "pop-title", "Media controls"));
  if (!ms || !ms.title) {
    pop.appendChild(el("p", "muted small", "Nothing is playing."));
    return;
  }
  const head = el("div", "media-ctl-head");
  const art = el("span", "entity-icon media-ctl-art");
  if (typeof ms.artwork === "string" && /^(https?:|data:image\/)/.test(ms.artwork)) {
    const img = el("img"); img.src = ms.artwork; img.alt = "";
    img.onerror = () => { img.remove(); art.appendChild(icon(ms.video ? "film" : "music")); };
    art.appendChild(img);
  } else art.appendChild(icon(ms.video ? "film" : "music"));
  const grow = el("span", "grow");
  grow.append(el("span", "t", ms.title),
    el("span", "u", ms.artist || hostOf((state.tabs.find((t) => t.id === ms.tabId) || {}).url || "")));
  head.append(art, grow);
  pop.appendChild(head);
  if (ms.duration > 0) {
    const seek = el("input", "media-seek");
    seek.type = "range"; seek.min = "0"; seek.max = String(Math.floor(ms.duration));
    seek.value = String(Math.floor(ms.position || 0));
    seek.setAttribute("aria-label", "Seek");
    seek.onchange = () => {
      const sent = call("mediaControl", ms.tabId, "seek", seek.value);
      sentOrDemo(sent, "Media controls");
    };
    const times = el("div", "media-times muted small");
    times.append(el("span", null, fmtTime(ms.position)),
      el("span", null, fmtTime(ms.duration)));
    pop.append(seek, times);
  }
  const ctl = el("div", "media-ctl-row");
  const mk = (ic, label, action, value) => {
    const b = el("button", "icon-btn media-ctl-btn");
    b.title = label; b.setAttribute("aria-label", label);
    b.appendChild(icon(ic));
    b.onclick = () => {
      const sent = call("mediaControl", ms.tabId, action, value);
      if (!sentOrDemo(sent, "Media controls")) return;
      if (action === "play" || action === "pause") {
        ms.playing = action === "play";
        pop.dataset.sig = ""; renderMediaControls();
      }
    };
    return b;
  };
  ctl.append(
    mk("skip-back", "Previous track", "prev"),
    mk("rotate-cw", "Back 10 seconds", "seekBy", "-10"),
    mk(ms.playing ? "pause" : "play", ms.playing ? "Pause" : "Play",
      ms.playing ? "pause" : "play"),
    mk("rotate-cw", "Forward 10 seconds", "seekBy", "10"),
    mk("skip-forward", "Next track", "next"));
  if (ms.video) ctl.appendChild(mk("pip", "Picture in picture", "pip"));
  const mute = el("button", "icon-btn media-ctl-btn");
  mute.title = ms.muted ? "Unmute tab" : "Mute tab";
  mute.setAttribute("aria-label", mute.title);
  mute.appendChild(icon(ms.muted ? "volume-x" : "volume"));
  mute.onclick = () => toggleMuteTab(state.tabs.find((t) => t.id === ms.tabId));
  ctl.appendChild(mute);
  pop.appendChild(ctl);
  const go = el("button", "btn ghost pop-foot", "Go to tab");
  go.onclick = () => { closePopovers(); activate(ms.tabId); };
  pop.appendChild(go);
}
function openMediaControls(anchor) {
  const pop = $("#media-controls-pop");
  if (!pop) return;
  const show = pop.hidden;
  closePopovers();
  if (!show) return;
  pop.hidden = false;
  pop.dataset.sig = "";
  renderMediaControls();
  ui.popReturn = anchor || $("#media-controls-btn");
  const btn = $("#media-controls-btn");
  if (btn) btn.setAttribute("aria-expanded", "true");
}
// ---- local profiles (no account) ----
function profileNames() {
  const names = String(state.settings.profiles || "Default").split(",")
    .map((x) => x.trim()).filter(Boolean);
  return names.length ? names : ["Default"];
}
function renderProfiles() {
  const current = state.settings.profileName || "Default";
  const cur = $("#profile-current");
  if (cur) cur.textContent = current;
  const list = $("#profile-list");
  if (list) {
    const sig = JSON.stringify([current, profileNames()]);
    if (list.dataset.sig !== sig) {
      list.dataset.sig = sig;
      list.innerHTML = "";
      for (const name of profileNames()) {
        const row = el("div", "row");
        const left = el("span");
        left.append(icon("user", "icon-sm"),
          document.createTextNode(" " + name +
            (name === current ? " (current)" : "")));
        row.appendChild(left);
        if (name !== current) {
          const open = el("button", "btn ghost", "Open profile");
          open.onclick = () => switchProfile(name);
          row.appendChild(open);
        }
        list.appendChild(row);
      }
    }
  }
  const pop = $("#profile-pop");
  if (pop && !pop.hidden) {
    const sig = JSON.stringify([current, profileNames()]);
    if (pop.dataset.sig !== sig) {
      pop.dataset.sig = sig;
      pop.innerHTML = "";
      pop.appendChild(el("h3", "pop-title", current));
      pop.appendChild(el("p", "muted small",
        "Local profile — no account, nothing leaves this device."));
      for (const name of profileNames()) {
        if (name === current) continue;
        const b = el("button", "menu-item");
        b.append(icon("user", "icon-sm"),
          document.createTextNode("Open " + name + " profile"));
        b.onclick = () => { closePopovers(); switchProfile(name); };
        pop.appendChild(b);
      }
      const manage = el("button", "btn ghost pop-foot", "Manage profiles");
      manage.onclick = () => {
        closePopovers(); openPanel("settings");
        const card = $("#set-you");
        if (card) card.scrollIntoView({ block: "start" });
      };
      pop.appendChild(manage);
    }
  }
}
function switchProfile(name) {
  const sent = call("profileSwitch", name);
  if (!sentOrDemo(sent, "Profiles")) return;
  const names = profileNames();
  if (!names.some((n) => n.toLowerCase() === name.toLowerCase()))
    updateSettings({ profiles: [...names, name].join(",") });
  showNotice(DEMO
    ? `Demo: profile "${name}" would open in a new Oxide window.`
    : `Opening profile "${name}" in a new Oxide window.`);
}
function openProfilePop(anchor) {
  const pop = $("#profile-pop");
  if (!pop) return;
  if (MODE === "chrome") { openPanel("settings"); return; }
  const show = pop.hidden;
  closePopovers();
  if (!show) return;
  pop.hidden = false;
  pop.dataset.sig = "";
  renderProfiles();
  ui.popReturn = anchor || $("#profile-btn");
  const btn = $("#profile-btn");
  if (btn) btn.setAttribute("aria-expanded", "true");
}
// ---- reader ----
function renderReader() {
  const host = $("#reader-body");
  const reader = state.reader;
  const t = activeTab();
  if (!sigChanged("reader", [reader, t && t.url, ui.readerFont,
      ui.readerSerif, ui.readerWide])) return;
  host.innerHTML = "";
  const toolbar = el("div", "reader-toolbar");
  const smaller = el("button", "btn ghost", "A−");
  smaller.title = "Smaller text";
  smaller.setAttribute("aria-label", "Decrease reader text size");
  smaller.onclick = () => { ui.readerFont = Math.max(14, ui.readerFont - 1); renderReader(); };
  const bigger = el("button", "btn ghost", "A+");
  bigger.title = "Larger text";
  bigger.setAttribute("aria-label", "Increase reader text size");
  bigger.onclick = () => { ui.readerFont = Math.min(24, ui.readerFont + 1); renderReader(); };
  const serif = el("button", "btn" + (ui.readerSerif ? "" : " ghost"), "Serif");
  serif.setAttribute("aria-pressed", String(ui.readerSerif));
  serif.onclick = () => { ui.readerSerif = !ui.readerSerif; renderReader(); };
  const wide = el("button", "btn" + (ui.readerWide ? "" : " ghost"), "Wide");
  wide.setAttribute("aria-pressed", String(ui.readerWide));
  wide.onclick = () => { ui.readerWide = !ui.readerWide; renderReader(); };
  toolbar.append(smaller, bigger, serif, wide, el("span", "spacer"));
  const reload = el("button", "btn ghost");
  reload.append(icon("rotate-cw", "icon-sm"), document.createTextNode("Re-extract"));
  reload.onclick = () => {
    const sent = call("openReader");
    sentOrDemo(sent, "Reader view");
  };
  toolbar.appendChild(reload);
  host.appendChild(toolbar);
  const paragraphs = reader && (reader.paragraphs ||
    ((reader.content || reader.text || reader.body)
      ? String(reader.content || reader.text || reader.body).split(/\n{2,}/) : null));
  if (!reader || reader.available === false || !paragraphs || !paragraphs.length) {
    host.appendChild(emptyState("Nothing to read here yet",
      "Reader view extracts the article from the current page locally — no clutter, " +
      "no ads, nothing sent anywhere. Open an article, then try again.",
      "book-open", "Extract this page", () => {
        const sent = call("openReader");
        if (sentOrDemo(sent, "Reader view") && !sent)
          showNotice("Demo: reader content is sample text.");
      }));
    return;
  }
  const article = el("article", "reader-article" + (ui.readerSerif ? " serif" : "")
    + (ui.readerWide ? " wide" : ""));
  article.style.fontSize = ui.readerFont + "px";
  article.appendChild(el("h1", null, reader.title || (t && t.title) || "Reader view"));
  if (reader.byline) article.appendChild(el("p", "byline", reader.byline));
  for (const para of paragraphs) article.appendChild(el("p", null, para));
  host.appendChild(article);
}

// ---- translate ----
// Bergamot language packs: state.bergamot.packs (legacy
// bergamotPacks / translate.packs still read) with install/remove via
// bergamotInstall(id) / bergamotRemove(id). Absent state stays honest:
// no packs in this build, local translate is the core's glossary
// stopgap — never claim Bergamot is running.
function bergamotState() {
  const raw = state.bergamot;
  if (raw && typeof raw === "object" && !Array.isArray(raw)) return raw;
  return null;
}
function bergamotPacks() {
  const raw = state.bergamot;
  const packs = Array.isArray(raw) ? raw
    : raw && Array.isArray(raw.packs) ? raw.packs
    : state.bergamotPacks
    || (state.translate && state.translate.packs) || null;
  return Array.isArray(packs) ? packs : null;
}
function bergamotPackId(pack) {
  return pack.id ?? pack.pair ?? pack.name ??
    (pack.from && pack.to ? `${pack.from}-${pack.to}` : "");
}
function bergamotPackStatus(pack) {
  if (pack.status) return String(pack.status).toLowerCase();
  if (pack.installed) return "installed";
  if (pack.downloading) return "downloading";
  return "available";
}
function renderBergamotPacks(host) {
  if (!host) return;
  const packs = bergamotPacks();
  const overall = bergamotState();
  const sig = JSON.stringify([packs, overall && overall.status]);
  if (host.dataset.bergamotSig === sig && host.childNodes.length) return;
  const activePack = host.contains(document.activeElement)
    ? document.activeElement.dataset.packId : null;
  host.dataset.bergamotSig = sig;
  host.innerHTML = "";
  const installed = packs
    ? packs.filter((x) => bergamotPackStatus(x) === "installed").length : 0;
  const h = el("div", "row");
  h.append(el("span", null, "Bergamot language packs"),
    el("span", "pill" + (packs && packs.length ? "" : " muted-pill"),
      packs && packs.length ? `${installed} installed`
        : "Not in this build yet"));
  host.appendChild(h);
  if (overall && overall.status)
    host.appendChild(el("p", "muted small", String(overall.status)));
  if (!packs || !packs.length) {
    host.appendChild(el("p", "muted small",
      "Offline Bergamot models aren't bundled or downloadable in this build yet. " +
      "Local translation currently uses a small on-device glossary, so coverage is " +
      "partial — the Translate panel shows the real coverage after each run. " +
      "When packs land they'll appear here to download once and use offline."));
    return;
  }
  for (const pack of packs) {
    const id = bergamotPackId(pack);
    const status = bergamotPackStatus(pack);
    const name = pack.name || pack.pair ||
      `${pack.from || "?"} → ${pack.to || "?"}`;
    const row = el("div", "pack-row");
    const grow = el("span", "grow");
    grow.append(el("span", "t", name));
    const meta = [pack.size ? fmtBytes(pack.size) : "",
      pack.version ? `v${pack.version}` : "",
      status === "installed" ? "Installed · works offline" :
      status === "downloading" ? "Downloading…" :
      status === "removing" ? "Removing…" :
      status === "error" ? (pack.error || "Download failed") : "Available"]
      .filter(Boolean).join(" · ");
    if (meta) grow.appendChild(el("span", "u", meta));
    row.appendChild(grow);
    const act = (label, method, nextStatus, notice) => {
      const btn = el("button", "btn" + (method === "bergamotRemove" ? " ghost" : ""),
        label);
      btn.type = "button";
      btn.dataset.packId = String(id);
      btn.setAttribute("aria-label", `${label} ${name} language pack`);
      btn.onclick = () => {
        const sent = call(method, id);
        if (!sentOrDemo(sent, "Bergamot packs")) return;
        if (DEMO) { showNotice("Demo: no pack was changed."); return; }
        pack.status = nextStatus; // optimistic; core state confirms
        host.dataset.bergamotSig = "";
        renderBergamotPacks(host);
        showNotice(notice);
      };
      return btn;
    };
    if (status === "installed")
      row.appendChild(act("Remove", "bergamotRemove", "removing",
        `Removing ${name} pack…`));
    else if (status === "downloading" || status === "removing") {
      const pill = el("span", "pill muted-pill");
      pill.append(el("span", "spinner-inline"),
        document.createTextNode(status === "downloading"
          ? `Downloading${pack.progress != null
              ? " " + Math.round(pack.progress) + "%" : "…"}`
          : "Removing…"));
      pill.setAttribute("role", "status");
      row.appendChild(pill);
    } else
      row.appendChild(act(status === "error" ? "Retry install" : "Install",
        "bergamotInstall", "downloading", `Downloading ${name} pack…`));
    if (status === "downloading" && pack.progress != null) {
      const bar = el("div", "pack-progress");
      bar.setAttribute("role", "progressbar");
      bar.setAttribute("aria-label", `${name} pack download`);
      bar.setAttribute("aria-valuemin", "0");
      bar.setAttribute("aria-valuemax", "100");
      bar.setAttribute("aria-valuenow",
        String(Math.max(0, Math.min(100, Math.round(pack.progress)))));
      const fill = el("span");
      fill.style.width = bar.getAttribute("aria-valuenow") + "%";
      bar.appendChild(fill);
      row.appendChild(bar);
    }
    host.appendChild(row);
  }
  if (activePack != null) {
    const again = host.querySelector(
      `button[data-pack-id="${CSS.escape(activePack)}"]`);
    if (again) again.focus({ preventScroll: true });
  }
}
const LANGUAGES = [["en", "English"], ["es", "Spanish"], ["fr", "French"],
  ["de", "German"], ["it", "Italian"], ["pt", "Portuguese"], ["nl", "Dutch"],
  ["ar", "Arabic"], ["ur", "Urdu"], ["hi", "Hindi"], ["zh", "Chinese"],
  ["ja", "Japanese"], ["ko", "Korean"], ["ru", "Russian"], ["tr", "Turkish"]];
function renderTranslate() {
  const host = $("#translate-body");
  const tr = state.translate || {};
  const t = activeTab();
  const provider = state.settings.translateProvider || "google";
  if (!sigChanged("translate", [tr, provider, t && t.kind, t && t.url])) return;
  host.innerHTML = "";
  const card = el("article", "card");
  const h = el("h3");
  h.append(icon("languages"), document.createTextNode("Translate this page"));
  card.appendChild(h);
  card.appendChild(el("p", "muted",
    `Detected language: ${tr.detected || tr.detectedLanguage || tr.sourceLang || tr.from || "not detected yet"}` +
    (t && hostOf(t.url) ? ` · ${hostOf(t.url)}` : "")));
  const langRow = el("div", "lang-row");
  const select = el("select");
  select.setAttribute("aria-label", "Translate into");
  for (const [code, name] of LANGUAGES) {
    const opt = el("option", null, name); opt.value = code;
    if (code === (tr.target || tr.targetLang || "en")) opt.selected = true;
    select.appendChild(opt);
  }
  const go = el("button", "btn primary", "Translate");
  const privateTab = t && t.kind === "private";
  go.onclick = () => {
    const sent = call("translatePage", select.value);
    if (!sentOrDemo(sent, "Translate")) return;
    state.translate = { ...tr, target: select.value, status: "translating" };
    ui.sig.translate = null; render();
    showNotice(provider === "google"
      ? "Translating with Google — page text is sent to Google."
      : "Translating locally on this device — nothing leaves it.");
  };
  langRow.append(select, go);
  card.appendChild(langRow);
  const segRow = el("div", "row");
  segRow.appendChild(el("span", null, "Translation engine"));
  const seg = el("span", "seg");
  for (const [value, label] of [["bergamot", "Local (Bergamot)"], ["google", "Google"]]) {
    const b = el("button", value === provider ? "on" : "", label);
    b.disabled = value === "google" && privateTab;
    b.title = b.disabled ? "Google Translate is never offered in private tabs" : "";
    b.onclick = () => updateSettings({ translateProvider: value });
    seg.appendChild(b);
  }
  segRow.appendChild(seg);
  card.appendChild(segRow);
  if (tr.status) card.appendChild(el("p", "muted small",
    tr.status === "translating" ? "Translating…" :
    tr.status === "done" ? "Translated. Reload the page to see the original." :
    tr.status === "failed" ? "Translation failed — the page was left unchanged." : ""));
  // Core result shape {from,to,text,coverage,engine}: show what it
  // actually produced, with honest coverage for the glossary stopgap.
  if (tr.text) {
    const pct = tr.coverage != null
      ? ` · ${Math.round(tr.coverage <= 1 ? tr.coverage * 100 : tr.coverage)}% glossary coverage`
      : "";
    card.appendChild(el("p", "muted small",
      `Local result${tr.from ? ` (${tr.from} → ${tr.to || "en"})` : ""}${pct}` +
      (bergamotPacks() ? "" : " — Bergamot packs aren't in this build yet, so this is partial.")));
    card.appendChild(el("p", "translate-result", tr.text));
  }
  host.appendChild(card);
  if (provider === "google") {
    host.appendChild(el("div", "warning-card",
      privateTab
        ? "Google Translate is unavailable in private tabs. Switch to Local to translate here."
        : "Privacy: with Google selected, the page text is sent to Google to translate. " +
          "Local keeps everything on this device."));
  } else {
    const packsCard = el("article", "card");
    renderBergamotPacks(packsCard);
    host.appendChild(packsCard);
  }
}

// ---- vault ----
function renderVault() {
  const host = $("#vault-body");
  const vault = state.vault || { exists: false, unlocked: false, items: [] };
  if (!sigChanged("vault", [vault.exists, vault.unlocked, vault.items,
      ui.vaultQuery, vaultAutofillInfo(),
      hostOf(activeTab() ? activeTab().url : "")])) return;
  host.innerHTML = "";
  const autofillCard = el("article", "card autofill-card");
  const afHead = el("h3");
  afHead.append(icon("key", "icon-sm"),
    document.createTextNode("Autofill"));
  const afStatus = el("p", "muted small", vaultAutofillStatus());
  afStatus.setAttribute("role", "status");
  const afBtn = el("button", "btn", "Autofill this page");
  afBtn.type = "button";
  afBtn.onclick = runVaultAutofill;
  autofillCard.append(afHead, afStatus, afBtn);
  host.appendChild(autofillCard);
  if (!vault.unlocked) {
    const card = el("div", "vault-lock");
    const ic = el("span", "entity-icon"); ic.setAttribute("aria-hidden", "true"); ic.appendChild(icon("key"));
    card.append(ic, el("h3", null, vault.exists ? "Vault is locked" : "Create your vault"),
      el("p", "muted small", vault.exists
        ? "Enter your master password to unlock. The vault is encrypted on this " +
          "device only — there is no account and no recovery."
        : "One master password encrypts your logins on this device. There is no " +
          "account, no server copy and no password recovery — keep it safe."));
    const form = el("form");
    const pw = el("input"); pw.type = "password";
    pw.placeholder = vault.exists ? "Master password" : "New master password";
    pw.autocomplete = vault.exists ? "current-password" : "new-password";
    pw.setAttribute("aria-label", pw.placeholder);
    form.appendChild(pw);
    let confirm = null;
    if (!vault.exists) {
      confirm = el("input"); confirm.type = "password";
      confirm.placeholder = "Repeat master password";
      confirm.autocomplete = "new-password";
      confirm.setAttribute("aria-label", confirm.placeholder);
      form.appendChild(confirm);
    }
    const submit = el("button", "btn primary",
      vault.exists ? "Unlock vault" : "Create vault");
    submit.type = "submit";
    form.appendChild(submit);
    form.onsubmit = (e) => {
      e.preventDefault();
      if (!vault.exists && pw.value !== confirm.value) {
        showNotice("Master passwords don't match."); return;
      }
      if (pw.value.length < 8) {
        showNotice("Use a master password of at least 8 characters."); return;
      }
      const sent = vault.exists ? call("vaultUnlock", pw.value)
                                : call("vaultCreate", pw.value);
      pw.value = ""; if (confirm) confirm.value = "";
      if (!sentOrDemo(sent, "The vault")) return;
      if (DEMO) { // demo only: any 8+ char password unlocks the sample vault
        state.vault = { ...vault, exists: true, unlocked: true };
        ui.sig.vault = null; render();
      } else showNotice(vault.exists ? "Unlocking…" : "Creating vault…");
    };
    card.appendChild(form);
    host.appendChild(card);
    return;
  }
  const tools = el("div", "screen-tools");
  const search = el("input"); search.type = "search";
  search.placeholder = "Search vault"; search.value = ui.vaultQuery;
  search.setAttribute("aria-label", "Search vault");
  search.oninput = () => { ui.vaultQuery = search.value; ui.sig.vault = null; renderVault();
    const again = $("#vault-body input[type=search]");
    if (again) { again.focus(); again.setSelectionRange(again.value.length, again.value.length); } };
  const lock = el("button", "btn ghost");
  lock.append(icon("lock", "icon-sm"), document.createTextNode("Lock vault"));
  lock.onclick = () => {
    call("vaultLock");
    state.vault = { ...vault, unlocked: false };
    ui.sig.vault = null; render();
  };
  tools.append(search, lock);
  host.appendChild(tools);
  const q = ui.vaultQuery.toLowerCase();
  const items = (vault.items || []).filter((i) =>
    !q || ((i.site || i.origin || i.title || "") + " " +
      (i.username || i.usernameMasked || "")).toLowerCase().includes(q));
  if (!items.length) {
    host.appendChild(emptyState(q ? "No matches" : "No saved logins yet",
      "Add a login below. Passwords stay encrypted in the local vault and are " +
      "shown masked here.", "key"));
  } else {
    const grid = el("div", "card-grid");
    for (const item of items) {
      const card = el("article", "entity-card");
      const head = el("div", "entity-head");
      const siteName = item.site || item.origin || item.title || "Login";
      const ic = el("span", "entity-icon", siteName[0].toUpperCase()); ic.setAttribute("aria-hidden", "true");
      const grow = el("span", "grow");
      grow.append(el("span", "t", siteName),
        el("span", "u", item.username || item.usernameMasked || ""));
      head.append(ic, grow);
      card.append(head, el("p", "masked", "••••••••••"));
      grid.appendChild(card);
    }
    host.appendChild(grid);
  }
  const addCard = el("article", "card");
  addCard.appendChild(el("h3", null, "Add a login"));
  const form = el("form", "inline-form");
  const site = el("input"); site.type = "text"; site.placeholder = "Site — e.g. github.com";
  site.setAttribute("aria-label", "Site"); site.spellcheck = false;
  const user = el("input"); user.type = "text"; user.placeholder = "Username";
  user.setAttribute("aria-label", "Username"); user.autocomplete = "username";
  const pass = el("input"); pass.type = "password"; pass.placeholder = "Password";
  pass.setAttribute("aria-label", "Password"); pass.autocomplete = "new-password";
  const add = el("button", "btn primary", "Add login"); add.type = "submit";
  form.append(site, user, pass, add);
  form.onsubmit = (e) => {
    e.preventDefault();
    if (!site.value.trim() || !pass.value) {
      showNotice("A site and password are required."); return;
    }
    const login = { site: site.value.trim(), username: user.value.trim(),
      password: pass.value };
    const sent = call("vaultAddLogin", login.site, login.username, login.password);
    pass.value = "";
    if (!sentOrDemo(sent, "The vault")) return;
    // Never keep the password in UI state — masked entry only.
    state.vault = { ...vault, items: [...(vault.items || []),
      { id: "v" + nextLocalId++, site: login.site,
        username: login.username ? login.username[0] + "••••" : "", masked: true }] };
    ui.sig.vault = null; render();
    showNotice("Login saved to the local vault.");
  };
  addCard.appendChild(form);
  host.appendChild(addCard);
}

// ---- LAN sync (Settings card) ----
// Honest status: encrypted bundle file (state.sync = {phraseSet,
// lastExportMs}; phrase shown once, never persisted in plain text)
// plus LAN pairing when the core reports it ({status, peers,
// pairCode, discovering} + syncPairStart/syncPairJoin/syncDiscover).
// The UI must not imply automatic sync the core has not reported.
function renderSync() {
  const host = $("#sync-body");
  if (!host) return;
  const rawSync = state.sync || {};
  const sync = { ...rawSync,
    phrase: rawSync.phrase || rawSync.pairingPhrase || rawSync.code || "",
    peers: rawSync.peers || rawSync.devices || [],
    lastSyncAt: rawSync.lastSyncAt || rawSync.lastSync || null,
    phraseSet: rawSync.phraseSet != null ? !!rawSync.phraseSet : !!rawSync.phrase,
    enabled: rawSync.enabled != null ? rawSync.enabled : !!rawSync.phrase };
  if (!sigChanged("sync", [sync, ui.syncRevealed, DEMO])) return;
  const activeInput = host.contains(document.activeElement) &&
      document.activeElement.id
    ? { id: document.activeElement.id, value: document.activeElement.value,
        start: document.activeElement.selectionStart,
        end: document.activeElement.selectionEnd } : null;
  host.innerHTML = "";
  const transport = sync.transport ||
    (sync.peers.length || sync.discovering || sync.pairCode ||
     sync.pairingCode ? "wifi" : "bundle");
  // Pairing steps, honest about transport: phrase first, bundle today,
  // direct same-Wi-Fi only when the core reports peers/transport.
  const steps = el("ol", "steps sync-steps");
  const stepState = [!sync.phraseSet, sync.phraseSet && !sync.peers.length,
                     !!sync.peers.length];
  ["Generate a 24-word phrase", "Enter it on your other device",
   transport === "wifi" ? "Sync on the same Wi-Fi"
     : "Export / import the encrypted bundle"].forEach((label, i) => {
    const li = el("li", stepState[i] ? "on" : "", `${i + 1}. ${label}`);
    if (stepState[i]) li.setAttribute("aria-current", "step");
    steps.appendChild(li);
  });
  host.appendChild(steps);
  const statusText = sync.error ? String(sync.error)
    : sync.discovering ? "Discovering devices on this Wi-Fi…"
    : sync.status && sync.status !== "off"
      ? ({ pairing: "Pairing — waiting for the other device",
           paired: "Paired — same Wi-Fi only",
           discovering: "Discovering devices on this Wi-Fi…",
           idle: "On — same Wi-Fi only",
           syncing: "Syncing on this Wi-Fi…" }[sync.status] || String(sync.status))
    : sync.enabled && transport === "wifi" ? "On — same Wi-Fi only"
    : sync.phraseSet ? "Paired phrase set — bundle export/import only"
    : "Off — no pairing phrase yet";
  const status = el("div", "row");
  const statusVal = el("strong", null, statusText);
  statusVal.setAttribute("role", "status");
  status.append(el("span", null, "Status"), statusVal);
  host.appendChild(status);
  const transportRow = el("div", "row");
  transportRow.append(el("span", null, "Transport"),
    el("span", "pill muted-pill", transport === "wifi"
      ? "Same Wi-Fi (direct)" : "Encrypted bundle file · Wi-Fi not reported yet"));
  host.appendChild(transportRow);
  for (const peer of sync.peers) {
    const row = el("div", "peer-row");
    const tile = el("span", "media-kind");
    tile.setAttribute("aria-hidden", "true");
    tile.appendChild(icon(peer.kind === "phone" || peer.kind === "android"
      ? "smartphone" : "monitor"));
    const grow = el("span", "grow");
    grow.append(el("span", "t", peer.name || "Device"));
    const peerMeta = [peer.kind,
      peer.lastSeenMs ? `last seen ${fmtWhen(peer.lastSeenMs)}` : ""]
      .filter(Boolean).join(" · ");
    if (peerMeta) grow.appendChild(el("span", "u", peerMeta));
    const peerStatus = String(peer.status || "paired");
    row.append(tile, grow, el("span",
      "pill" + (peerStatus === "paired" ? "" : " muted-pill"),
      peerStatus.charAt(0).toUpperCase() + peerStatus.slice(1)));
    host.appendChild(row);
  }
  if (transport === "wifi" && !sync.peers.length && !sync.discovering)
    host.appendChild(el("p", "surface-note",
      "No paired devices reported yet. Start pairing here, or discover " +
      "a device that is already pairing on this Wi-Fi."));
  if (sync.lastSyncAt || sync.lastExportMs) {
    const row = el("div", "row");
    row.append(el("span", null, sync.lastSyncAt ? "Last sync" : "Last bundle export"),
      el("span", "muted", fmtWhen(sync.lastSyncAt || sync.lastExportMs)));
    host.appendChild(row);
  }
  if (sync.phrase) {
    host.appendChild(el("p", "muted small",
      "Pairing phrase — anyone with this phrase can read your sync bundle, " +
      "so treat it like a password."));
    host.appendChild(el("div", "phrase-box",
      ui.syncRevealed ? sync.phrase : "•••• •••• •••• •••• •••• ••••"));
    const reveal = el("button", "text-btn", ui.syncRevealed ? "Hide phrase" : "Show phrase");
    reveal.setAttribute("aria-pressed", String(ui.syncRevealed));
    reveal.onclick = () => { ui.syncRevealed = !ui.syncRevealed; ui.sig.sync = null; renderSync(); };
    host.appendChild(reveal);
    if (ui.syncRevealed) {
      const copy = el("button", "text-btn", "Copy phrase");
      copy.onclick = async () => {
        try { await navigator.clipboard.writeText(sync.phrase);
          showNotice("Pairing phrase copied — treat it like a password."); }
        catch { showNotice("Couldn't copy — select the phrase and copy it manually."); }
      };
      host.appendChild(copy);
    }
  } else if (sync.phraseSet) {
    host.appendChild(el("p", "muted small",
      "Your phrase was shown once when generated and isn't stored in plain text — " +
      "type it below to export or import a bundle. Generate a new one if you've lost it " +
      "(old bundles won't open with the new phrase)."));
  }
  // LAN pairing (core-reported transport): start pairing on this
  // device, join with a code from the other device, or discover
  // devices already pairing on this Wi-Fi. Absent bridge methods get
  // an honest notice via sentOrDemo; the bundle flow below still works.
  const inbox = sync.sentInbox || [];
  if (inbox.length) {
    host.appendChild(el("div", "row",
      undefined));
    const head = host.lastChild;
    head.append(el("span", null, "Sent to this device"),
      el("span", "pill", String(inbox.length)));
    for (const item of inbox) {
      const row = el("div", "peer-row");
      const grow = el("span", "grow");
      grow.append(el("span", "t", item.title || item.url));
      grow.appendChild(el("span", "u",
        (item.from ? item.from + " · " : "") + item.url));
      const open = el("button", "btn primary", "Open");
      open.onclick = () => {
        if (!call("openSentTab", item.id)) navigate(item.url);
      };
      const dismiss = el("button", "btn ghost", "Dismiss");
      dismiss.onclick = () => {
        call("dismissSentTab", item.id);
        state.sync = { ...state.sync,
          sentInbox: inbox.filter((x) => x.id !== item.id) };
        ui.sig.sync = null; renderSync();
      };
      row.append(grow, open, dismiss);
      host.appendChild(row);
    }
  }
  if (sync.sentPending)
    host.appendChild(el("p", "muted small",
      `${sync.sentPending} sent tab(s) waiting for your device on this Wi-Fi.`));
  const pairHead = el("div", "row");
  pairHead.append(el("span", null, "Pair on this Wi-Fi"),
    sync.discovering
      ? (() => { const pill = el("span", "pill muted-pill");
          pill.append(el("span", "spinner-inline"),
            document.createTextNode("Discovering…"));
          pill.setAttribute("role", "status"); return pill; })()
      : el("span", "pill muted-pill",
          transport === "wifi" ? "Same Wi-Fi" : "Not reported yet"));
  host.appendChild(pairHead);
  const pairCode = sync.pairCode || sync.pairingCode || sync.code || "";
  if (pairCode) {
    host.appendChild(el("p", "muted small",
      "Enter this pairing code on your other device. It expires when " +
      "pairing finishes or times out."));
    host.appendChild(el("div", "phrase-box", String(pairCode)));
  }
  const pairActions = el("div", "surface-actions");
  const pairStart = el("button", "btn primary", "Start pairing");
  pairStart.type = "button";
  pairStart.onclick = () => {
    const sent = call("syncPairStart");
    if (!sentOrDemo(sent, "LAN pairing")) return;
    showNotice(DEMO ? "Demo: pairing was not started."
      : "Pairing started — enter the code on your other device.");
  };
  const discover = el("button", "btn", "Discover devices");
  discover.type = "button";
  discover.disabled = !!sync.discovering;
  discover.onclick = () => {
    const sent = call("syncDiscover");
    if (!sentOrDemo(sent, "LAN discovery")) return;
    showNotice(DEMO ? "Demo: no discovery was run."
      : "Looking for Oxide devices on this Wi-Fi…");
  };
  pairActions.append(pairStart, discover);
  host.appendChild(pairActions);
  const joinForm = el("form", "sync-join-form");
  const joinInput = el("input");
  joinInput.type = "text"; joinInput.id = "sync-join-code";
  joinInput.spellcheck = false; joinInput.autocomplete = "off";
  joinInput.autocapitalize = "none";
  joinInput.placeholder = "Pairing code from your other device";
  joinInput.setAttribute("aria-label", "Pairing code from your other device");
  joinInput.value = ui.syncJoinCode || "";
  joinInput.oninput = () => { ui.syncJoinCode = joinInput.value; };
  const joinBtn = el("button", "btn", "Join pairing");
  joinBtn.type = "submit";
  joinForm.append(joinInput, joinBtn);
  joinForm.onsubmit = (e) => {
    e.preventDefault();
    const code = joinInput.value.trim();
    if (!code) {
      showNotice("Type the pairing code shown on your other device first.");
      joinInput.focus(); return;
    }
    const sent = call("syncPairJoin", code);
    if (!sentOrDemo(sent, "LAN pairing")) return;
    ui.syncJoinCode = ""; joinInput.value = "";
    showNotice(DEMO ? "Demo: pairing was not joined."
      : "Joining pairing on this Wi-Fi…");
  };
  host.appendChild(joinForm);

  const actions = el("div", "preset-row");
  const gen = el("button", "btn primary",
    sync.phraseSet ? "Generate new phrase" : "Generate pairing phrase");
  gen.onclick = (e) => {
    // Regenerating orphans old bundles: two-step confirm, like other
    // destructive actions in this UI.
    if (sync.phraseSet && !ui.armed["sync-regen"]) {
      armOrRun("sync-regen", e.currentTarget, "Generate new phrase", () => {});
      showNotice("A new phrase means old bundles won't open. Click again to confirm.");
      return;
    }
    ui.armed["sync-regen"] = false;
    e.currentTarget.textContent = "Generate new phrase";
    const sent = call("syncGenerate");
    if (!sentOrDemo(sent, "LAN sync")) return;
    if (DEMO) {
      state.sync = { phraseSet: true, status: "Demo — not paired",
        phrase: "demo phrase only — generate a real one in the app to pair devices safely today" };
      ui.sig.sync = null; render();
    } else showNotice("Generating pairing phrase — write it down, it's shown once.");
  };
  actions.appendChild(gen);
  host.appendChild(actions);
  // Export/import both need the phrase typed (core encrypts the bundle
  // with it); one shared field, two explicit actions.
  const form = el("form", "inline-form sync-form");
  const input = el("input"); input.type = "text"; input.spellcheck = false;
  input.id = "sync-phrase-input";
  input.autocomplete = "off"; input.autocapitalize = "none";
  input.placeholder = "24-word pairing phrase";
  input.setAttribute("aria-label", "Pairing phrase for bundle export or import");
  input.setAttribute("aria-describedby", "sync-word-count");
  const wordCount = el("span", "muted small sync-word-count", "0 / 24 words");
  wordCount.id = "sync-word-count";
  wordCount.setAttribute("aria-live", "polite");
  const countWords = () => input.value.trim()
    ? input.value.trim().split(/\s+/).length : 0;
  input.oninput = () => {
    const n = countWords();
    wordCount.textContent = `${n} / 24 words` +
      (n === 24 ? " — ready" : "");
    wordCount.classList.toggle("ok", n === 24);
  };
  const exp = el("button", "btn ghost", "Export bundle"); exp.type = "button";
  const imp = el("button", "btn", "Import bundle"); imp.type = "submit";
  const withPhrase = (fn) => {
    const typed = input.value.trim();
    // A typed phrase must be the full 24 words — a truncated paste
    // would silently produce a bundle the other device can't open.
    if (typed && countWords() !== 24) {
      showNotice(`That phrase has ${countWords()} words — it should be 24. ` +
        "Check for a truncated paste.");
      input.focus(); return;
    }
    const phrase = typed || sync.phrase;
    if (!phrase) { showNotice("Type your 24-word pairing phrase first."); input.focus(); return; }
    fn(phrase); input.value = ""; input.oninput();
  };
  exp.onclick = () => withPhrase((phrase) => {
    const sent = call("syncExport", phrase);
    if (!sentOrDemo(sent, "LAN sync")) return;
    showNotice(sent ? "Exporting encrypted sync bundle…"
                    : "Demo: nothing was exported.");
  });
  form.append(input, exp, imp, wordCount);
  form.onsubmit = (e) => {
    e.preventDefault();
    withPhrase((phrase) => {
      const sent = call("syncImport", phrase);
      if (!sentOrDemo(sent, "LAN sync")) return;
      showNotice(sent ? "Importing sync bundle…" : "Demo: nothing was imported.");
    });
  };
  host.appendChild(form);
  host.appendChild(el("p", "muted small",
    "Move the exported bundle file to your other device yourself (USB, local share) " +
    "and import it there with the same phrase. Nothing is uploaded anywhere."));
  if (activeInput) {
    const again = document.getElementById(activeInput.id);
    if (again) {
      again.value = activeInput.value;
      if (again.id === "sync-join-code") ui.syncJoinCode = again.value;
      again.focus({ preventScroll: true });
      try { again.setSelectionRange(activeInput.start, activeInput.end); }
      catch { /* selection unsupported */ }
      if (again.oninput) again.oninput();
    }
  }
}

// ---- keyboard shortcuts (single source for Settings + oxide://shortcuts) ----
// Audit rule: every entry here is implemented in the keydown handler,
// a focused-surface handler (tab strip / palette / omnibox / find /
// menu / split divider), or window.oxideShortcut for shell routing.
// If you add a shortcut, add it here; if you list it here, wire it.
const SHORTCUTS = [
  ["Tabs & windows", [
    ["Ctrl+T", "New tab"],
    ["Ctrl+N", "New tab"],
    ["Ctrl+W", "Close tab"],
    ["Ctrl+Shift+T", "Reopen closed tab"],
    ["Ctrl+Shift+N", "New private window"],
    ["Ctrl+Tab", "Next tab"],
    ["Ctrl+Shift+Tab", "Previous tab"],
    ["Ctrl+PageDown / Ctrl+PageUp", "Next / previous tab"],
    ["Ctrl+1 … Ctrl+8", "Go to tab 1–8"],
    ["Ctrl+9", "Go to last tab"],
    ["Ctrl+Shift+G", "Group this tab"],
    ["Ctrl+\\", "Split view on/off"],
  ]],
  ["Navigation & page", [
    ["Ctrl+L", "Address bar"],
    ["Ctrl+E", "Search (focus address bar)"],
    ["Alt+← / Alt+→", "Back / forward"],
    ["Ctrl+R or F5", "Reload (Stop while loading)"],
    ["Ctrl+F", "Find in page"],
    ["Ctrl+D", "Bookmark this page"],
    ["Ctrl+P", "Print…"],
    ["Ctrl++ / Ctrl+-", "Zoom in / out"],
    ["Ctrl+0", "Reset zoom"],
  ]],
  ["Oxide", [
    ["Ctrl+K", "Command palette"],
    ["Ctrl+H", "History"],
    ["Ctrl+J", "Downloads"],
    ["Ctrl+Shift+O", "Bookmarks"],
    ["Ctrl+Shift+B", "Bookmarks bar on/off"],
    ["Ctrl+Shift+S", "Side panel on/off"],
    ["Ctrl+Shift+M", "Mute / unmute tab"],
    ["Ctrl+Shift+Delete", "Burn browsing data…"],
    ["Ctrl+/", "Keyboard shortcuts (oxide://shortcuts)"],
    ["F6", "Cycle tab strip → address bar → page content"],
    ["Esc", "Close suggestions, palette, menu, popover or panel"],
  ]],
  ["Tab strip (when focused)", [
    ["← → ↑ ↓", "Move between tabs (↑ ↓ in vertical layout)"],
    ["Home / End", "First / last tab"],
    ["Enter or Space", "Activate focused tab"],
    ["Delete", "Close focused tab"],
  ]],
  ["Address bar suggestions", [
    ["↑ ↓", "Choose an open tab to switch to"],
    ["Enter", "Switch to the chosen tab, or go / search"],
    ["Esc", "Dismiss switch-to-tab suggestions"],
  ]],
  ["Command palette", [
    ["↑ ↓", "Move selection"],
    ["PageUp / PageDown", "Move selection by 10"],
    ["Home / End", "First / last result"],
    ["Enter", "Run selected command"],
    ["tab: · cmd: · >", "Filter to tabs / commands (bm: bookmarks, hist: history)"],
  ]],
  ["Find bar, menus & split view", [
    ["Enter / Shift+Enter", "Next / previous find match"],
    ["↑ ↓ Home End", "Move in the menu"],
    ["← → Home End", "Adjust split ratio (divider focused)"],
  ]],
];
function shortcutRow(keys, action) {
  const row = el("div", "shortcut-row");
  const dt = el("span", "shortcut-keys");
  keys.split(" / ").forEach((combo, i) => {
    if (i) dt.appendChild(document.createTextNode(" / "));
    combo.split("+").forEach((key, j) => {
      if (j) dt.appendChild(document.createTextNode("+"));
      dt.appendChild(el("kbd", null, key));
    });
  });
  row.append(dt, el("span", "shortcut-action", action));
  return row;
}
function renderShortcutList(host, query) {
  if (!host) return 0;
  host.innerHTML = "";
  const q = (query || "").trim().toLowerCase();
  let shown = 0;
  for (const [group, items] of SHORTCUTS) {
    const matches = items.filter(([keys, action]) =>
      !q || (keys + " " + action + " " + group).toLowerCase().includes(q));
    if (!matches.length) continue;
    host.appendChild(el("h3", "group-title", group));
    const list = el("div", "shortcut-list");
    for (const [keys, action] of matches) {
      list.appendChild(shortcutRow(keys, action));
      shown++;
    }
    host.appendChild(list);
  }
  if (!shown)
    host.appendChild(emptyState("No shortcuts match",
      "Try “tab”, “zoom” or “palette”.", "command"));
  return shown;
}
function renderShortcuts() {
  const shown = renderShortcutList($("#shortcuts-list"), ui.shortcutsQuery);
  const count = $("#shortcuts-count");
  if (count) count.textContent = shown +
    (shown === 1 ? " shortcut" : " shortcuts");
}
function renderSettingsShortcuts() {
  renderShortcutList($("#settings-shortcut-list"), "");
}

// ---- command palette ----
// Filters: "tab:" open tabs only, "cmd:" / ">" commands only,
// "bm:"/"bookmark:" bookmarks, "hist:"/"history:" history. No prefix
// searches everything (commands, spaces, containers, tabs, bookmarks,
// history) plus a web-search row, as before.
function paletteFilter() {
  const raw = ui.paletteQuery || "";
  const m = raw.match(/^\s*(tabs?|cmds?|commands?|bm|bookmarks?|hist|history):\s?(.*)$/i);
  if (m) {
    const kind = { tab: "tab", tabs: "tab", cmd: "command", cmds: "command",
      command: "command", commands: "command", bm: "bookmark",
      bookmark: "bookmark", bookmarks: "bookmark", hist: "history",
      history: "history" }[m[1].toLowerCase()];
    return { kind, q: m[2].trim() };
  }
  if (/^\s*>/.test(raw))
    return { kind: "command", q: raw.replace(/^\s*>\s?/, "").trim() };
  return { kind: null, q: raw.trim() };
}
function paletteCommands() {
  const cmds = [];
  const act = (id, ic, title, sub, run, kind) =>
    cmds.push({ id, ic, title, sub, run, kind: kind || "command" });
  act("new-tab", "plus", "New tab", "Ctrl+T", () => newTab("standard"));
  act("private", "eye", "New private window", "Ctrl+Shift+N", () => newTab("private"));
  for (const [section, items] of MENU)
    for (const [id, ic, label, kbd] of items) {
      if (["new-tab", "private", "palette"].includes(id)) continue;
      const text = id === "vertical-tabs"
        ? (tabLayout() === "vertical" ? "Tabs on top" : "Vertical tabs") : label;
      act("menu-" + id, ic, text, kbd || section, () => menuAction(id));
    }
  for (const sp of state.spaces || [])
    act("space-" + sp.id, "grid", `Switch to space: ${sp.name}`, "Space",
      () => switchSpace(sp.id));
  for (const c of state.containers || [])
    act("container-" + c.id, "layers", `New tab in ${c.name} container`, "Container",
      () => { openPanel("containers"); });
  for (const t of state.tabs)
    act("tab-" + t.id, t.kind === "private" ? "eye" : "globe",
      t.title || t.url,
      (t.id === state.activeId ? "Current tab · " : "Switch to tab · ") + t.url,
      () => activate(t.id), "tab");
  for (const b of state.bookmarks)
    act("bm-" + b.id, "bookmark", b.title || b.url, "Bookmark · " + hostOf(b.url),
      () => navigate(b.url), "bookmark");
  for (const h of state.history.slice(0, 30))
    act("hist-" + h.id, "history", h.title || h.url, "History · " + hostOf(h.url),
      () => navigate(h.url), "history");
  const { kind, q } = paletteFilter();
  if (q && !kind) act("search", "search", `Search for “${q}”`, "Search privately",
    () => navigate(q), "search");
  return cmds;
}
function filteredPalette() {
  const { kind, q } = paletteFilter();
  let all = paletteCommands();
  if (kind) all = all.filter((c) => c.kind === kind);
  if (!q) return all.slice(0, kind ? 60 : 40);
  const needle = q.toLowerCase();
  const score = (c) => {
    const title = c.title.toLowerCase();
    if (title.startsWith(needle)) return 0;
    if (title.split(/[^a-z0-9]+/).some((w) => w.startsWith(needle))) return 1;
    if (title.includes(needle)) return 2;
    if (c.sub.toLowerCase().includes(needle)) return 3;
    return -1;
  };
  return all.map((c, i) => [score(c), i, c])
    .filter(([sc]) => sc >= 0)
    .sort((a, b) => a[0] - b[0] || a[1] - b[1])
    .slice(0, 40).map(([, , c]) => c);
}
function renderPalette() {
  const host = $("#palette-list");
  const items = filteredPalette();
  ui.paletteSel = Math.max(0, Math.min(ui.paletteSel, items.length - 1));
  host.innerHTML = "";
  const { kind } = paletteFilter();
  const chip = $("#palette-filter");
  if (chip) {
    chip.hidden = !kind;
    chip.textContent = { tab: "Tabs", command: "Commands",
      bookmark: "Bookmarks", history: "History" }[kind] || "";
  }
  if (!items.length) {
    host.appendChild(el("div", "palette-empty",
      kind === "tab" ? "No open tabs match." :
      kind === "command" ? "No matching commands." :
      kind === "bookmark" ? "No bookmarks match." :
      kind === "history" ? "No history matches." :
      "No matches — try tab:, cmd: or > to filter."));
    $("#palette-input").setAttribute("aria-activedescendant", "");
    return;
  }
  items.forEach((c, i) => {
    const b = el("button", "palette-item" + (i === ui.paletteSel ? " sel" : ""));
    b.id = "palette-item-" + i;
    b.tabIndex = -1; // focus stays in the combobox input
    b.setAttribute("role", "option");
    b.setAttribute("aria-selected", String(i === ui.paletteSel));
    const grow = el("span", "grow");
    grow.append(el("span", "t", c.title), el("span", "u", c.sub));
    b.append(icon(c.ic), grow);
    b.onmouseenter = () => { ui.paletteSel = i; renderPalette(); };
    b.onclick = () => runPalette(c);
    host.appendChild(b);
    if (i === ui.paletteSel) b.scrollIntoView({ block: "nearest" });
  });
  $("#palette-input").setAttribute("aria-activedescendant",
    "palette-item-" + ui.paletteSel);
}
function runPalette(cmd) {
  closePalette();
  if (MODE === "palette") { /* content-view palette: action navigates */ }
  cmd.run();
}
function openPalette() {
  if (MODE === "chrome") { openPanel("palette"); return; }
  if (!ui.paletteOpen) rememberFocus("paletteReturn");
  ui.paletteOpen = true; ui.paletteQuery = ""; ui.paletteSel = 0;
  closePopovers();
  $("#palette-backdrop").hidden = false;
  const input = $("#palette-input");
  input.value = "";
  renderPalette();
  input.focus();
}
function closePalette() {
  const wasOpen = ui.paletteOpen;
  ui.paletteOpen = false;
  $("#palette-backdrop").hidden = true;
  if (wasOpen && MODE !== "palette") restoreFocus("paletteReturn");
}
// ---- omnibox switch-to-tab suggestions ----
// Matching open tabs come first (Chrome/Brave "Switch to this tab").
// Arrow keys / hover select, Enter or click activates. A URL-like
// query that matches an open tab's host (or an exact title) preselects
// the switch, so Enter switches instead of opening a duplicate; a
// free-text search query never preselects, so Enter still searches.
function matchingTabs(query) {
  const q = query.trim().toLowerCase();
  if (!q) return [];
  const tokens = q.split(/\s+/);
  const rank = (t) => {
    const host = hostOf(t.url).toLowerCase();
    const title = (t.title || "").toLowerCase();
    if (host && (host === q || host.startsWith(q) ||
        ("www." + host).startsWith(q))) return 0;
    if (title.startsWith(q)) return 1;
    if (title.includes(q)) return 2;
    return 3;
  };
  return state.tabs
    .filter((t) => t.id !== state.activeId)
    .filter((t) => {
      const hay = `${t.title || ""} ${hostOf(t.url)} ${t.url}`.toLowerCase();
      return tokens.every((tok) => hay.includes(tok));
    })
    .sort((a, b) => rank(a) - rank(b) || (b.pinned ? 1 : 0) - (a.pinned ? 1 : 0))
    .slice(0, 5);
}
function closeOmniSuggest() {
  ui.omniItems = []; ui.omniSel = -1;
  const box = $("#omni-suggest");
  if (box) box.hidden = true;
  const omni = $("#omnibox");
  if (omni) {
    omni.setAttribute("aria-expanded", "false");
    omni.setAttribute("aria-activedescendant", "");
  }
  syncChromeHeight();
}
function renderOmniSuggest() {
  const omni = $("#omnibox"), box = $("#omni-suggest");
  if (!omni || !box) return;
  const value = omni.value.trim();
  const t = activeTab();
  const editing = document.activeElement === omni && value &&
    value !== (t && t.url);
  const tabItems = editing ? matchingTabs(value) : [];
  // Local suggestions (history/bookmarks) when enabled; never private,
  // never sent anywhere. Rendered below switch-to-tab items.
  const localItems = editing && state.settings.searchSuggestions &&
    !(t && (t.kind === "private" || t.kind === "tor"))
    ? [...(state.bookmarks || []), ...(state.history || [])]
        .filter((e, i, arr) => e.url && arr.findIndex((x) => x.url === e.url) === i)
        .filter((e) => `${e.title || ""} ${e.url}`.toLowerCase()
          .includes(value.toLowerCase()))
        .slice(0, 5)
        .map((e) => ({ id: "local:" + e.url, title: e.title || e.url,
                       url: e.url, local: true }))
    : [];
  const intent0 = omniboxIntent(value);
  const defaultItem = { id: "default", local: false, isDefault: true,
    title: intent0.kind === "search"
      ? `Search ${searchEngineName()} for "${value}"` : value,
    url: intent0.url };
  const items = [defaultItem, ...tabItems, ...localItems];
  ui.omniItems = items;
  if (!items.length) { closeOmniSuggest(); return; }
  // Preselect only when Enter-as-switch is unambiguous (see above).
  if (ui.omniSel < 0) ui.omniSel = 0; // default action preselected (Chrome)
  ui.omniSel = Math.min(ui.omniSel, items.length - 1);
  box.innerHTML = "";
  box.appendChild(el("div", "omni-suggest-head",
    "Suggestions — local only, nothing sent while you type"));
  items.forEach((tab, i) => {
    const b = el("button", "omni-suggest-item" + (i === ui.omniSel ? " sel" : ""));
    b.type = "button";
    b.id = "omni-suggest-" + i;
    b.tabIndex = -1; // focus stays in the omnibox combobox
    b.setAttribute("role", "option");
    b.setAttribute("aria-selected", String(i === ui.omniSel));
    b.setAttribute("aria-label",
      `Switch to tab: ${tab.title || tab.url}, ${tab.url}`);
    const grow = el("span", "grow");
    grow.append(el("span", "t", tab.title || tab.url),
      el("span", "u", tab.url));
    const pill = el("span", "pill",
      tab.isDefault ? "Enter" : tab.local ? "Open" : "Switch to tab");
    b.append(tabFavicon(tab), grow, pill);
    b.onmouseenter = () => { ui.omniSel = i; renderOmniSuggest(); };
    // mousedown, not click: omnibox blur would close the list first.
    b.onmousedown = (e) => { e.preventDefault(); activateSuggestion(i); };
    box.appendChild(b);
  });
  box.hidden = false;
  omni.setAttribute("aria-expanded", "true");
  omni.setAttribute("aria-activedescendant",
    ui.omniSel >= 0 ? "omni-suggest-" + ui.omniSel : "");
  syncChromeHeight(); // slim chrome view grows to fit the list
}
function searchEngineName() {
  const names = { duckduckgo: "DuckDuckGo", brave: "Brave Search",
    startpage: "Startpage", searxng: "SearXNG", google: "Google",
    bing: "Bing", custom: "your search engine" };
  return names[state.settings.searchEngine] || "DuckDuckGo";
}
function activateSuggestion(i) {
  const tab = ui.omniItems[i == null ? ui.omniSel : i];
  if (!tab) return false;
  const typed = $("#omnibox").value;
  closeOmniSuggest();
  if (tab.isDefault) { navigate(typed); $("#omnibox").blur(); return true; }
  if (tab.local) { navigate(tab.url); $("#omnibox").blur(); return true; }
  activate(tab.id);
  $("#omnibox").blur();
  announce(`Switched to tab: ${tab.title || tab.url}`);
  return true;
}
// Omnibox states: while editing, the leading icon previews the intent
// (search / site / internal page); otherwise it describes the current
// page (https lock, http "Not secure", internal flame, private eye).
// Reload becomes Stop while the active tab is loading.
function renderOmniboxState() {
  const omni = $("#omnibox"), wrap = $("#omnibox-wrap");
  const stateIcon = $("#omni-state"), insecure = $("#omni-insecure");
  if (!omni || !stateIcon) return;
  const t = activeTab();
  const editing = document.activeElement === omni && omni.value.trim()
    && omni.value.trim() !== (t && t.url);
  let name = "search", label = "Search or type a URL", cls = "";
  if (editing) {
    const intent = omniboxIntent(omni.value);
    if (intent.kind === "search") { name = "search"; label = "Search"; }
    else if (intent.kind === "internal") { name = "flame"; label = "Oxide page"; cls = "internal"; }
    else if (intent.kind === "http") { name = "triangle-alert"; label = "Site — not secure (http)"; cls = "insecure"; }
    else { name = "globe"; label = "Go to site"; }
  } else if (t && t.kind === "private" && t.url === "oxide://private") {
    name = "eye"; label = "Private window"; cls = "private";
  } else if (t && /^(oxide|chrome|about):/.test(t.url || "")) {
    name = "flame"; label = "Oxide page"; cls = "internal";
  } else if (t && /^https:\/\//.test(t.url || "")) {
    name = "lock"; label = "Secure connection (https)"; cls = "secure";
  } else if (t && /^http:\/\//.test(t.url || "")) {
    name = "triangle-alert"; label = "Not secure (http)"; cls = "insecure";
  }
  if (ui.omniIcon !== name) {
    ui.omniIcon = name;
    stateIcon.innerHTML = "";
    stateIcon.appendChild(icon(name, "icon-sm"));
  }
  stateIcon.className = "omni-state" + (cls ? " " + cls : "");
  stateIcon.title = label;
  wrap.classList.toggle("insecure", cls === "insecure");
  wrap.classList.toggle("private", !!(t && t.kind === "private"));
  if (insecure) insecure.hidden = cls !== "insecure" || editing;
  const reload = $("#reload-btn");
  if (reload) {
    const loading = !!(t && t.loading);
    if (ui.reloadLoading !== loading) {
      ui.reloadLoading = loading;
      reload.innerHTML = "";
      reload.appendChild(icon(loading ? "x" : "rotate-cw"));
      reload.title = loading ? "Stop loading" : "Reload";
      reload.setAttribute("aria-label", loading ? "Stop loading" : "Reload");
      reload.classList.toggle("loading", loading);
    }
  }
}
// Contextual address-bar icons (Qasim, 2026-12-23): show only when
// needed on this page. Everything hidden here stays reachable from
// the \u22ee menu (Reader / Translate / Share / Vault).
function renderOmniActions() {
  const t = activeTab();
  const web = !!t && /^https?:\/\//.test(t.url || "") && !ui.panel;
  const priv = !!t && t.kind === "private";
  const show = (sel, on) => { const b = $(sel); if (b) b.hidden = !on; };
  show("#shield-btn", web);
  show("#bookmark-star", web && !priv);
  show("#share-btn", web && !priv);
  show('.toolbar [data-act="reader"]', web && !!t.readerAvailable);
  const userLang = String(state.settings.language
    || (state.settings.acceptLanguages || "").split(",")[0] || "en")
    .trim().toLowerCase().split(/[-_]/)[0] || "en";
  const pageLang = String((t && t.pageLang) || "")
    .trim().toLowerCase().split(/[-_]/)[0];
  const provider = state.settings.translateProvider || "google";
  show('.toolbar [data-act="translate"]',
    web && !!pageLang && pageLang !== userLang
    && !(priv && provider === "google"));
  const info = vaultAutofillInfo();
  const ready = !!(state.vault && state.vault.unlocked && info
    && (info.available || info.count > 0));
  show("#vault-autofill-btn",
    web && !priv && (ready
      || (!!t.loginForm && !!(state.vault && state.vault.exists))));
  if (!web) show("#zoom-chip", false);
}
function render() {
  applyTheme(ui.onboardingOpen && ui.obStep === 3 ? ui.obChoices.theme : state.settings.theme);
  $("#demo-badge").hidden = !DEMO;
  const menuFoot = $("#menu-foot");
  if (menuFoot) menuFoot.textContent = DEMO
    ? "Oxide Desktop — demo data, no bridge connected"
    : !bridge && !statePushed
      ? "Oxide Desktop — waiting for bridge…"
      : `Oxide Desktop${state.version ? " " + state.version : ""}`;
  const menuScreenFoot = $("#menu-screen-foot");
  if (menuScreenFoot) menuScreenFoot.textContent =
    menuFoot ? menuFoot.textContent : "Oxide Desktop";
  if (state.notice && state.notice !== ui.lastNotice) showNotice(state.notice);
  applyTabLayout();
  checkDownloadChanges();
  renderTabs(); renderBookmarksBar(); updateZoomChip();
  applyToolbarCustomisation();
  renderHomeCustomize();
  renderTiles();
  renderSidePanel();
  const t = activeTab();
  const isPrivateHome = !!t && t.url === "oxide://private";
  const isHome = !!t && t.url === "oxide://home";
  document.body.classList.toggle("private-mode", !!t && t.kind === "private");
  // Bridge may not be injected on first render: retry until the core
  // actually receives the standard chrome height. The header (tab
  // strip + omnibox toolbar) is the same on Home as everywhere else.
  if (MODE === "chrome" && !ui.chromeHeightSent) syncChromeHeight();
  tick();
  $("#home").hidden = !isHome || !!ui.panel;
  $("#private-home").hidden = !isPrivateHome || !!ui.panel;
  $("#page").hidden = isHome || isPrivateHome || !!ui.panel;
  // home button visibility = showHomeButton AND toolbar customisation
  applyToolbarCustomisation();
  $("#back-btn").disabled = !!(t && t.canBack === false);
  $("#forward-btn").disabled = !!(t && t.canForward === false);
  if (t) {
    const omni = $("#omnibox");
    if (document.activeElement !== omni)
      omni.value = ui.panel ? `oxide://${ui.panel}` : (isHome || isPrivateHome ? "" : t.url);
    renderOmniboxState();
    omni.placeholder = t.kind === "private"
      ? "Search or type a URL — private window" : "Search or type a URL  (Ctrl+L)";
    $("#shield-count").textContent = t.blocked || 0;
    $("#shield-btn").setAttribute("aria-label",
      `Oxide Shield, ${t.blocked || 0} trackers and ads blocked on this tab`);
    $("#page-title").textContent = t.title || "Page";
    $("#page-url").textContent = t.url;
    const star = $("#bookmark-star");
    const bookmarked = isBookmarked(t.url);
    star.classList.toggle("on", bookmarked);
    star.setAttribute("aria-pressed", String(bookmarked));
    star.setAttribute("aria-label",
      bookmarked ? "Remove bookmark" : "Bookmark this page");
    star.title = bookmarked ? "Remove bookmark" : "Bookmark this page";
  }
  renderShield();
  renderPermissionPrompt();
  renderExtInstallPrompt();
  renderMedia();
  renderMediaControls();
  renderPinnedExtensions();
  renderProfiles();
  renderVaultAutofill();
  renderOmniActions();
  renderDefaultBrowser();
  renderDownloadBadge();
  renderDownloadsBubble();
  renderWidgets();
  // Panel (palette is an overlay, also in ?mode=palette content view)
  if (MODE === "palette" && ui.panel === "palette" && !ui.paletteOpen) {
    ui.paletteOpen = true;
    $("#palette-backdrop").hidden = false;
    renderPalette();
  }
  $("#panel").hidden = !ui.panel || ui.panel === "palette" ||
    ui.panel === "sidepanel";
  if (ui.panel && ui.panel !== "sidepanel") {
    $("#panel-title").textContent = PANEL_TITLES[ui.panel];
    for (const name of PANELS) {
      const screen = document.getElementById(`screen-${name}`);
      if (screen) screen.hidden = name !== ui.panel;
    }
    if (ui.panel === "history") renderHistory();
    if (ui.panel === "bookmarks") renderBookmarks();
    if (ui.panel === "downloads") renderDownloads();
    if (ui.panel === "settings") renderSettings();
    if (ui.panel === "import") renderImport();
    if (ui.panel === "extensions") renderExtensions();
    if (ui.panel === "containers") { renderContainers(); renderContainerColors(); }
    if (ui.panel === "spaces") renderSpacesPanel();
    if (ui.panel === "groups") renderGroupsPanel();
    if (ui.panel === "split") renderSplitPanel();
    if (ui.panel === "reader") renderReader();
    if (ui.panel === "translate") renderTranslate();
    if (ui.panel === "vault") renderVault();
    if (ui.panel === "media") renderMedia();
    if (ui.panel === "shortcuts") renderShortcuts();
    if (ui.panel === "reading") renderReadingInto($("#reading-list"));
    if (ui.panel === "notes") renderNotesInto($("#notes-list"));
  }
  renderOnboarding();
}

// ---- state push from core ----
function normalizeState(next) {
  // Tolerate the core's raw /api/state shape if the bridge forwards it
  // unadapted; the documented shape above remains canonical.
  const out = { ...next };
  const modeUrl = (u) => {
    const m = String(u || "").match(/[?&]mode=([a-z]+)/);
    return m ? `oxide://${m[1]}` : u;
  };
  if (Array.isArray(next.tabs))
    out.tabs = next.tabs.map((t) => ({ ...t, url: modeUrl(t.url) }));
  const entry = (e, i) => ({ id: e.id ?? `${e.ts || 0}-${e.url || i}`,
    title: e.title, url: e.url, visitedAt: e.visitedAt ?? e.ts,
    addedAt: e.addedAt ?? e.ts, folder: e.folder || "Bookmarks" });
  if (Array.isArray(next.history)) out.history = next.history.map(entry);
  if (Array.isArray(next.bookmarks)) out.bookmarks = next.bookmarks.map(entry);
  if (Array.isArray(next.downloads))
    out.downloads = next.downloads.map((d) => ({
      id: d.id, filename: d.filename || d.name || "download", url: d.url,
      path: d.path, size: d.size ?? null, received: d.received ?? null,
      percent: d.percent,
      status: { "in-progress": "downloading", canceled: "cancelled",
                interrupted: "failed" }[d.status || d.state] || d.status || d.state || "complete",
      handoff: d.handoff || "oxide", startedAt: d.startedAt ?? d.ts }));
  if (next.onboarded != null && !next.onboarding)
    out.onboarding = { completed: !!next.onboarded };
  if (next.shield && Array.isArray(next.shield.offSites) && !next.shield.siteOverrides)
    out.shield = { ...next.shield,
      siteOverrides: Object.fromEntries(next.shield.offSites.map((h) => [h, false])) };
  return out;
}
window.oxideOnState = (raw) => {
  if (!raw || typeof raw !== "object") return;
  adoptBridge();
  if (!statePushed && DEMO) {
    DEMO = false; state = bridgeState();
    ui.readingList = loadReadingList(); ui.notes = loadNotes();
    ui.sig.side = null; ui.sig.ntp = null;
  }
  statePushed = true;
  const next = normalizeState(raw);
  const merged = { ...state, ...next,
    shield: { ...state.shield, ...(next.shield || {}) },
    settings: { ...state.settings, ...(next.settings || {}) },
    onboarding: { ...state.onboarding, ...(next.onboarding || {}) },
    import: { ...state.import, ...(next.import || {}) },
    vault: { ...state.vault, ...(next.vault || {}) },
    sync: { ...state.sync, ...(next.sync || {}) },
    reader: next.reader !== undefined ? next.reader : state.reader,
    translate: next.translate !== undefined ? next.translate : state.translate };
  for (const key of ["tabs", "history", "bookmarks", "downloads", "groups",
                     "containers", "spaces", "extensions"])
    if (!Array.isArray(merged[key])) merged[key] = state[key];
  if (next.settings && next.settings.shieldLevel)
    merged.shield.level = next.settings.shieldLevel;
  state = merged;
  if (Array.isArray(next.readingList)) {
    ui.readingList = next.readingList; saveReadingList();
    ui.sig.side = null; ui.sig.reading = null;
  }
  if (Array.isArray(next.notes)) {
    ui.notes = next.notes; saveNotes();
    ui.sig.side = null; ui.sig.notes = null;
  }
  if (next.settings && typeof next.settings.homeWallpaper === "string" &&
      next.settings.homeWallpaper !== ui.coreWallpaperSeen) {
    ui.coreWallpaperSeen = next.settings.homeWallpaper;
    const wp = LEGACY_WALLPAPERS[next.settings.homeWallpaper] ||
      next.settings.homeWallpaper;
    if (WALLPAPERS.includes(wp) && wp !== ui.ntp.wallpaper &&
        (wp !== "custom" || loadCustomWallpaper()))
      setWallpaper(wp, false);
  }
  if (next.settings && typeof next.settings.toolbarHidden === "string")
    saveJSON(TOOLBAR_KEY,
      next.settings.toolbarHidden.split(",").map((x) => x.trim()).filter(Boolean));
  if (next.onboarding && next.onboarding.completed === false
      && MODE !== "chrome" && !ui.onboardingOpen && !ui.obAutoOpened) {
    // Once only: the chrome view re-navigating the active tab to
    // oxide://onboarding on every state poll reload-looped the page.
    ui.obAutoOpened = true;
    openOnboarding();
  } else render();
};

// ---- menu actions (popover, menu screen, command palette) ----
function menuAction(act) {
  closePopovers();
  if (act === "new-tab") newTab("standard");
  else if (act === "private") newTab("private");
  else if (act === "group-tab") groupTab();
  else if (act === "ungroup-tab") ungroupTab();
  else if (act === "rename-group") {
    const t = activeTab();
    if (t && t.group && MODE !== "chrome") openGroupEditor(t.group, $("#tabstrip"));
    else openPanel("groups");
  }
  else if (act === "sleep-tab") sleepActiveTab();
  else if (act === "split") toggleSplit();
  else if (act === "split-ratio") {
    if (state.split && MODE !== "chrome") openSplitPopover($("#split-btn"));
    else openPanel("split");
  }
  else if (act === "palette") openPalette();
  else if (act === "reader") {
    const t = activeTab();
    call("openReader");
    openPanel("reader");
  }
  else if (act === "reopen-closed") reopenClosed();
  else if (act === "duplicate-tab") duplicateTab(activeTab());
  else if (act === "find") openFind();
  else if (act === "zoom-in") setZoom(1);
  else if (act === "zoom-out") setZoom(-1);
  else if (act === "zoom-reset") setZoom(0);
  else if (act === "bookmarks-bar") toggleBookmarksBar();
  else if (act === "print") {
    const t = activeTab();
    if (!sentOrDemo(t && call("printPage", t.id), "Print")) return;
    if (DEMO) showNotice("Demo: print isn't available here.");
  }
  else if (act === "vertical-tabs") toggleTabLayout();
  else if (act === "side-panel") toggleSidePanel();
  else if (act === "media-controls") openMediaControls($("#media-controls-btn"));
  else if (act === "profile") openProfilePop($("#profile-btn"));
  else if (act === "add-reading") addToReadingList();
  else if (act === "clip-note") saveNote("", true);
  else if (act === "mute-tab") toggleMuteTab(activeTab());
  else if (act === "copy-link") copyCurrentLink();
  else if (act === "share-qr") { const t = activeTab(); openShare(t && t.url, t && t.title); }
  else if (act === "send-device") { const t = activeTab(); sendToDevice(t && t.url, t && t.title); }
  else if (act === "save-page") {
    const sent = call("savePage");
    if (!sentOrDemo(sent, "Save page")) return;
    showNotice(DEMO ? "Demo: page not saved." : "Saving page to downloads…");
  }
  else if (act === "bookmark-all") {
    let n = 0;
    for (const t of state.tabs)
      if (/^https?:\/\//.test(t.url) && !isBookmarked(t.url)) { addBookmark(t.title, t.url); n++; }
    showNotice(n ? `Bookmarked ${n} tab(s).` : "All tabs already bookmarked.");
  }
  else if (act === "fullscreen") {
    if (document.fullscreenElement) document.exitFullscreen();
    else if (!call("fullscreen") && document.documentElement.requestFullscreen)
      document.documentElement.requestFullscreen().catch(() => {});
  }
  else if (act === "about" || act === "known-limits") openPanel("settings");
  else if (act === "burn") openBurn();
  else if (act === "onboarding") openOnboarding();
  else openPanel(act); // history/bookmarks/downloads/extensions/containers/
                       // spaces/vault/translate/import/settings
}

function reloadOrStop() {
  const t = activeTab(); if (!t) return;
  if (t.loading) {
    // Core has a stop action; if this bridge doesn't expose it, say
    // so instead of silently reloading (the opposite of Stop).
    if (!call("stop", t.id) && !DEMO)
      showNotice("Stop isn't available in this build yet.");
    else if (DEMO) { t.loading = false; render(); }
  } else call("reload", t.id);
}

// ---- wiring ----
$("#new-tab").onclick = () => newTab("standard");
$("#tab-layout-btn").onclick = toggleTabLayout;
$("#downloads-pop-close").onclick = dismissPopovers;
$("#permission-allow").onclick = () => decidePermission("allow");
$("#ext-install-confirm").onclick = () => decideExtInstall(true);
$("#ext-install-cancel").onclick = () => decideExtInstall(false);
$("#permission-block").onclick = () => decidePermission("block");
$("#media-pop-close").onclick = dismissPopovers;
$("#media-pop-open").onclick = () => openPanel("media");
$("#vault-autofill-btn").onclick = runVaultAutofill;
$("#set-vault-autofill-btn").onclick = runVaultAutofill;
$("#default-browser-btn").onclick = makeDefaultBrowser;
window.addEventListener("resize", syncChromeHeight);
$("#downloads-pop-open").onclick = () => openPanel("downloads");
$("#downloads-pop-clear").onclick = () => {
  state.downloads = state.downloads.filter((d) =>
    !["complete", "failed", "cancelled"].includes(d.status));
  call("clearCompletedDownloads"); render(); renderDownloadsBubble(true);
};
$("#downloads-pop").addEventListener("mouseenter",
  () => { ui.dlBubbleAuto = false; clearTimeout(ui.dlBubbleTimer); });
$("#omnibox").addEventListener("keydown", (e) => {
  const omni = e.target;
  if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    if (!ui.omniItems.length) renderOmniSuggest();
    if (!ui.omniItems.length) return;
    e.preventDefault();
    const n = ui.omniItems.length;
    ui.omniSel = e.key === "ArrowDown"
      ? (ui.omniSel + 1) % n
      : (ui.omniSel - 1 + n) % n;
    renderOmniSuggest();
  } else if (e.key === "Enter" && e.altKey) {
    // Chrome: Alt+Enter opens the typed address/search in a new tab.
    e.preventDefault();
    const value = omni.value;
    closeOmniSuggest(); omni.blur();
    newTab("standard");
    setTimeout(() => navigate(value), 60);
  } else if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) {
    // Chrome: Ctrl+Enter adds www. and .com.
    e.preventDefault();
    let v = omni.value.trim().replace(/^https?:\/\//, "");
    if (!v.includes(".")) v = "www." + v + ".com";
    else if (!v.startsWith("www.")) v = "www." + v;
    closeOmniSuggest(); omni.blur();
    navigate("https://" + v);
  } else if (e.key === "Enter") {
    if (ui.omniSel >= 0 && activateSuggestion()) return;
    closeOmniSuggest();
    navigate(omni.value); omni.blur();
  } else if (e.key === "Escape") {
    e.preventDefault(); e.stopPropagation();
    if (ui.omniItems.length && !$("#omni-suggest").hidden) {
      closeOmniSuggest(); // first Esc closes suggestions (Chrome)
    } else {
      // Second Esc restores the current page address and blurs.
      const t = activeTab();
      omni.value = ui.panel ? `oxide://${ui.panel}`
        : (t && t.url !== "oxide://home" ? t.url : "");
      omni.blur();
      renderOmniboxState();
    }
  }
});
$("#omnibox").addEventListener("input", (e) => {
  ui.omniSel = -1; // re-derive preselection for the new query
  // Inline autocomplete (Chrome/Firefox): complete a typed host
  // prefix from local history; the completion stays selected so
  // typing or Backspace replaces it, Enter accepts it.
  const omni = e.target;
  const v = omni.value;
  const t = activeTab();
  if (v && !v.includes(" ") && !v.includes("/") &&
      state.settings.searchSuggestions &&
      !(t && (t.kind === "private" || t.kind === "tor")) &&
      e.inputType !== "deleteContentBackward") {
    const hosts = [...(state.history || []), ...(state.bookmarks || [])]
      .map((x) => hostOf(x.url)).filter(Boolean);
    const match = hosts.find((h) =>
      h.toLowerCase().startsWith(v.toLowerCase()) && h.length > v.length);
    if (match) {
      omni.value = match;
      omni.setSelectionRange(v.length, match.length);
    }
  }
  renderOmniboxState(); renderOmniSuggest();
});
$("#omnibox").addEventListener("focus", (e) => {
  // Chrome/Brave/Firefox: focusing the address bar selects all.
  e.target.select();
  renderOmniboxState(); renderOmniSuggest();
});
$("#omnibox").addEventListener("click", (e) => {
  // First click after focus keeps the full selection (Chrome);
  // a second click places the cursor where clicked.
  if (!ui.omniClicked) {
    ui.omniClicked = true;
    e.target.select();
    setTimeout(() => { ui.omniClicked = false; }, 400);
  }
});
$("#omnibox").addEventListener("blur", () => {
  ui.omniClicked = false;
  closeOmniSuggest(); render();
});
for (const [id, dir] of [["#tabs-scroll-left", -1], ["#tabs-scroll-right", 1]]) {
  const btn = $(id);
  if (btn) btn.onclick = () => {
    const strip = $("#tabstrip");
    strip.scrollBy({ left: dir * Math.max(160, strip.clientWidth * 0.7),
      behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches
        ? "auto" : "smooth" });
  };
}
$("#tabstrip").addEventListener("scroll", updateTabOverflow, { passive: true });
$("#tabstrip").addEventListener("wheel", (e) => {
  const strip = $("#tabstrip");
  if (document.body.classList.contains("tabs-vertical") &&
      MODE !== "chrome") return; // rail scrolls natively
  if (strip.scrollWidth <= strip.clientWidth) return;
  const delta = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY;
  if (delta) { e.preventDefault(); strip.scrollLeft += delta; }
}, { passive: false });
window.addEventListener("resize", updateTabOverflow);
for (const id of ["#home-search", "#private-search"]) {
  $(id).addEventListener("submit", (e) => {
    e.preventDefault();
    navigate(e.target.querySelector("input").value);
  });
}
document.querySelectorAll("[data-act]").forEach((b) => {
  b.onclick = () => {
    const act = b.dataset.act, t = activeTab();
    if (act === "home") goHome();
    else if (act === "private") newTab("private");
    else if (act === "split") toggleSplit();
    else if (act === "downloads") {
      if (MODE === "chrome") openPanel("downloads");
      else if (ui.dlBubbleOpen) dismissPopovers();
      else openDownloadsBubble(false);
    }
    else if (act === "media") openMediaPopover(b);
    else if (act === "extensions") openExtToolbarPop(b);
    else if (act === "media-controls") openMediaControls(b);
    else if (act === "profile") openProfilePop(b);
    else if (act === "sidepanel") toggleSidePanel();
    else if (act === "palette") openPalette();
    else if (act === "reader") menuAction("reader");
    else if (act === "translate") openPanel("translate");
    else if (act === "split-ratio") openSplitPopover(b);
    else if (act === "menu") {
      if (MODE === "chrome") { openPanel("menu"); return; }
      const pop = $("#menu-pop"), show = pop.hidden;
      closePopovers(); pop.hidden = !show;
      b.setAttribute("aria-expanded", String(show));
      if (show) {
        ui.popReturn = b;
        const first = pop.querySelector("button");
        if (first) first.focus();
      }
    }
    else if (act === "window-minimize") call("windowMinimize");
    else if (act === "window-maximize") call("windowMaximizeToggle");
    else if (act === "window-close") call("windowClose");
    else if (act === "reload") reloadOrStop();
    else if (t && ["back", "forward"].includes(act)) call(act, t.id);
  };
});
// Menu buttons are built by renderMenu(); delegate so rebuilds keep working.
document.addEventListener("click", (e) => {
  const b = e.target.closest("[data-menu]");
  if (b) menuAction(b.dataset.menu);
  if (e.target.closest("#side-panel-btn")) ui.sidePanelReturn = $("#side-panel-btn");
});
document.querySelectorAll("[data-open]").forEach((b) =>
  b.onclick = () => openPanel(b.dataset.open));
$("#panel-close").onclick = closePanel;
$("#bookmark-star").onclick = toggleBookmarkCurrent;
{ const sb = $("#share-btn"); if (sb) sb.onclick = () => {
  const t = activeTab(); openShare(t && t.url, t && t.title); }; }
$("#shield-btn").onclick = (e) => {
  if (MODE === "chrome") { openPanel("shield"); return; }
  const pop = $("#shield-pop"), show = pop.hidden;
  closePopovers(); pop.hidden = !show;
  $("#shield-btn").setAttribute("aria-expanded", String(show));
  if (show) {
    ui.popReturn = e.currentTarget;
    const first = pop.querySelector("button, input");
    if (first) first.focus();
  }
};
$("#shield-level").addEventListener("click", (e) => {
  const lvl = e.target.dataset && e.target.dataset.level;
  if (lvl) setShieldLevel(lvl);
});
$("#shield-site-toggle").onchange = (e) => setShieldSite(e.target.checked);
$("#shield-ublock-toggle").onchange = (e) => setUblockDefault(e.target.checked);
$("#shield-settings-btn").onclick = () => openPanel("settings");
$("#shield-screen-level").addEventListener("click", (e) => {
  const lvl = e.target.dataset && e.target.dataset.level;
  if (lvl) setShieldLevel(lvl);
});
$("#shield-screen-toggle").onchange = (e) => setShieldSite(e.target.checked);
$("#shield-screen-ublock").onchange = (e) => setUblockDefault(e.target.checked);
document.addEventListener("click", (e) => {
  if (!e.target.closest("#shield-pop,#shield-btn,#menu-pop,#menu-btn," +
      "#group-pop,#split-pop,#split-ratio-btn,.group-chip," +
      "#downloads-pop,#downloads-btn,#media-pop,#media-btn," +
      "#ext-toolbar-pop,#extensions-btn,.pinned-ext," +
      "#media-controls-pop,#media-controls-btn,#profile-pop,#profile-btn," +
      "#share-pop,#share-btn,#ctx-pop,#tab-pop,#nowplaying-menu")) {
    // Click-away: don't yank focus back from wherever the user clicked.
    ui.popReturn = null; closePopovers();
  }
  // Right side panel is collapsible and closes automatically when
  // the user clicks anywhere outside it (or its toggle).
  if (ui.sidePanelOpen && MODE !== "sidepanel" && MODE !== "chrome" &&
      !e.target.closest("#side-panel,#side-panel-btn")) {
    setSidePanel(false);
  }
});
// Menu popover arrow-key navigation (roving within role=menu).
$("#menu-pop").addEventListener("keydown", (e) => {
  const items = [...$("#menu-pop").querySelectorAll("button")];
  const i = items.indexOf(document.activeElement);
  let j = null;
  if (e.key === "ArrowDown") j = (i + 1) % items.length;
  else if (e.key === "ArrowUp") j = (i - 1 + items.length) % items.length;
  else if (e.key === "Home") j = 0;
  else if (e.key === "End") j = items.length - 1;
  if (j == null) return;
  e.preventDefault(); items[j].focus();
});
// Tab strip: arrows/Home/End move + activate, Delete closes.
$("#tabstrip").addEventListener("keydown", (e) => {
  const tabEl = e.target.closest ? e.target.closest(".tab") : null;
  if (!tabEl) return;
  const tabs = [...$("#tabstrip").querySelectorAll(".tab")];
  const i = tabs.indexOf(tabEl);
  // Resolve by id, not index: collapsed groups hide some visibleTabs().
  const idOf = (elx) => {
    const t = state.tabs.find((x) => String(x.id) === elx.dataset.tabId);
    return t ? t.id : null;
  };
  const focusTab = (j) => {
    const elx = tabs[Math.max(0, Math.min(tabs.length - 1, j))];
    if (!elx || idOf(elx) == null) return;
    activate(idOf(elx));
    const again = $("#tabstrip").querySelector(".tab.active");
    if (again) again.focus();
  };
  if (e.key === "ArrowRight" || e.key === "ArrowDown") {
    e.preventDefault(); focusTab((i + 1) % tabs.length);
  } else if (e.key === "ArrowLeft" || e.key === "ArrowUp") {
    e.preventDefault(); focusTab((i - 1 + tabs.length) % tabs.length);
  }
  else if (e.key === "Home") { e.preventDefault(); focusTab(0); }
  else if (e.key === "End") { e.preventDefault(); focusTab(tabs.length - 1); }
  else if (e.key === "Delete") {
    e.preventDefault();
    const id = idOf(tabEl);
    if (id != null) {
      closeTab(id);
      const again = $("#tabstrip").querySelector(".tab.active");
      if (again) again.focus();
    }
  }
  else if (e.key === "Enter" || e.key === " ") {
    e.preventDefault(); focusTab(i);
  }
});
// Skip links land focus, not just scroll position.
function skipToContent() {
  if (ui.panel && ui.panel !== "palette") { $("#panel-title").focus(); return; }
  const t = activeTab();
  if (t && t.url === "oxide://home") $("#home-search-input").focus();
  else if (t && t.url === "oxide://private") $("#private-search-input").focus();
  else $("#page-title").focus();
}
$("#skip-omnibox").addEventListener("click", (e) => {
  e.preventDefault();
  const o = $("#omnibox"); o.focus(); o.select();
});
$("#skip-content").addEventListener("click", (e) => {
  e.preventDefault(); skipToContent();
});

// Containers / spaces / extensions panels
$("#container-create-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const name = $("#container-name").value.trim();
  if (!name) { showNotice("Give the container a name first."); return; }
  const sent = call("createContainer", name, ui.containerColor);
  if (!sentOrDemo(sent, "Containers")) return;
  state.containers = [...(state.containers || []),
    { id: "container-" + nextLocalId++, name, color: ui.containerColor }];
  $("#container-name").value = "";
  render();
  showNotice(`Container “${name}” created.`);
});
$("#space-create-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const name = $("#space-name").value.trim();
  if (!name) { showNotice("Give the space a name first."); return; }
  $("#space-name").value = "";
  createSpace(name);
});
$("#extensions-search").addEventListener("input", (e) => {
  ui.extensionsQuery = e.target.value; renderExtensions();
});
function setDeveloperMode(on) {
  updateSettings({ developerMode: !!on });
  ui.sig["extensions-status"] = null; ui.sig.extensions = null;
  renderExtensions();
  showNotice(on
    ? "Developer mode on — Load unpacked, Load packed, Pack extension and Update are available."
    : "Developer mode off.");
}
$("#developer-mode").addEventListener("change", (e) =>
  setDeveloperMode(e.target.checked));
function showExtPathForm(mode) {
  ui.extPathMode = mode;
  const form = $("#extension-install-form");
  const input = $("#extension-install-input");
  const submit = $("#extension-install-submit");
  form.hidden = false;
  input.placeholder = mode === "pack"
    ? "/path/to/extension-folder to pack"
    : mode === "packed"
      ? "/path/to/extension.zip or extension.crx"
      : "/path/to/extension-folder (contains manifest.json)";
  submit.textContent = mode === "pack" ? "Pack extension"
    : mode === "packed" ? "Load packed" : "Load unpacked";
  input.focus();
}
$("#ext-load-unpacked").onclick = () => showExtPathForm("unpacked");
$("#ext-load-packed").onclick = () => showExtPathForm("packed");
$("#ext-pack").onclick = () => showExtPathForm("pack");
$("#ext-update").onclick = () => {
  const sent = call("extensionUpdate");
  if (sentOrDemo(sent, "Update extensions"))
    showNotice("Updating extensions — Web Store packages re-download from Google, unpacked reload from folder. Restart to apply.");
};
$("#extension-install-cancel").onclick = () => {
  $("#extension-install-form").hidden = true;
};
$("#ext-open-store").onclick = () =>
  navigate("https://chromewebstore.google.com/category/extensions");
$("#extension-install-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const value = $("#extension-install-input").value.trim();
  if (!value) { showNotice("Enter a path first."); return; }
  if (/chromewebstore\.google\.com/.test(value)) {
    navigate(value); return;
  }
  const mode = ui.extPathMode || "unpacked";
  const sent = mode === "pack"
    ? call("extensionPack", value)
    : call("extensionInstall", value);
  if (!sentOrDemo(sent, "Extensions")) return;
  $("#extension-install-input").value = "";
  $("#extension-install-form").hidden = true;
  if (DEMO) {
    if (mode !== "pack") {
      state.extensions = [...(state.extensions || []),
        { id: "demo-" + Date.now(), name: "Demo extension", version: "0.1",
          description: "Loaded in demo mode — nothing was read from disk.",
          enabled: true, permissions: [], source: "unpacked",
          hostPermissions: [], siteAccess: "all" }];
      ui.sig.extensions = null;
    }
    render();
  } else showNotice(mode === "pack"
    ? "Packing extension…"
    : "Loading extension — it loads on restart.");
});
const profileForm = $("#profile-create-form");
if (profileForm) profileForm.addEventListener("submit", (e) => {
  e.preventDefault();
  const name = $("#profile-name").value.trim();
  if (!name) { showNotice("Give the profile a name first."); return; }
  $("#profile-name").value = "";
  switchProfile(name);
});
document.querySelectorAll("[data-scroll-to]").forEach((b) =>
  b.onclick = () => {
    const card = document.getElementById(b.dataset.scrollTo);
    if (card) card.scrollIntoView({ block: "start" });
  });

// Command palette input
$("#palette-input").addEventListener("input", (e) => {
  ui.paletteQuery = e.target.value; ui.paletteSel = 0; renderPalette();
});
$("#palette-input").addEventListener("keydown", (e) => {
  const items = filteredPalette();
  if (e.key === "ArrowDown") {
    e.preventDefault();
    ui.paletteSel = Math.min(items.length - 1, ui.paletteSel + 1); renderPalette();
  } else if (e.key === "ArrowUp") {
    e.preventDefault();
    ui.paletteSel = Math.max(0, ui.paletteSel - 1); renderPalette();
  } else if (e.key === "Home") {
    e.preventDefault(); ui.paletteSel = 0; renderPalette();
  } else if (e.key === "End") {
    e.preventDefault(); ui.paletteSel = items.length - 1; renderPalette();
  } else if (e.key === "PageDown") {
    e.preventDefault();
    ui.paletteSel = Math.min(items.length - 1, ui.paletteSel + 10); renderPalette();
  } else if (e.key === "PageUp") {
    e.preventDefault();
    ui.paletteSel = Math.max(0, ui.paletteSel - 10); renderPalette();
  } else if (e.key === "Enter") {
    e.preventDefault();
    if (items[ui.paletteSel]) runPalette(items[ui.paletteSel]);
  }
});
$("#palette-backdrop").addEventListener("click", (e) => {
  if (e.target === e.currentTarget) {
    if (MODE === "palette") closePanel(); else closePalette();
  }
});

// History / bookmarks / downloads panels
$("#history-search").addEventListener("input", (e) => { ui.historyQuery = e.target.value; renderHistory(); });
$("#shortcuts-search").addEventListener("input", (e) => { ui.shortcutsQuery = e.target.value; renderShortcuts(); });
$("#history-clear").onclick = (e) =>
  armOrRun("clear-history", e.currentTarget, "Clear all history", clearHistory);
$("#bookmarks-search").addEventListener("input", (e) => { ui.bookmarksQuery = e.target.value; renderBookmarks(); });
$("#bookmark-add-current").onclick = () => {
  const t = activeTab();
  if (t && /^https?:\/\//.test(t.url) && !isBookmarked(t.url)) addBookmark(t.title, t.url);
};
$("#downloads-clear").onclick = () => {
  state.downloads = state.downloads.filter((d) =>
    !["complete", "failed", "cancelled"].includes(d.status));
  call("clearCompletedDownloads"); render();
};
$("#downloads-getrix-toggle").onchange = (e) =>
  updateSettings({ sendDownloadsToGetrix: e.target.checked });

// Settings
document.querySelectorAll(".settings-nav button[data-scroll]").forEach((b) =>
  b.onclick = () => {
    document.querySelectorAll(".settings-nav button[data-scroll]")
      .forEach((x) => x.removeAttribute("aria-current"));
    b.setAttribute("aria-current", "true");
    const card = document.getElementById(b.dataset.scroll);
    if (card) card.scrollIntoView({
      behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches
        ? "auto" : "smooth",
      block: "start" });
  });
// Narrow rail: the search icon expands the rail itself (labels +
// input); the nav never leaves the side. Esc collapses it again.
$("#set-startup").onchange = (e) => updateSettings({ startup: e.target.value });
$("#set-home-button").onchange = (e) => updateSettings({ showHomeButton: e.target.checked });
$("#set-homepage").onchange = (e) => updateSettings({ homepage: e.target.value });
$("#set-theme").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.themeChoice;
  if (v) updateSettings({ theme: v });
});
$("#set-shield-level").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.level;
  if (v) setShieldLevel(v);
});
$("#set-translate-provider").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.provider;
  if (!v) return;
  if (v === "google")
    showNotice("Google Translate is opt-in: page text will be sent to Google. Never in private tabs.");
  updateSettings({ translateProvider: v });
});
$("#set-tab-layout").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.tabLayout;
  if (v) setTabLayout(v);
});
$("#set-ublock-default").onchange = (e) => setUblockDefault(e.target.checked);
$("#set-third-party-cookies").onchange = (e) => updateSettings({ blockThirdPartyCookies: e.target.checked });
$("#set-gpc").onchange = (e) => updateSettings({ globalPrivacyControl: e.target.checked });
$("#set-clear-on-exit").onchange = (e) => updateSettings({ clearOnExit: e.target.checked });
$("#set-download-dir").onchange = (e) => updateSettings({ downloadDir: e.target.value });
$("#set-ask-download").onchange = (e) => updateSettings({ askDownloadLocation: e.target.checked });
$("#set-getrix").onchange = (e) => updateSettings({ sendDownloadsToGetrix: e.target.checked });
// Phase 8: generic binding for every [data-set] control.
document.querySelectorAll("[data-set]").forEach((n) => {
  n.onchange = () => {
    const key = n.dataset.set;
    const value = n.type === "checkbox" ? n.checked
      : n.dataset.num ? Number(n.value) : n.value;
    if (key === "searchEngine") { updateSettings({ searchEngine: value }); return; }
    if (n.dataset.identitySwitch) {
      updateSettings({ [key]: value, identityPreset: "custom" });
      showNotice("Identity Shield: Custom. Applies on page reload.");
      return;
    }
    updateSettings({ [key]: value });
    if (key === "showBookmarksBar" && !!value !== ui.bookmarksBar) toggleBookmarksBar();
  };
});
// Identity Shield presets (Android parity): Balanced / Maximum set
// every switch at once; location choice is never changed by a preset.
const IDENTITY_PRESETS = {
  balanced: { fingerprintProtection: true, fpCanvas: true, fpWebgl: true,
    fpAudio: true, fpFonts: true, fpHardware: true, fpTimezoneUtc: false,
    fpDeviceModel: true, fpScreen: true, fpLanguage: false, fpBattery: true,
    fpHideExtensions: true, fpNavigator: true, fpMediaDevices: false,
    fpSpeechVoices: false, blockMotionSensors: false },
  maximum: { fingerprintProtection: true, fpCanvas: true, fpWebgl: true,
    fpAudio: true, fpFonts: true, fpHardware: true, fpTimezoneUtc: true,
    fpDeviceModel: true, fpScreen: true, fpLanguage: true, fpBattery: true,
    fpHideExtensions: true, fpNavigator: true, fpMediaDevices: true,
    fpSpeechVoices: true, blockMotionSensors: true },
};
const identityPresetSeg = $("#set-identity-preset");
if (identityPresetSeg) identityPresetSeg.addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.identityPreset;
  if (!v) return;
  if (v === "custom") { updateSettings({ identityPreset: "custom" }); return; }
  updateSettings({ identityPreset: v, ...IDENTITY_PRESETS[v] });
  showNotice(`Identity Shield: ${v === "maximum" ? "Maximum" : "Balanced"}. Applies on page reload.`);
});
const mockCity = $("#set-mock-city");
if (mockCity) mockCity.onchange = () => {
  if (mockCity.value === "custom") return;
  const [lat, lng] = mockCity.value.split(",").map(Number);
  updateSettings({ mockLatitude: lat, mockLongitude: lng, locationMode: "fake" });
  showNotice("Fake location set. Applies on page reload.");
};
const identitySelfTest = $("#identity-self-test");
if (identitySelfTest) identitySelfTest.onclick = () => {
  call("newTab", "standard");
  setTimeout(() => navigate(`http://127.0.0.1:${location.port}/identity-test`), 60);
};
const settingsSearch = $("#settings-search");
if (settingsSearch) {
  settingsSearch.oninput = () => {
    const q = settingsSearch.value.trim().toLowerCase();
    let visible = 0;
    document.querySelectorAll(".settings-main .card").forEach((card) => {
      const cardMatch = !q || card.textContent.toLowerCase().includes(q);
      card.hidden = !cardMatch;
      if (cardMatch) visible++;
      // Chrome-style: when searching, show only matching rows.
      card.querySelectorAll(".row").forEach((row) => {
        row.hidden = !!q && cardMatch &&
          !row.textContent.toLowerCase().includes(q) &&
          !(card.querySelector("h3") &&
            card.querySelector("h3").textContent.toLowerCase().includes(q));
      });
      const navBtn = document.querySelector(
        `.settings-nav button[data-scroll="${card.id}"]`);
      if (navBtn) navBtn.hidden = card.hidden;
    });
    const none = $("#settings-no-results");
    if (none) none.hidden = visible !== 0;
  };
  settingsSearch.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      e.stopPropagation();
      settingsSearch.value = "";
      settingsSearch.dispatchEvent(new Event("input"));
      settingsSearch.blur();
    }
  });
}
const exportBtn = $("#set-export-bookmarks");
if (exportBtn) exportBtn.onclick = () => {
  const escHtml = (x) => String(x).replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;");
  const items = (state.bookmarks || []).map((b) =>
    `    <DT><A HREF="${escHtml(b.url)}">${escHtml(b.title || b.url)}</A>`).join("\n");
  const html = `<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<TITLE>Bookmarks</TITLE>\n<H1>Oxide Bookmarks</H1>\n<DL><p>\n${items}\n</DL><p>\n`;
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([html], { type: "text/html" }));
  a.download = "oxide-bookmarks.html"; a.click();
  URL.revokeObjectURL(a.href);
  showNotice("Bookmarks exported locally.");
};
$("#set-clear-history").onclick = (e) =>
  armOrRun("set-clear-history", e.currentTarget, "Clear history", clearHistory);
$("#set-replay-onboarding").onclick = openOnboarding;
const replay2 = $("#set-replay-onboarding-2");
if (replay2) replay2.onclick = openOnboarding;
const reset2 = $("#set-reset-2");
if (reset2) reset2.onclick = (e) => $("#set-reset").click();
$("#set-reset").onclick = (e) => armOrRun("reset-settings", e.currentTarget, "Reset", () => {
  state.settings = { ...DEFAULT_SETTINGS };
  state.shield.level = DEFAULT_SETTINGS.shieldLevel;
  state.shield.ublockDefault = DEFAULT_SETTINGS.ublockDefault;
  try {
    for (const k of [TAB_LAYOUT_KEY, TOOLBAR_KEY, NTP_KEY, SIDE_PANEL_KEY, CUSTOM_WALLPAPER_KEY])
      localStorage.removeItem(k);
  } catch { /* ignore */ }
  ui.ntp = loadNtp();
  ui.sig.ntp = null; ui.sig.toolbarCustomise = null; ui.sig.tabs = null;
  call("resetSettings"); render();
});

// Side panel, reading list, notes, Home shortcuts
document.querySelectorAll("[data-side-section]").forEach((b) =>
  b.onclick = () => setSidePanel(true, b.dataset.sideSection));
$("#side-panel-close").onclick = () => {
  if (MODE === "sidepanel") closePanel();
  else { setSidePanel(false); restoreFocus("sidePanelReturn"); }
};
$("#side-reading-add").onclick = () => addToReadingList();
$("#reading-add-current").onclick = () => addToReadingList();
$("#side-note-save").onclick = () => {
  if (saveNote($("#side-note-text").value, false))
    $("#side-note-text").value = "";
};
$("#side-note-clip").onclick = () => {
  if (saveNote($("#side-note-text").value, true))
    $("#side-note-text").value = "";
};
$("#notes-save").onclick = () => {
  if (saveNote($("#notes-text").value, false)) $("#notes-text").value = "";
};
$("#notes-clip").onclick = () => {
  if (saveNote($("#notes-text").value, true)) $("#notes-text").value = "";
};
$("#shortcut-add-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const name = $("#shortcut-add-name").value.trim();
  const url = $("#shortcut-add-url").value.trim();
  if (!url) { showNotice("Enter an address for the shortcut."); return; }
  const done = ui.editingShortcutUrl
    ? editShortcut(ui.editingShortcutUrl, name, url)
    : pinShortcut(name, url);
  if (done) {
    ui.editingShortcutUrl = null;
    e.target.querySelector('[type="submit"]').textContent = "Pin shortcut";
    $("#shortcut-add-name").value = "";
    $("#shortcut-add-url").value = "";
    e.target.hidden = true;
  }
});
$("#shortcut-add-cancel").onclick = () => {
  ui.editingShortcutUrl = null;
  $("#shortcut-add-form").hidden = true;
};
// Customize Home popover + wallpaper upload (Home + Settings pickers)
(() => {
  const btn = $("#home-customize-btn"), pop = $("#home-customize");
  const widgetsBtn = $("#home-widgets-btn");
  if (!btn || !pop) return;
  const setOpen = (open) => {
    pop.hidden = !open;
    btn.setAttribute("aria-expanded", String(open));
    if (widgetsBtn) widgetsBtn.setAttribute("aria-expanded", String(open));
    if (open) renderHomeCustomize();
  };
  btn.onclick = () => setOpen(pop.hidden);
  if (widgetsBtn) widgetsBtn.onclick = () => setOpen(pop.hidden);
  $("#home-customize-close").onclick = () => { setOpen(false); btn.focus(); };
  document.addEventListener("click", (e) => {
    if (!pop.hidden && !pop.contains(e.target) && !btn.contains(e.target) &&
        !(widgetsBtn && widgetsBtn.contains(e.target)))
      setOpen(false);
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && !pop.hidden) { setOpen(false); btn.focus(); }
  });
  const file = $("#wallpaper-file");
  if (file) file.onchange = () => {
    handleWallpaperFile(file.files && file.files[0]);
    file.value = "";
  };
})();

// Home: dock Shield, search tools, Weather/Focus/Now Playing
// controls. All functional; where a capability does not exist yet
// the UI says so instead of faking it.
{ const n = $("#home-shield-btn"); if (n) n.onclick = () => openPanel("shield"); }
{ const n = $("#weather-pill"); if (n) n.onclick = () => {
    const c = $("#home-customize");
    if (c) { c.hidden = false; renderHomeCustomize(); }
  }; }
{ const n = $("#weather-add-location"); if (n) n.onclick = () => {
    const c = $("#home-customize");
    if (c) {
      c.hidden = false; renderHomeCustomize();
      const input = $("#weather-location-input");
      if (input) input.focus();
    }
  }; }
{ const n = $("#weather-location-input"); if (n) {
    n.value = ui.ntp.weatherLocation || "";
    n.addEventListener("change", () => {
      ui.ntp.weatherLocation = n.value.trim();
      saveNtp(); renderWeather();
      showNotice(ui.ntp.weatherLocation
        ? "Weather location label saved on this device."
        : "Weather location label cleared.");
    });
  } }
{ const n = $("#home-search-mic"); if (n) n.onclick = () => {
    const Rec = window.SpeechRecognition || window.webkitSpeechRecognition;
    if (!Rec) {
      showNotice("Voice search isn't available in this build yet.");
      return;
    }
    const rec = new Rec();
    rec.lang = state.settings.language || "en";
    rec.onresult = (e) => {
      const text = e.results[0][0].transcript;
      $("#home-search-input").value = text;
      navigate(text);
    };
    rec.onerror = () => showNotice("Voice search didn't catch that.");
    rec.start();
    showNotice("Listening…");
  }; }
{ const n = $("#home-search-scan"); if (n) n.onclick = () =>
    showNotice("QR scanning isn't available on desktop yet — paste the link into search instead."); }
{ const n = $("#focus-resume"); if (n) n.onclick = () => {
    if (!ui.focus) ui.focus = loadFocus();
    if (ui.focus.runningSince) {
      ui.focus.focusedSec = focusElapsed();
      ui.focus.runningSince = null;
    } else {
      ui.focus.runningSince = Date.now();
    }
    saveFocus(); renderFocus();
  }; }
{ const form = $("#focus-add-form"), input = $("#focus-add-input");
  const openAdd = () => { form.hidden = false; input.focus(); };
  const btn = $("#focus-newtask"); if (btn) btn.onclick = openAdd;
  if (form) form.addEventListener("submit", (e) => {
    e.preventDefault();
    const text = input.value.trim();
    if (!text) return;
    if (!ui.focus) ui.focus = loadFocus();
    ui.focus.tasks.push({ text, done: false });
    saveFocus();
    input.value = ""; form.hidden = true;
    ui.sig["focus-tasks"] = null; renderFocus();
  });
}
function npControl(action) {
  const ms = state.mediaSession;
  if (!ms || !ms.title) return;
  const sent = call("mediaControl", ms.tabId, action, "");
  if (!sentOrDemo(sent, "Media controls")) return;
  if (action === "play" || action === "pause") {
    ms.playing = action === "play"; renderNowPlaying();
  }
}
{ const n = $("#np-play"); if (n) n.onclick = () => {
    const playing = !!(state.mediaSession && state.mediaSession.playing);
    npControl(playing ? "pause" : "play");
  }; }
{ const n = $("#np-prev"); if (n) n.onclick = () => npControl("prev"); }
{ const n = $("#np-next"); if (n) n.onclick = () => npControl("next"); }
{ const n = $("#np-shuffle"); if (n) n.onclick = () => npControl("shuffle"); }
{ const n = $("#np-heart"); if (n) n.onclick = () => {
    const title = state.mediaSession && state.mediaSession.title;
    if (!title) return;
    const liked = loadJSON("oxide.likedTracks.v1", {}) || {};
    if (liked[title]) delete liked[title]; else liked[title] = true;
    saveJSON("oxide.likedTracks.v1", liked);
    renderNowPlaying();
  }; }
{ const n = $("#nowplaying-menu"); if (n) n.onclick = () => openMediaControls(n); }
{ const seek = $("#np-seek");
  if (seek) {
    seek.addEventListener("pointerdown", () => { ui.npSeeking = true; });
    seek.addEventListener("input", () => {
      ui.npSeeking = true;
      $("#np-pos").textContent = fmtTime(Number(seek.value));
    });
    seek.addEventListener("change", () => {
      const ms = state.mediaSession;
      ui.npSeeking = false;
      if (ms && ms.title) {
        const sent = call("mediaControl", ms.tabId, "seek", seek.value);
        if (sentOrDemo(sent, "Media controls")) ms.position = Number(seek.value);
      }
      renderNowPlaying();
    });
  }
  const openTab = () => {
    const ms = state.mediaSession;
    if (ms && ms.tabId) activate(ms.tabId);
  };
  for (const id of ["#np-title", "#np-thumb"]) {
    const n = $(id);
    if (n) { n.style.cursor = "pointer"; n.onclick = openTab; }
  } }
$("#toolbar-reset").onclick = () => {
  saveJSON(TOOLBAR_KEY, [...TOOLBAR_DEFAULT_HIDDEN]);
  state.settings.toolbarHidden = TOOLBAR_DEFAULT_HIDDEN.join(",");
  call("updateSettings", { toolbarHidden: state.settings.toolbarHidden });
  ui.sig.toolbarCustomise = null;
  applyToolbarCustomisation();
  renderSettings();
  showNotice("Toolbar reset — extra buttons are in the menu.");
};
$("#ntp-reset").onclick = () => {
  ui.ntp = { pinned: DEFAULT_PINS.map((x) => ({ ...x })), hiddenTop: [],
    wallpaper: "ember", widgets: defaultHomeWidgets() };
  saveNtp();
  setWallpaper("ember");
  ui.sig.ntp = null;
  render();
  showNotice("Home reset — shortcuts, wallpaper and widgets.");
};

// Import wizard
$("#import-next-1").onclick = () => { ui.importStep = 2; renderImport(); };
$("#import-back-2").onclick = () => { ui.importStep = 1; renderImport(); };
$("#import-start").onclick = startImport;
$("#import-done").onclick = closePanel;
$("#import-cancel-running").onclick = () => {
  clearInterval(ui.importTimer);
  call("cancelImport");
  state.import = { ...state.import, status: "idle", progress: 0, message: "" };
  closePanel();
};
document.querySelector("[data-import-cancel]").onclick = closePanel;

// Onboarding
$("#ob-next").onclick = () => {
  if (ui.obStep < 6) { ui.obStep++; render(); $("#ob-next").focus(); }
  else finishOnboarding(false);
};
$("#ob-back").onclick = () => {
  if (ui.obStep > 1) { ui.obStep--; render(); $("#ob-next").focus(); }
};
$("#onboarding-skip").onclick = () => finishOnboarding(true);
document.querySelectorAll("[data-ob-shield]").forEach((b) =>
  b.onclick = () => { ui.obChoices.shieldLevel = b.dataset.obShield; renderOnboarding(); });
$("#ob-theme").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.obTheme;
  if (v) { ui.obChoices.theme = v; render(); }
});
$("#ob-search").onchange = (e) => { ui.obChoices.searchEngine = e.target.value; };
$("#ob-import").onchange = (e) => { ui.obChoices.importAfter = e.target.checked; };
$("#ob-ublock").onchange = (e) => { ui.obChoices.ublock = e.target.checked; };
$("#ob-sync").onchange = (e) => { ui.obChoices.sync = e.target.checked; };
$("#ob-profile").oninput = (e) => { ui.obChoices.profileName = e.target.value; };
$("#ob-translate").addEventListener("click", (e) => {
  const v = e.target.dataset && e.target.dataset.obTranslate;
  if (v) { ui.obChoices.translateProvider = v; renderOnboarding(); }
});
$("#ob-default").onclick = () => makeDefaultBrowser();

$("#find-input").addEventListener("input", () => doFind(true));
$("#find-input").addEventListener("keydown", (e) => {
  if (e.key === "Enter") { e.preventDefault(); doFind(!e.shiftKey); }
  if (e.key === "Escape") { e.preventDefault(); closeFind(); }
});
$("#find-next").onclick = () => doFind(true);
$("#find-prev").onclick = () => doFind(false);
$("#find-close").onclick = () => closeFind();
$("#zoom-chip").onclick = () => setZoom(0);
$("#burn-cancel").onclick = () => { $("#burn-pop").hidden = true; };
$("#burn-confirm").onclick = () => doBurn();
document.addEventListener("click", (e) => {
  const pop = $("#tab-pop");
  if (pop && !pop.hidden && !pop.contains(e.target)) pop.hidden = true;
});
// Shell-routed shortcuts (web page had focus; CEF keyboard handler in
// oxide-app dispatches here so Ctrl+F etc. work everywhere).
window.oxideShortcut = (name, arg) => {
  if (name === "find") openFind();
  else if (name === "reopen-closed") reopenClosed();
  else if (name === "bookmarks-bar") toggleBookmarksBar();
  else if (name === "palette") openPalette();
  else if (name === "history") openPanel("history");
  else if (name === "downloads") openPanel("downloads");
  else if (name === "zoom-in") setZoom(1);
  else if (name === "zoom-out") setZoom(-1);
  else if (name === "zoom-reset") setZoom(0);
  else if (name === "burn") openBurn();
  else if (name === "print") menuAction("print");
  else if (name === "reload") reloadOrStop();
  else if (name === "back" || name === "forward") {
    const t = activeTab(); if (t) call(name, t.id);
  }
  else if (name === "bookmarks") openPanel("bookmarks");
  else if (name === "shortcuts") openPanel("shortcuts");
  else if (name === "side-panel") toggleSidePanel();
  else if (name === "mute-tab") toggleMuteTab(activeTab());
  else if (name === "qr") openShare(arg);
  else if (name === "translate") openPanel("translate");
  else if (name === "translate-selection") openPanel("translate");
  else if (name === "add-reading") addToReadingList();
  else if (name === "reading") openPanel("reading");
  else if (name === "notes") openPanel("notes");
  else if (name === "vertical-tabs") toggleTabLayout();
  else if (name === "next-tab" || name === "prev-tab") {
    const vis = visibleTabs();
    if (!vis.length) return;
    const i = vis.findIndex((t) => t.id === state.activeId);
    const j = (i + (name === "next-tab" ? 1 : -1) + vis.length) % vis.length;
    if (vis[j]) activate(vis[j].id);
  }
};
// Keyboard shortcuts. In the product these arrive in the CEF chrome
// view; in a plain browser demo the host may intercept Ctrl+T/W first.
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") {
    if (!$("#onboarding").hidden) return; // modal: Skip / Get started only
    if (!$("#permission-banner").hidden &&
        $("#permission-banner").contains(document.activeElement))
      decidePermission("block");
    else if (ui.findOpen) closeFind();
    else if (!$("#tab-pop").hidden || !$("#burn-pop").hidden) {
      $("#tab-pop").hidden = true; $("#burn-pop").hidden = true;
    }
    else if (ui.paletteOpen) {
      if (MODE === "palette") closePanel(); else closePalette();
    }
    else if (!$("#menu-pop").hidden || !$("#shield-pop").hidden ||
             !$("#group-pop").hidden || !$("#split-pop").hidden ||
             !$("#downloads-pop").hidden || !$("#media-pop").hidden)
      dismissPopovers();
    else if (ui.sidePanelOpen && MODE !== "sidepanel") {
      setSidePanel(false); restoreFocus("sidePanelReturn");
    }
    else if (ui.panel) closePanel();
    return;
  }
  // Focus traps for modal surfaces; panel traps only while focus is
  // inside it (chrome stays reachable, matching the split CEF views).
  if (e.key === "Tab" && !e.ctrlKey && !e.metaKey) {
    if (!$("#onboarding").hidden) { trapTab(e, $("#onboarding")); return; }
    if (ui.paletteOpen && MODE !== "palette") {
      trapTab(e, $("#palette-backdrop")); return;
    }
    if (ui.panel && $("#panel").contains(document.activeElement)) {
      trapTab(e, $("#panel")); return;
    }
  }
  // F6 cycles regions: tab strip -> address bar -> page content.
  if (e.key === "F6") {
    e.preventDefault();
    const a = document.activeElement;
    if (a && a.closest && a.closest("#tabstrip")) {
      const o = $("#omnibox"); o.focus(); o.select();
    } else if (a === $("#omnibox") || (a && a.closest && a.closest(".toolbar")))
      skipToContent();
    else {
      const tab = $("#tabstrip .tab.active") || $("#tabstrip .tab");
      if (tab) tab.focus(); else skipToContent();
    }
    return;
  }
  const editable = e.target && (e.target.isContentEditable ||
    ["INPUT", "TEXTAREA", "SELECT"].includes(e.target.tagName));
  if (ui.onboardingOpen || state.onboarding.completed === false) {
    if (e.key !== "Escape" && e.key !== "Tab") return;
  }
  if (e.altKey && !e.ctrlKey && !e.metaKey && !editable &&
      (e.key === "ArrowLeft" || e.key === "ArrowRight")) {
    e.preventDefault();
    const t = activeTab();
    if (t) call(e.key === "ArrowLeft" ? "back" : "forward", t.id);
    return;
  }
  if (e.key === "F5" && !e.ctrlKey && !e.metaKey && !e.altKey) {
    e.preventDefault(); reloadOrStop(); return;
  }
  if (!(e.ctrlKey || e.metaKey) || e.altKey) return;
  const key = e.key.toLowerCase();
  if (ui.onboardingOpen || state.onboarding.completed === false) return;
  if (key === "t" && e.shiftKey) { e.preventDefault(); reopenClosed(); }
  else if (key === "t" && !e.shiftKey) { e.preventDefault(); newTab("standard"); }
  else if (key === "f" && !e.shiftKey) { e.preventDefault(); openFind(); }
  else if ((key === "=" || key === "+") && !e.shiftKey || key === "+") { e.preventDefault(); setZoom(1); }
  else if (key === "-" && !e.shiftKey) { e.preventDefault(); setZoom(-1); }
  else if (key === "0" && !e.shiftKey) { e.preventDefault(); setZoom(0); }
  else if (key === "b" && e.shiftKey) { e.preventDefault(); toggleBookmarksBar(); }
  else if (key === "delete" && e.shiftKey) { e.preventDefault(); openBurn(); }
  else if (key === "p" && !e.shiftKey) { e.preventDefault(); menuAction("print"); }
  else if (key === "w" && !e.shiftKey) { e.preventDefault(); const t = activeTab(); if (t) closeTab(t.id); }
  else if (key === "l" && !e.shiftKey) {
    e.preventDefault(); const o = $("#omnibox"); o.focus(); o.select();
  }
  else if (key === "n" && e.shiftKey) { e.preventDefault(); newTab("private"); }
  else if (key === "r" && !e.shiftKey) { e.preventDefault(); reloadOrStop(); }
  else if (key === "n" && !e.shiftKey) { e.preventDefault(); newTab("standard"); }
  else if (key === "e" && !e.shiftKey && !editable) {
    e.preventDefault(); const o = $("#omnibox"); o.focus(); o.select();
  }
  else if (key === "o" && e.shiftKey) { e.preventDefault(); openPanel("bookmarks"); }
  else if (key === "s" && e.shiftKey) { e.preventDefault(); toggleSidePanel(); }
  else if (key === "m" && e.shiftKey) { e.preventDefault(); toggleMuteTab(activeTab()); }
  else if (key === "h" && !e.shiftKey) { e.preventDefault(); openPanel("history"); }
  else if (key === "j" && !e.shiftKey) { e.preventDefault(); openPanel("downloads"); }
  else if (key === "g" && e.shiftKey) { e.preventDefault(); groupTab(); }
  else if (key === "\\") { e.preventDefault(); toggleSplit(); }
  else if (key === "d" && !e.shiftKey) { e.preventDefault(); toggleBookmarkCurrent(); }
  else if (key === "k" && !e.shiftKey) {
    e.preventDefault();
    if (ui.paletteOpen && MODE !== "palette") closePalette(); else openPalette();
  }
  else if (key === "/" && !e.shiftKey) {
    e.preventDefault(); openPanel("shortcuts");
  }
  else if (e.key === "Tab" || e.key === "PageDown" || e.key === "PageUp") {
    e.preventDefault();
    const vis = visibleTabs();
    if (!vis.length) return;
    const i = vis.findIndex((t) => t.id === state.activeId);
    const dir = e.key === "PageUp" || (e.key === "Tab" && e.shiftKey) ? -1 : 1;
    const j = (i + dir + vis.length) % vis.length;
    if (vis[j]) activate(vis[j].id);
  }
  else if (/^[1-9]$/.test(key) && !e.shiftKey) {
    const vis = visibleTabs();
    const t = key === "9" ? vis[vis.length - 1] : vis[+key - 1];
    if (t) { e.preventDefault(); activate(t.id); }
  }
});
window.matchMedia("(prefers-color-scheme: light)")
  .addEventListener("change", () => { if (state.settings.theme === "system") render(); });

// Home: clock, greeting, shortcut tiles (core-cached favicons as
// data: URIs — Home itself makes no network requests).
function tick() {
  const clockEl = $("#clock");
  if (!clockEl) return;
  const d = new Date();
  clockEl.textContent = String(d.getHours()).padStart(2, "0") + ":" +
    String(d.getMinutes()).padStart(2, "0");
  const h = d.getHours();
  const greet = h < 5 ? "Good night" : h < 12 ? "Good morning"
    : h < 18 ? "Good afternoon" : "Good evening";
  const name = state.settings.profileName &&
    state.settings.profileName !== "Default"
    ? state.settings.profileName : "";
  $("#greeting").textContent = name ? `${greet}, ${name}` : greet;
  const tagline = h < 5 || h >= 18 ? "The hills are quiet tonight."
    : h < 12 ? "The hills are waking up." : "The hills are bright today.";
  $("#home-date").textContent = d.toLocaleDateString([],
    { weekday: "long", day: "numeric", month: "long" }) + " — " + tagline;
}
tick(); setInterval(tick, 15000);
setInterval(() => { if (ui.focus && ui.focus.runningSince) renderFocus(); }, 1000);
// Home tiles (pinned shortcuts + Top Sites) render in renderTiles().
renderMenu();
render();
if (MODE === "palette") openPalette();
if (MODE === "share") openShare("https://example.com/oxide", "Example");

// Frameless window drag (Windows RDP proof: -webkit-app-region alone
// does not move the CEF Alloy window). Dragging empty tab-strip space
// moves the real window via the bridge; interactive elements excluded.
(() => {
  const row = document.querySelector(".tabstrip-row");
  if (!row) return;
  let last = null;
  row.addEventListener("mousedown", (e) => {
    if (e.button !== 0) return;
    if (e.target.closest("button,input,.tab,nav,a,select,textarea")) return;
    last = { x: e.screenX, y: e.screenY };
    e.preventDefault();
  });
  window.addEventListener("mousemove", (e) => {
    if (!last) return;
    const dx = e.screenX - last.x, dy = e.screenY - last.y;
    if (!dx && !dy) return;
    last = { x: e.screenX, y: e.screenY };
    if (window.oxide && window.oxide.windowMoveBy) window.oxide.windowMoveBy(dx, dy);
  });
  window.addEventListener("mouseup", () => { last = null; });
})();
