// Oxide branding default preferences.
//
// This file is compiled into the browser as the branding pref file
// (browser/branding/oxide/pref/firefox-branding.js). Values here are
// DEFAULTS: a user's own settings, profile/user.js, and
// distribution/policies.json can still override most of them. The three
// layers intentionally agree, so telemetry/AI/account features stay off
// even if one layer is missing from a given package.
//
// Syntax note: branding pref files use pref(), not user_pref().

pref("browser.startup.homepage", "about:home");
// Default startup = Oxide Home. A DEFAULT, not a pin: choosing
// "Restore previous session" in Settings (browser.startup.page = 3)
// overrides it and persists across restarts.
pref("browser.startup.page", 1);
pref("browser.startup.homepage_override.mstone", "ignore");
pref("browser.aboutwelcome.enabled", false);
pref("startup.homepage_welcome_url", "");
pref("startup.homepage_welcome_url.additional", "");
pref("startup.homepage_override_url", "");
pref("browser.shell.checkDefaultBrowser", false);

// Support / release notes point at Oxide, never at Mozilla support.
pref("app.support.baseURL", "https://github.com/orindevs/Oxide-Private-Browser/issues");
pref("app.releaseNotesURL", "https://github.com/orindevs/Oxide-Private-Browser/releases");
pref("app.releaseNotesURL.aboutDialog", "https://github.com/orindevs/Oxide-Private-Browser/releases");
pref("app.update.url.details", "https://github.com/orindevs/Oxide-Private-Browser/releases");
pref("app.update.url.manual", "https://github.com/orindevs/Oxide-Private-Browser/releases");
// No Oxide update server yet: the updater is disabled at build time
// (--disable-updater in the mozconfigs) and by policy. Until an Oxide
// updater exists, ESR security fixes ship as new Oxide builds that users
// install manually -- say so in release notes, never silently.
pref("app.update.enabled", false);
pref("app.update.auto", false);
pref("app.update.checkInstallTime", false);
pref("extensions.update.enabled", true);
pref("extensions.systemAddon.update.enabled", false);

// No telemetry, studies, crash submission, or remote experiments.
pref("toolkit.telemetry.enabled", false);
pref("toolkit.telemetry.unified", false);
pref("toolkit.telemetry.archive.enabled", false);
pref("toolkit.telemetry.server", "");
pref("toolkit.telemetry.shutdownPingSender.enabled", false);
pref("toolkit.telemetry.newProfilePing.enabled", false);
pref("toolkit.telemetry.updatePing.enabled", false);
pref("toolkit.telemetry.bhrPing.enabled", false);
pref("toolkit.telemetry.firstShutdownPing.enabled", false);
pref("datareporting.healthreport.uploadEnabled", false);
pref("datareporting.policy.dataSubmissionEnabled", false);
pref("datareporting.policy.dataSubmissionPolicyAcceptedVersion", 2);
pref("app.shield.optoutstudies.enabled", false);
pref("app.normandy.enabled", false);
pref("app.normandy.api_url", "");
pref("browser.discovery.enabled", false);
pref("browser.ping-centre.telemetry", false);
pref("toolkit.coverage.enabled", false);
pref("toolkit.coverage.opt-out", true);
pref("browser.newtabpage.activity-stream.feeds.telemetry", false);
pref("browser.newtabpage.activity-stream.telemetry", false);
pref("breakpad.reportURL", "");
pref("browser.tabs.crashReporting.sendReport", false);
pref("browser.crashReports.unsubmittedCheck.autoSubmit2", false);

// No Pocket, no Firefox account/Sync UI, no Firefox View, no Mozilla promos.
pref("extensions.pocket.enabled", false);
pref("identity.fxaccounts.enabled", false);
pref("identity.fxaccounts.toolbar.enabled", false);
pref("browser.tabs.firefox-view", false);
pref("browser.firefox-view.feature-tour", "");
pref("browser.vpn_promo.enabled", false);
pref("browser.privatebrowsing.vpnpromourl", "");
pref("browser.contentblocking.report.vpn.enabled", false);
pref("browser.contentblocking.report.monitor.enabled", false);
pref("browser.contentblocking.report.lockwise.enabled", false);
pref("browser.aboutConfig.showWarning", false);

