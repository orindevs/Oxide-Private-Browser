"use strict";
/* Oxide Site background: per-site network blocking (webRequest), certificate
   capture (webRequest.getSecurityInfo), Boost injection (insertCSS), and
   page-level permission refusals. Everything is driven by storage.local
   written from site.html; nothing leaves the device except requests the
   user already made. WHOIS is never done here. */

let siteRules = {};   // origin -> {blockScripts, blockImages, ...}
let boosts = {};      // origin -> {darken, ..., customCss, zap:[selectors]}
let permDefaults = {}; // key -> ask|block|allow
let permExceptions = {};
let panelDefaults = {}; // Settings Site panel global toggles


const isOnionHost = (h) => String(h || "").toLowerCase().endsWith(".onion");
let torStoreCache = undefined;
async function isTorTab(tab) {
  if (!tab) return false;
  try {
    if (isOnionHost(new URL(tab.url || "").hostname)) return true;
  } catch { /* */ }
  if (!tab.cookieStoreId || !browser.contextualIdentities) return false;
  if (torStoreCache === undefined) {
    try {
      const ids = await browser.contextualIdentities.query({});
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      torStoreCache = tor ? tor.cookieStoreId : null;
    } catch { torStoreCache = null; }
  }
  return !!torStoreCache && tab.cookieStoreId === torStoreCache;
}
const validSelector = (sel) => typeof sel === "string" &&
  sel.length >= 1 && sel.length <= 500 &&
  /^[A-Za-z0-9 _\-#.:>\[\]="'\\()]+$/.test(sel) &&
  !/url\s*\(|expression|javascript:/i.test(sel);

async function loadState() {
  const r = await browser.storage.local.get(
    ["siteRules", "boosts", "permDefaults", "permExceptions", "oxidePanelDefaults"]);
  siteRules = r.siteRules || {};
  boosts = r.boosts || {};
  permDefaults = r.permDefaults || {};
  permExceptions = r.permExceptions || {};
  panelDefaults = r.oxidePanelDefaults || {};
}
loadState();
browser.storage.onChanged.addListener((changes) => {
  if (changes.siteRules) siteRules = changes.siteRules.newValue || {};
  if (changes.boosts) boosts = changes.boosts.newValue || {};
  if (changes.permDefaults) permDefaults = changes.permDefaults.newValue || {};
  if (changes.permExceptions) permExceptions = changes.permExceptions.newValue || {};
  if (changes.oxidePanelDefaults) panelDefaults = changes.oxidePanelDefaults.newValue || {};
});

function registrable(h) {
  if (!h) return h;
  const parts = h.replace(/^www\./, "").split(".");
  const twoLevel = ["co.uk", "org.uk", "com.au", "co.nz", "co.jp", "com.br", "co.in", "com.pk", "com.ae"];
  if (parts.length > 2 && twoLevel.includes(parts.slice(-2).join(".")))
    return parts.slice(-3).join(".");
  return parts.length > 2 ? parts.slice(-2).join(".") : h.replace(/^www\./, "");
}
const originOf = (url) => { try { return new URL(url).origin; } catch { return null; } };
// Pasted custom CSS must not phone home or exfiltrate via attribute
// selectors: strip anything that can load a resource or run script.
const sanitizeCustomCss = (css) => String(css || "").slice(0, 20000)
  .replace(/@import[^;}]*(;|(?=\}))/gi, "")
  .replace(/url\s*\([^)]*\)/gi, "none")
  .replace(/expression\s*\([^)]*\)/gi, "none")
  .replace(/-moz-binding\s*:[^;}]+/gi, "")
  .replace(/behavior\s*:[^;}]+/gi, "")
  .replace(/javascript\s*:/gi, "");

