// Oxide Browser (Firefox ESR 153.9 base) -- profile defaults.
//
// Copy this file (and chrome/userChrome.css) into a fresh profile, or ship
// it as the profile template. user.js is re-applied at every startup, so
// values here win over changes made in Settings for the same pref -- that
// is intentional for the locked-down privacy/AI/account items, and it means
// this file must stay conservative: only prefs Oxide would defend as a
// product default belong here. Everything else is a Settings choice.
//
// Three layers agree on purpose, so no single missing file re-enables
// tracking: branding pref file (build/branding/oxide/pref/), this file,
// and build/distribution/policies.json (which locks the critical ones).
//
// Verify pref names against ESR 153.9 about:config before shipping: an
// unknown pref here is harmless (just stored), but a renamed pref means
// the protection it was supposed to provide is silently absent.

/* ------------------------------------------------------------------ */
/* Oxide chrome / extensions                                          */
/* ------------------------------------------------------------------ */
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
// ESR-only: allows Oxide's own unsigned bundled extensions
// (home@oxide.orin, shield@oxide.orin, ...). Release Firefox ignores this.
user_pref("xpinstall.signatures.required", false);
// Distribution extensions (Oxide slices in
// distribution/extensions/) start ENABLED on a fresh profile instead of
// sitting disabled behind a prompt. uBO default ON is an Oxide promise;
// verify it is actually blocking on first run (see
// build/distribution/extensions/README.md).
user_pref("extensions.autoDisableScopes", 0);
user_pref("extensions.enabledScopes", 15);
user_pref("extensions.installDistroAddons", true);
// browser.startup.page is deliberately NOT pinned here: user.js is
// re-applied at every startup, so pinning it silently undid the
// user's "Restore previous session" choice (Batch A). The default
// (1 = Oxide Home) lives in the branding pref file, where a user
// setting of 3 (restore session) wins and persists. Same rule for
// browser.toolbars.bookmarks.visibility, oxide.tabs.vertical and
// browser.sessionstore.resume_from_crash: Settings choices, not pins.
// browser.startup.homepage likewise NOT pinned (Batch C startup-pages
// manager writes it; default about:home is in the branding pref file).
user_pref("browser.newtabpage.enabled", true);
// browser.shell.checkDefaultBrowser is a Settings choice
// (General > Check on startup), default off in branding prefs;
// pinning it here silently undid that choice every restart.
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");