// No AI features anywhere (Oxide is AI-free on every platform).
pref("browser.ml.enable", false);
pref("browser.ml.chat.enabled", false);
pref("browser.ml.chat.sidebar", false);
pref("browser.ml.chat.menu", false);
pref("browser.ml.chat.page", false);
pref("browser.ml.linkPreview.enabled", false);
pref("extensions.ml.enabled", false);
pref("browser.ai.control.default", "blocked");
pref("browser.ai.control.sidebarChatbot", "blocked");
pref("browser.ai.control.linkPreviewKeyPoints", "blocked");
pref("browser.ai.control.pdfjsAltText", "blocked");
pref("browser.ai.control.smartTabGroups", "blocked");
pref("browser.ml.chat.shortcuts", false);
pref("browser.ml.smartAssist.enabled", false);
pref("pdfjs.enableAltText", false);
pref("pdfjs.enableScripting", false); // PDFs do not run code by default
pref("browser.tabs.groups.smart.enabled", false);
pref("browser.shopping.experience2023.enabled", false);
// Offline Bergamot translation is NOT AI chat and stays available
// (see profile/user.js); do not add browser.ai.control.translations here
// without checking it does not kill on-device translation in ESR 153.9.
// Google Translate default ON in normal windows only, explicit tap
// only, never Private/Tor (chrome guard in oxide-native.js).
pref("oxide.translate.google", true);
pref("oxide.translate.engine", "google");
pref("browser.translations.enable", true);
pref("browser.translations.automaticallyPopup", true);

// No sponsored content or search suggestions phoning home.
pref("browser.newtabpage.activity-stream.showSponsored", false);
pref("browser.newtabpage.activity-stream.showSponsoredTopSites", false);
pref("browser.newtabpage.activity-stream.feeds.section.topstories", false);
pref("browser.newtabpage.activity-stream.feeds.section.highlights", false);
pref("browser.urlbar.suggest.quicksuggest.sponsored", false);
pref("browser.urlbar.suggest.quicksuggest.nonsponsored", false);
pref("browser.urlbar.quicksuggest.enabled", false);
pref("browser.urlbar.suggest.topsites", false);
pref("browser.search.suggest.enabled", false);
pref("browser.urlbar.suggest.searches", false);
pref("browser.urlbar.suggest.trending", false);
pref("browser.urlbar.suggest.quicksuggest.all", false);
pref("browser.urlbar.quicksuggest.dataCollection.enabled", false);
pref("browser.urlbar.quicksuggest.online.enabled", false);
pref("browser.urlbar.quicksuggest.mlEnabled", false);
pref("browser.urlbar.quicksuggest.rustEnabled", false);
pref("browser.urlbar.quicksuggest.contextualOptIn", false);
pref("browser.urlbar.suggest.amp", false);
pref("browser.urlbar.suggest.yelp", false);
pref("browser.urlbar.suggest.sports", false);
pref("browser.urlbar.suggest.weather", false);
pref("browser.urlbar.suggest.wikipedia", false);
pref("browser.urlbar.suggest.mdn", false);
pref("browser.urlbar.suggest.addons", false);

pref("extensions.getAddons.showPane", false);
pref("extensions.htmlaboutaddons.recommendations.enabled", false);
pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.addons", false);
pref("browser.newtabpage.activity-stream.asrouter.userprefs.cfr.features", false);
pref("browser.messaging-system.whatsNewPanel.enabled", false);
pref("browser.uitour.enabled", false);