/* ---- per-site blocking + HTTPS upgrade (synchronous, cached rules) ---- */
browser.webRequest.onBeforeRequest.addListener((details) => {
  const pageOrigin = originOf(details.originUrl || details.documentUrl || "");
  const target = (() => { try { return new URL(details.url); } catch { return null; } })();
  if (!target || !/^https?:$/.test(target.protocol)) return {};
  // Rules key on the page's origin; for a main-frame navigation, on its own.
  const ruleOrigin = details.type === "main_frame" ? target.origin : pageOrigin;
  // Settings Site panel global switches (real enforcement where the
  // extension API allows: JavaScript off blocks script loads everywhere).
  if (panelDefaults.javascript === false && details.type === "script")
    return { cancel: true };
  const rules = ruleOrigin && siteRules[ruleOrigin];
  if (!rules) return {};
  if (rules.httpsUpgrade && target.protocol === "http:")
    return { redirectUrl: details.url.replace(/^http:/, "https:") };
  if (details.type === "main_frame") return {};
  if (rules.blockScripts && details.type === "script") return { cancel: true };
  if (rules.blockImages && details.type === "image") return { cancel: true };
  if (rules.blockMedia && details.type === "media") return { cancel: true };
  if (rules.blockThirdParty && pageOrigin &&
      registrable(target.hostname) !== registrable(new URL(pageOrigin).hostname))
    return { cancel: true };
  return {};
}, { urls: ["<all_urls>"] }, ["blocking"]);

/* ---- certificate capture from the live TLS connection ----
   getSecurityInfo is only valid inside onHeadersReceived, and the listener
   must be blocking so the request is held while it resolves. */
browser.webRequest.onHeadersReceived.addListener(async (details) => {
  if (details.type !== "main_frame" ||
      !details.url.startsWith("https:") || details.incognito) return {};
  try {
    if (isOnionHost(new URL(details.url).hostname)) return {};
  } catch { return {}; }
  if (details.tabId >= 0) {
    const tab = await browser.tabs.get(details.tabId).catch(() => null);
    if (tab && await isTorTab(tab)) return {};
  }
  try {
    const info = await browser.webRequest.getSecurityInfo(details.requestId,
      { certificateChain: true, rawDER: false });
    if (!info || info.state === "insecure") return;
    const cert = (info.certificates || [])[0] || {};
    const du = new URL(details.url);
    const host = du.port ? du.hostname + ":" + du.port : du.hostname;
    const { certs = {} } = await browser.storage.local.get("certs");
    certs[host] = {
      state: info.state,
      subject: cert.subject,
      issuer: cert.issuer,
      validFrom: cert.validity?.start,
      validTo: cert.validity?.end,
      fingerprint: cert.fingerprint?.sha256,
      sans: cert.subjectAltNames || [],
      protocol: info.protocolVersion,
      cipher: info.cipherSuite,
      capturedAt: Date.now(),
    };
    const hosts = Object.keys(certs);
    if (hosts.length > 200) {
      hosts.sort((a, b) =>
        (certs[a].capturedAt || 0) - (certs[b].capturedAt || 0));
      for (const h of hosts.slice(0, hosts.length - 200)) delete certs[h];
    }
    await browser.storage.local.set({ certs });
  } catch { /* no security info for this request; page shows honest empty state */ }
  return {};
}, { urls: ["https://*/*"], types: ["main_frame"] }, ["blocking"]);

/* ---- Boosts ---- */
const BOOST_CSS = {
  darken: `html{filter:invert(.92) hue-rotate(180deg)!important;background:#111!important}
    img,video,picture,canvas,iframe,[style*="background-image"]{filter:invert(1) hue-rotate(180deg)!important}`,
  largerText: `body{font-size:18px!important;line-height:1.65!important}
    p,li,td{font-size:1.06em!important;line-height:1.7!important}`,
  readingWidth: `p,li,blockquote{max-width:72ch!important}
    article,main{margin-left:auto!important;margin-right:auto!important}`,
  reduceMotion: `*,*::before,*::after{animation:none!important;transition:none!important;
    scroll-behavior:auto!important}`,
  contrast: `body{background:#000!important;color:#fff!important}
    a{color:#FFB38A!important} p,li,span,div{color:inherit}`,
};
async function applyBoostsToTab(tab) {
  if (!tab?.url || !/^https?:/.test(tab.url)) return;
  if (tab.incognito || await isTorTab(tab)) return;
  const origin = originOf(tab.url);
  const mine = boosts[origin];
  if (!mine) { await applyPermissionRefusals(tab, origin); return; }
  let css = Object.keys(BOOST_CSS).filter((k) => mine[k]).map((k) => BOOST_CSS[k]).join("\n");
  const zaps = (Array.isArray(mine.zap) ? mine.zap : [])
    .filter(validSelector).slice(0, 100);
  if (zaps.length) css += "\n" + zaps.join(",") + "{display:none!important}";
  if (mine.customCss) css += "\n" + sanitizeCustomCss(mine.customCss);
  if (css.trim()) {
    try { await browser.tabs.insertCSS(tab.id, { code: css, runAt: "document_start" }); }
    catch { /* restricted page */ }
  }
  if (mine.hideSticky) {
    try {
      await browser.tabs.executeScript(tab.id, { runAt: "document_idle", code: `
        document.querySelectorAll("body *").forEach((el) => {
          const s = getComputedStyle(el);
          if ((s.position === "fixed" || s.position === "sticky") &&
              el.getBoundingClientRect().height < innerHeight * 0.4)
            el.style.setProperty("display", "none", "important");
        });` });
    } catch { /* restricted page */ }
  }
  await applyPermissionRefusals(tab, origin);
}