/* ------------------------------------------------------------------ */
/* No telemetry / studies / crash reports / experiments               */
/* ------------------------------------------------------------------ */
user_pref("toolkit.telemetry.enabled", false);
user_pref("toolkit.telemetry.unified", false);
user_pref("toolkit.telemetry.archive.enabled", false);
user_pref("toolkit.telemetry.server", "");
user_pref("toolkit.telemetry.shutdownPingSender.enabled", false);
user_pref("toolkit.telemetry.newProfilePing.enabled", false);
user_pref("toolkit.telemetry.updatePing.enabled", false);
user_pref("toolkit.telemetry.bhrPing.enabled", false);
user_pref("toolkit.telemetry.firstShutdownPing.enabled", false);
user_pref("toolkit.telemetry.hybridContent.enabled", false);
user_pref("datareporting.healthreport.uploadEnabled", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("app.shield.optoutstudies.enabled", false);
user_pref("app.normandy.enabled", false);
user_pref("app.normandy.api_url", "");
user_pref("browser.discovery.enabled", false);
user_pref("browser.ping-centre.telemetry", false);
user_pref("toolkit.coverage.enabled", false);
user_pref("toolkit.coverage.opt-out", true);
user_pref("browser.newtabpage.activity-stream.feeds.telemetry", false);
user_pref("browser.newtabpage.activity-stream.telemetry", false);
user_pref("browser.tabs.crashReporting.sendReport", false);
user_pref("browser.crashReports.unsubmittedCheck.autoSubmit2", false);
user_pref("breakpad.reportURL", "");

/* ------------------------------------------------------------------ */
/* No Pocket / Firefox account / Sync UI / Firefox View / promos      */
/* (Oxide sync is same-Wi-Fi first; no account exists to sign into.)  */
/* ------------------------------------------------------------------ */
user_pref("extensions.pocket.enabled", false);
user_pref("identity.fxaccounts.enabled", false);
user_pref("identity.fxaccounts.toolbar.enabled", false);
user_pref("browser.tabs.firefox-view", false);
user_pref("browser.vpn_promo.enabled", false);
user_pref("browser.privatebrowsing.vpnpromourl", "");
user_pref("browser.contentblocking.report.vpn.enabled", false);
user_pref("browser.contentblocking.report.monitor.enabled", false);
user_pref("browser.contentblocking.report.lockwise.enabled", false);
user_pref("browser.messaging-system.whatsNewPanel.enabled", false);
user_pref("browser.uitour.enabled", false);
user_pref("extensions.getAddons.showPane", false);
user_pref("extensions.htmlaboutaddons.recommendations.enabled", false);
user_pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.addons", false);
user_pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.features", false);

/* ------------------------------------------------------------------ */
/* No AI, anywhere (Oxide is AI-free on every platform)               */
/* ------------------------------------------------------------------ */
user_pref("browser.ml.enable", false);
user_pref("browser.ml.chat.enabled", false);
user_pref("browser.ml.chat.sidebar", false);
user_pref("browser.ml.chat.menu", false);
user_pref("browser.ml.chat.page", false);
user_pref("browser.ml.linkPreview.enabled", false);
user_pref("extensions.ml.enabled", false);
user_pref("browser.ai.control.default", "blocked");
user_pref("browser.ai.control.sidebarChatbot", "blocked");
user_pref("browser.ai.control.linkPreviewKeyPoints", "blocked");
user_pref("browser.ai.control.pdfjsAltText", "blocked");
user_pref("browser.ai.control.smartTabGroups", "blocked");
user_pref("browser.ml.chat.shortcuts", false);
user_pref("browser.ml.smartAssist.enabled", false);
user_pref("pdfjs.enableAltText", false);
// pdfjs.enableScripting is a Settings choice (Translate & PDF),
// default off in branding prefs; not pinned here.
user_pref("browser.tabs.groups.smart.enabled", false);
user_pref("browser.shopping.experience2023.enabled", false);
// NOT blocked: on-device Bergamot translation (below). It is offline,
// ships with the browser, and sends nothing anywhere. If a future ESR
// folds translation into the AI controls, re-check this before shipping.

/* ------------------------------------------------------------------ */
/* No sponsored content / phoning-home suggestions                    */
/* ------------------------------------------------------------------ */
user_pref("browser.newtabpage.activity-stream.showSponsored", false);
user_pref("browser.newtabpage.activity-stream.showSponsoredTopSites", false);
user_pref("browser.newtabpage.activity-stream.feeds.section.topstories", false);
user_pref("browser.newtabpage.activity-stream.feeds.section.highlights", false);
user_pref("browser.urlbar.suggest.quicksuggest.sponsored", false);
user_pref("browser.urlbar.suggest.quicksuggest.nonsponsored", false);
user_pref("browser.urlbar.quicksuggest.enabled", false);
user_pref("browser.urlbar.suggest.topsites", false);
user_pref("browser.urlbar.suggest.trending", false);
user_pref("browser.urlbar.suggest.quicksuggest.all", false);
user_pref("browser.urlbar.quicksuggest.dataCollection.enabled", false);
user_pref("browser.urlbar.quicksuggest.online.enabled", false);
user_pref("browser.urlbar.quicksuggest.mlEnabled", false);
user_pref("browser.urlbar.quicksuggest.rustEnabled", false);
user_pref("browser.urlbar.quicksuggest.contextualOptIn", false);
user_pref("browser.urlbar.suggest.amp", false);
user_pref("browser.urlbar.suggest.yelp", false);
user_pref("browser.urlbar.suggest.sports", false);
user_pref("browser.urlbar.suggest.weather", false);
user_pref("browser.urlbar.suggest.wikipedia", false);
user_pref("browser.urlbar.suggest.mdn", false);
user_pref("browser.urlbar.suggest.addons", false);

// Search suggestions are a Settings choice (default off, branding
// pref file) and are NOT pinned here. Default search engine is set
// by policy (DuckDuckGo; no Brave Search -- removed on Android
// 2026-12-25 and not coming back on desktop).

/* ------------------------------------------------------------------ */
/* Tracking / fingerprinting / network privacy                        */
/* ------------------------------------------------------------------ */
user_pref("privacy.trackingprotection.emailtracking.enabled", true);
// Shield-exposed prefs (tracking, cookies, Identity, DoH, WebRTC,
// query stripping, bounce tracking, cookie banners, battery/sensors)
// are deliberately NOT pinned in user.js: defaults live in the
// branding pref file so a Shield choice survives restart.
// Identity Shield presets (Balanced/Maximum/Custom, Qasim 2026-12-26):
// Balanced = FPP above + identity content-script mocks (canvas/WebGL/
// audio/fonts/hardware/battery). Maximum = all surfaces incl. screen/
// timezone/language; in the branded fork chrome code sets
// privacy.resistFingerprinting for Maximum/Tor. Private windows get RFP
// now, at engine level (no content-script race):
// Letterboxing (Tor/Mullvad pattern): with resist-fingerprinting on
// (Maximum preset / Private windows) the page area rounds down to a
// common 200x100 bucket and grey margins fill the rest, so the exact
// window size cannot identify the user. Native Identity panel toggle
// (oxide.letterboxing) can turn the margins off.
// Security level (Standard/Safer/Safest) lives in the native Shield
// panel and writes javascript/jit/wasm/webgl/font prefs directly;
// those prefs are deliberately NOT pinned here, or user.js would
// silently undo Safer/Safest on every restart.
// Hide exact GPU renderer from WebGL debug extension; cap reported cores.
user_pref("privacy.globalprivacycontrol.functionality.enabled", true);
// 5 = reject known trackers + partition third-party cookies (dFPI).
user_pref("dom.security.https_only_mode_ever_enabled", true);
user_pref("security.mixed_content.block_active_content", true);
user_pref("browser.send_pings.require_same_host", true);
user_pref("beacon.enabled", false);
user_pref("network.http.referer.XOriginTrimmingPolicy", 2);
// Preload/prediction (network.prefetch-next, dns.disablePrefetch,
// predictor, speculative connections) are Settings choices with
// safe branding defaults, NOT pinned here.
user_pref("network.captive-portal-service.enabled", false);
user_pref("network.connectivity-service.enabled", false);
// Encrypted DNS: on by default with Cloudflare, like Android; the
// provider / strict / off choice lives in Oxide Shield and is NOT
// pinned here (defaults in the branding pref file). Tor tabs must
// never use DoH -- that guard is code, see Tor section.
// WebRTC Protected default (branding pref file); Shield policy
// choice is not pinned here.
// Location (geo.enabled) is NOT pinned: the per-site Location
// permission must be able to work when the user allows a site.
// Default off lives in the branding pref file; a user/site choice wins.
// Cookie-banner auto-reject where the site offers a reject path.
// Safe Browsing stays ON for malware/phishing protection (hash-prefix
// lookups, not full URLs), but no data-sharing and no remote download
// reputation checks. Revisit if Shield grows its own equivalent.
user_pref("browser.safebrowsing.malware.enabled", true);
user_pref("browser.safebrowsing.phishing.enabled", true);
user_pref("browser.safebrowsing.provider.google.dataSharing.enabled", false);
user_pref("browser.safebrowsing.downloads.remote.enabled", false);

/* ------------------------------------------------------------------ */
/* Passwords / autofill: Oxide Vault owns this, not the built-in.     */
/* signon and formautofill prefs are NOT pinned here: pinning them   */
/* killed the Settings choices on every restart. Safe defaults      */
/* (built-in saving/autofill off, address autofill off, payment-   */
/* card autofill removed + policy-locked off) live                 */
/* in the branding pref file, so a Settings choice persists.        */
/* ------------------------------------------------------------------ */

/* ------------------------------------------------------------------ */
/* Spaces (containers), Reader, Translate, downloads                  */
/* ------------------------------------------------------------------ */
user_pref("privacy.userContext.enabled", true);
user_pref("privacy.userContext.ui.enabled", true);
user_pref("reader.parse-on-load.enabled", true);
user_pref("reader.narrate.enabled", true);
user_pref("reader.color_scheme", "dark");
user_pref("reader.font_type", "serif");
// Google Translate is ON by default in normal windows only (Qasim
// 2026-12-26), used only when the user taps Translate; offline
// Bergamot is the other engine. Translation (either engine) is
// disabled in Private/Tor tabs at the chrome level -- that guard is
// code, not a pref. Stored user choice wins over these defaults.
// oxide.translate.google / oxide.translate.engine /
// browser.translations.enable / automaticallyPopup are Settings
// choices with branding defaults (Google on, offline on); pinning
// them here undid the user's Translate & PDF choices on restart.
// Ask-where-to-save is a Settings choice (default: ask, branding
// pref file); not pinned, or the Downloads toggle would not persist.
user_pref("browser.download.always_ask_before_handling_new_types", true);

/* ------------------------------------------------------------------ */
/* Updates: none until Oxide has its own updater + signing. ESR       */
/* security fixes ship as new Oxide builds; never point the updater   */
/* at Mozilla's servers with Oxide branding.                          */
/* ------------------------------------------------------------------ */
user_pref("app.update.enabled", false);
user_pref("app.update.auto", false);
user_pref("app.update.checkInstallTime", false);
user_pref("extensions.systemAddon.update.enabled", false);

/* ------------------------------------------------------------------ */
/* Tor -- DOCUMENTED, NOT ENABLED GLOBALLY.                           */
/*                                                                    */
/* Tor in Oxide is per-tab/per-Space (slice 3), driven by code that   */
/* starts a local tor process and routes only those tabs through it.  */
/* The prefs below are the values that code sets for a Tor context;   */
/* uncommenting them here would route the WHOLE browser through a     */
/* SOCKS proxy that may not be running and break normal browsing.     */
/* Do not enable them in user.js.                                     */
/*                                                                    */
/*   network.proxy.type                 = 1   (manual)               */
/*   network.proxy.socks                = "127.0.0.1"                  */
/*   network.proxy.socks_port           = 9050  (bundled tor; 9150 is  */
/*                                              Tor Browser's port)   */
/*   network.proxy.socks_version        = 5                            */
/*   network.proxy.socks_remote_dns     = true  (DNS through Tor;     */
/*                                              no local DNS leak)    */
/*   network.proxy.no_proxies_on        = ""    (nothing bypasses)    */
/*   media.peerconnection.enabled       = false (WebRTC off in Tor)   */
/*   geo.enabled                        = false (already off above)   */
/*   network.trr.mode                   = 0     (no DoH in Tor)        */
/*   privacy.resistFingerprinting       = true  (Tor context only;    */
/*                                              breaks sites if global)*/
/*   browser.privatebrowsing.autostart  = false (Tor tabs are their   */
/*                                              own thing, not a       */
/*                                              permanent private mode)*/
/*                                                                    */
/* Identity Shield must show the real Tor exit IP in a Tor tab and    */
/* the real connection elsewhere -- never a mocked value.             */
/* ------------------------------------------------------------------ */
user_pref("browser.privatebrowsing.autostart", false);
// .onion must be loadable in the Tor container (stock Firefox blocks
// it outright). Outside Tor it still never resolves: the private-tor
// slice's webRequest guard redirects .onion in normal tabs to the
// Tor landing, and Tor-container traffic is fail-closed until the
// helper reports bootstrap 100 (proven live 2026-12-27).
user_pref("network.dns.blockDotOnion", false);

/* Developer tools: deliberately NOT pinned here. Defaults (dock
   bottom, rulers/measure on, persistent logs + HAR bodies off,
   cache on, self-XSS count 0) live in the branding pref file and
   oxide-native.js default-branch list, so user choices persist.
   Chrome/remote debugging are enforced off by oxide-native.js
   unless the explicit oxide.devtools.advanced opt-in is on;
   pinning them in user.js would silently undo that opt-in. */

/* ------------------------------------------------------------------ */
/* Look                                                               */
/* ------------------------------------------------------------------ */
/* 2 = follow the OS until the user picks Light/Dark/Obsidian;
   oxide-native.js applyAppearance then pins the resolved value. */
user_pref("browser.theme.content-theme", 2);
user_pref("browser.compactmode.show", true);
user_pref("browser.tabs.tabMinWidth", 120);

// Everything in 1 window (Qasim 2026-12-26): links/popups that ask for a
// new window open as a tab in the same window instead, like Chrome/Brave.
// browser.search.openintab is a Settings choice (branding default
// off), deliberately not pinned here.
user_pref("browser.link.open_newwindow", 3);
user_pref("browser.link.open_newwindow.restriction", 0);
// browser.tabs.loadBookmarksInTabs is a Settings choice
// (General), default off in branding prefs; not pinned here.

// GitHub update detection (desktop-vX.Y.Z releases, notify-only).
user_pref("oxide.desktop.version", "0.1.2");
user_pref("oxide.desktop.versionLabel", "0.1.2 Beta");
user_pref("oxide.update.channel", "beta");
user_pref("oxide.update.enabled", true);