// Privacy defaults (full set, with rationale, in profile/user.js).
pref("privacy.trackingprotection.enabled", true);
pref("privacy.trackingprotection.socialtracking.enabled", true);
pref("privacy.trackingprotection.cryptomining.enabled", true);
pref("privacy.trackingprotection.fingerprinting.enabled", true);
pref("privacy.trackingprotection.emailtracking.enabled", true);
pref("privacy.globalprivacycontrol.enabled", true);
pref("privacy.globalprivacycontrol.functionality.enabled", true);
pref("network.cookie.cookieBehavior", 5);
pref("network.cookie.cookieBehavior.pbmode", 5);
pref("dom.security.https_only_mode", true);
// Hardening defaults also present in profile/user.js, duplicated
// here so an existing profile (no template copy) still gets them.
pref("dom.security.https_only_mode_ever_enabled", true);
pref("security.mixed_content.block_active_content", true);
pref("beacon.enabled", false);
pref("network.http.referer.XOriginTrimmingPolicy", 2);
pref("network.captive-portal-service.enabled", false);
pref("network.connectivity-service.enabled", false);
pref("browser.safebrowsing.malware.enabled", true);
pref("browser.safebrowsing.phishing.enabled", true);
pref("browser.safebrowsing.provider.google.dataSharing.enabled", false);
pref("browser.safebrowsing.downloads.remote.enabled", false);
// .onion must resolve only inside the Tor container; the slice
// guard blocks it elsewhere (never clearnet DNS for onion names
// is enforced by proxyDNS + the webRequest guard).
pref("network.dns.blockDotOnion", false);
// Shield parity defaults (2026-12-26): these are DEFAULTS only —
// every one is a user choice in Oxide Shield / Identity Shield and
// a user-set value wins. They must not be pinned in profile/user.js.
pref("privacy.fingerprintingProtection", true);
pref("privacy.resistFingerprinting.pbmode", true);
pref("privacy.resistFingerprinting.letterboxing", true);
pref("webgl.enable-debug-renderer-info", false);
pref("dom.maxHardwareConcurrency", 4);
pref("browser.send_pings", false);
pref("privacy.query_stripping.enabled", true);
pref("privacy.query_stripping.enabled.pbmode", true);
pref("privacy.bounceTrackingProtection.mode", 1);
pref("cookiebanners.service.mode", 1);
pref("cookiebanners.service.mode.privateBrowsing", 1);
pref("dom.battery.enabled", false);
pref("device.sensors.enabled", false);
// Encrypted DNS on by default, Cloudflare, like Android; provider
// and strict mode are Shield choices. Never used for Tor tabs.
pref("network.trr.mode", 2);
pref("network.trr.uri", "https://mozilla.cloudflare-dns.com/dns-query");
// WebRTC Protected by default: default-route address only, no host
// candidates (Shield WebRTC IP protection can change this).
pref("media.peerconnection.ice.default_address_only", true);
pref("media.peerconnection.ice.no_host", true);
pref("media.peerconnection.ice.proxy_only", false);
pref("privacy.userContext.enabled", true);
pref("privacy.userContext.ui.enabled", true);

// Everything in 1 window (Qasim 2026-12-26): links/popups that ask for a
// new window open as a tab in the same window instead, like Chrome/Brave;
// bookmarks/search stay in the current tab.
pref("browser.link.open_newwindow", 3);
pref("browser.link.open_newwindow.restriction", 0);
pref("browser.tabs.loadBookmarksInTabs", false);
pref("browser.search.openintab", false);