/* Page-level refusal for Block policies (location/camera/mic/notifications).
   The browser's own prompt remains the backstop; see README. */
async function applyPermissionRefusals(tab, origin) {
  const policy = { ...permDefaults, ...(permExceptions[origin] || {}) };
  const blocked = ["location", "camera", "microphone", "notifications"]
    .filter((k) => policy[k] === "block");
  if (!blocked.length) return;
  const code = `(() => {
    const s = document.createElement("script");
    s.textContent = ${JSON.stringify(`(() => {
      const deny = (name) => { try {
        if (${JSON.stringify(blocked)}.includes("location") && navigator.geolocation)
          navigator.geolocation.getCurrentPosition = navigator.geolocation.watchPosition =
            (ok, err) => err && err({ code: 1, message: "Blocked by Oxide" });
        if (${JSON.stringify(blocked)}.includes("notifications") && window.Notification)
          Notification.requestPermission = () => Promise.resolve("denied");
        const gum = navigator.mediaDevices && navigator.mediaDevices.getUserMedia;
        if (gum && (${JSON.stringify(blocked)}.includes("camera") ||
                    ${JSON.stringify(blocked)}.includes("microphone")))
          navigator.mediaDevices.getUserMedia = (c) =>
            (${JSON.stringify(blocked)}.includes("camera") && c && c.video) ||
            (${JSON.stringify(blocked)}.includes("microphone") && c && c.audio)
              ? Promise.reject(new DOMException("Blocked by Oxide", "NotAllowedError"))
              : gum.call(navigator.mediaDevices, c);
      } catch (e) {} };
      deny();
    })();`)};
    (document.head || document.documentElement).appendChild(s);
    s.remove();
  })();`;
  try { await browser.tabs.executeScript(tab.id, { code, runAt: "document_start" }); }
  catch { /* CSP may refuse the inline script; browser prompt still applies */ }
}

browser.tabs.onUpdated.addListener((tabId, change, tab) => {
  if (change.status === "complete") applyBoostsToTab(tab);
});

/* ---- element picker ("zap") ---- */
const PICKER = `(() => {
  if (window.__oxideZap) return; window.__oxideZap = true;
  const box = document.createElement("div");
  box.style.cssText = "position:fixed;z-index:2147483647;pointer-events:none;" +
    "border:2px solid #FF6B2B;background:rgba(255,107,43,.15);border-radius:4px";
  document.documentElement.appendChild(box);
  const selectorFor = (el) => {
    if (el.id) return "#" + CSS.escape(el.id);
    const parts = [];
    while (el && el !== document.body && parts.length < 4) {
      let part = el.tagName.toLowerCase();
      const cls = [...el.classList].slice(0, 2).map((c) => "." + CSS.escape(c)).join("");
      if (cls) part += cls;
      parts.unshift(part);
      el = el.parentElement;
    }
    return parts.join(" > ");
  };
  const move = (e) => {
    const r = e.target.getBoundingClientRect();
    box.style.left = r.left + "px"; box.style.top = r.top + "px";
    box.style.width = r.width + "px"; box.style.height = r.height + "px";
  };
  const done = () => {
    window.__oxideZap = false; box.remove();
    removeEventListener("mousemove", move, true);
    removeEventListener("click", click, true);
    removeEventListener("keydown", key, true);
  };
  const click = (e) => {
    e.preventDefault(); e.stopPropagation();
    const sel = selectorFor(e.target);
    done();
    browser.runtime.sendMessage({ type: "oxide-zapped", origin: location.origin, selector: sel });
  };
  const key = (e) => { if (e.key === "Escape") done(); };
  addEventListener("mousemove", move, true);
  addEventListener("click", click, true);
  addEventListener("keydown", key, true);
})();`;