// Settings-choice defaults (NOT locks/pins): user.js and policies
// deliberately do not pin these, so a Settings choice persists.
// Built-in password saving/autofill off (Oxide Vault owns passwords),
// address autofill off, payment-card autofill removed entirely
// (privacy: Oxide never saves/fills cards; policy locks it off),
// location off until a site is allowed,
// preload/prediction off, ask where to save downloads.
pref("signon.rememberSignons", false);
pref("signon.autofillForms", false);
pref("extensions.formautofill.creditCards.enabled", false);
pref("extensions.formautofill.addresses.enabled", false);
pref("geo.enabled", false);
pref("network.prefetch-next", false);
pref("network.dns.disablePrefetch", true);
pref("network.predictor.enabled", false);
pref("network.http.speculative-parallel-limit", 0);
pref("browser.download.useDownloadDir", false);
// Downloads icon always in the header (Qasim 2026-12-26), not
// stock autohide-until-first-download. Default only.
pref("browser.download.autohideButton", false);
pref("oxide.shield.adblock", true);

// Trust certificates installed by the computer/workplace by
// default (System setting can turn this off; user choice wins).
pref("security.enterprise_roots.enabled", true);
// Oxide Desktop version (Qasim 2026-12-27): first desktop release is
// 0.1.0 Beta. Machine version stays plain X.Y.Z (updater/tag parsing
// rejects suffixes); "Beta" is the label + beta update channel.
// apply-branding.sh rewrites the version line from
// OXIDE_DESKTOP_VERSION (default 0.1.0). Update detection is
// connected to GitHub releases (desktop-vX.Y.Z tags, notify-only,
// on by default, toggle in About/System). The Ed25519 public key
// below (generated 2026-12-27) gates in-app installer download:
// only manifests signed by the matching private key are accepted.
pref("oxide.desktop.version", "0.1.2");
pref("oxide.desktop.versionLabel", "0.1.2 Beta");
pref("oxide.update.publicKey", "0fhdqrbIosskUQ3998vM3YWsZcB4rekoC9kjzMfxVUM=");
pref("oxide.update.channel", "beta");
pref("oxide.update.enabled", true);

// Developer tools (Inspect) defaults. DEFAULTS only -- a user's own
// toolbox choices win. oxide-native.js applies the same list on the
// pref default branch for stock-ESR builds without this file, and
// enforces chrome/remote debugging OFF unless the explicit Oxide
// opt-in (oxide.devtools.advanced, default off) is on.
pref("devtools.toolbox.host", "bottom");
pref("devtools.toolbox.footer.height", 320);
pref("devtools.command-button-rulers.enabled", true);
pref("devtools.command-button-measure.enabled", true);
pref("devtools.command-button-screenshot.enabled", false);
pref("devtools.inspector.show_pseudo_elements", true);
pref("devtools.markup.beautifyOnCopy", true);
pref("devtools.webconsole.timestampMessages", true);
pref("devtools.responsive.viewport.width", 390);
pref("devtools.responsive.viewport.height", 844);
pref("devtools.webconsole.persistlog", false);
pref("devtools.netmonitor.persistlog", false);
pref("devtools.netmonitor.har.includeResponseBodies", false);
pref("devtools.cache.disabled", false);
// Self-XSS paste warning starts armed; not pinned anywhere, so
// typing the phrase in the Console still counts up normally.
pref("devtools.selfxss.count", 0);
pref("devtools.debugger.prompt-connection", true);
pref("devtools.chrome.enabled", false);
pref("devtools.debugger.remote-enabled", false);
pref("oxide.devtools.advanced", false);
pref("oxide.devtools.followTheme", true);

// Spaces sidebar on the RIGHT side by default (Qasim 2026-12-27),
// floating rounded like the Settings sidebar. Default only --
// the user's own sidebar-position choice wins.
pref("sidebar.position_start", false);

// Bundled Oxide slices are unsigned XPIs in distribution/extensions/;
// ESR honours this pref (release Firefox ignores it). Baked into
// branding defaults so a fresh profile activates all 17 slices even
// without the profile template. See packaging/oxide-signing-prefs.js.
pref("xpinstall.signatures.required", false);
pref("extensions.autoDisableScopes", 0);
pref("extensions.enabledScopes", 15);
pref("extensions.installDistroAddons", true);
pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