browser.runtime.onMessage.addListener(async (msg, sender) => {
  if (msg.type === "oxide-apply-boosts") {
    const tabs = await browser.tabs.query({});
    for (const t of tabs.filter((t) => originOf(t.url || "") === msg.origin))
      await applyBoostsToTab(t);
  }
  if (msg.type === "oxide-zap-start") {
    try { await browser.tabs.executeScript(msg.tabId, { code: PICKER }); } catch {}
  }
  if (msg.type === "oxide-zapped") {
    // Only the picker in a real tab, for that tab's own origin,
    // with a selector that cannot break out into arbitrary CSS.
    const tab = sender && sender.tab;
    if (!tab || tab.incognito || await isTorTab(tab) ||
        !validSelector(msg.selector)) return;
    let origin;
    try { origin = new URL(tab.url).origin; } catch { return; }
    if (!/^https?:\/\//.test(origin) || msg.origin !== origin) return;
    msg = { ...msg, origin };
    const all = { ...boosts };
    all[msg.origin] = { ...(all[msg.origin] || {}),
      zap: [...new Set([...(all[msg.origin]?.zap || [])
        .filter(validSelector), msg.selector])].slice(0, 100) };
    boosts = all;
    await browser.storage.local.set({ boosts: all });
    const tabs = await browser.tabs.query({});
    for (const t of tabs.filter((t) => originOf(t.url || "") === msg.origin))
      await applyBoostsToTab(t);
  }
});

// Opens the subpanel INSIDE the Oxide Settings window
// (settings.html#<hash>) in the SAME tab -- not a separate page
// (Qasim: everything opening inside the Settings panel). Falls
// back to this extension's own page if Settings is missing.
async function openSettingsPanel(tab, hash, fallbackPage) {
  let url = browser.runtime.getURL(fallbackPage);
  try {
    const all = await browser.management.getAll();
    const settings = all.find(e =>
      e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
    if (settings && /^moz-extension:\/\/[^/]+\/settings\.html$/i
        .test(settings.optionsUrl.split("#")[0]))
      url = settings.optionsUrl.split("#")[0] + "#" + hash;
  } catch (e) { /* no management access / no Settings: own page */ }
  if (tab && tab.id != null) return browser.tabs.update(tab.id, { url });
  const [active] = await browser.tabs.query({ active: true, currentWindow: true });
  if (active) return browser.tabs.update(active.id, { url });
  return browser.tabs.create({ url }); // no tab exists at all: only fallback
}
browser.browserAction.onClicked.addListener(tab =>
  openSettingsPanel(tab, "privacy/site", "site.html"));

/* Cross-extension wiring: Settings Site panel toggles. javascript/cookies
   are enforced in webRequest above / Shield; location/camera/notifications
   off = Block policy (page-level refusal, browser prompt backstop);
   whois writes the same opt-in key site.js reads. Pop-ups are an engine
   pref (full build) — recorded honestly, not faked. */
browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
  if (sender?.id !== "settings@oxide.orin") return;
  if (msg?.type !== "oxide-apply" || msg.scope !== "site") return;
  const v = msg.values || {};
  const cleanPanel = {};
  for (const k of ["javascript", "cookies", "location", "camera",
      "notifications", "whois", "popups"])
    if (typeof v[k] === "boolean") cleanPanel[k] = v[k];
  panelDefaults = { ...panelDefaults, ...cleanPanel };
  const patch = { oxidePanelDefaults: panelDefaults };
  const perm = { ...permDefaults };
  if (typeof v.location === "boolean") perm.location = v.location ? "ask" : "block";
  if (typeof v.camera === "boolean") {
    perm.camera = v.camera ? "ask" : "block";
    perm.microphone = v.camera ? "ask" : "block";
  }
  if (typeof v.notifications === "boolean")
    perm.notifications = v.notifications ? "ask" : "block";
  patch.permDefaults = perm; permDefaults = perm;
  if (typeof v.whois === "boolean") patch.whoisOptIn = v.whois;
  await browser.storage.local.set(patch);
  return true;
});
