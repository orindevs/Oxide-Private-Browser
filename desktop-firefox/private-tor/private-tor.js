// Oxide Private / Tor landing — wired to background.js.
// Private opens a real private window; Tor tabs live in a dedicated
// container routed via SOCKS to the Tor helper / user's own Tor.
// The page never claims a connection it does not have.
const ICONS = {
  onion: '<svg viewBox="0 0 24 24"><circle cx="12" cy="14" r="7.5"/><circle cx="12" cy="14" r="4"/><circle cx="12" cy="14" r="1" fill="currentColor"/><path d="M12 6.5C12 4 13.5 2.5 16 2c-.3 2.5-1.8 4-4 4.5Z"/></svg>',
  eyeOff: '<svg viewBox="0 0 24 24"><path d="M2 12s3.5-7 10-7c2 0 3.8.7 5.3 1.7M22 12s-3.5 7-10 7c-2 0-3.8-.7-5.3-1.7"/><circle cx="12" cy="12" r="3"/><path d="m3 3 18 18"/></svg>',
  globe: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.9 5.7 3.9 9S14.5 18.4 12 21c-2.5-2.6-3.9-5.7-3.9-9S9.5 5.6 12 3Z"/></svg>',
  lock: '<svg viewBox="0 0 24 24"><rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>',
  flame: '<svg viewBox="0 0 24 24"><path d="M12 22c4.4 0 7-2.8 7-6.5 0-3-2-5.4-3.6-7.4C14 6.3 13 4.6 13 2c-3 2-4.6 4.6-4.8 7.3-.1 1-.9 1.7-1.9 1.7C5.2 11 4.6 10.4 4.3 9.4 3.6 11 3 13 3 15.5 3 19.2 6.6 22 12 22Z"/></svg>',
  trash: '<svg viewBox="0 0 24 24"><path d="M3 6h18M8 6V4h8v2M6 6l1 15h10l1-15M10 11v6M14 11v6"/></svg>',
  history: '<svg viewBox="0 0 24 24"><path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/></svg>',
  eye: '<svg viewBox="0 0 24 24"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z"/><circle cx="12" cy="12" r="3"/></svg>',
  bookmark: '<svg viewBox="0 0 24 24"><path d="M19 21l-7-5-7 5V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2Z"/></svg>',
  download: '<svg viewBox="0 0 24 24"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5M12 15V3"/></svg>',
  shield: '<svg viewBox="0 0 24 24"><path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/></svg>',
  cookie: '<svg viewBox="0 0 24 24"><path d="M21.5 12.5A9.5 9.5 0 1 1 11.5 2.5a3.5 3.5 0 0 0 4 4 3.5 3.5 0 0 0 3 3 3.5 3.5 0 0 0 3 3Z"/><circle cx="8.5" cy="10" r=".6" fill="currentColor"/><circle cx="12" cy="15.5" r=".6" fill="currentColor"/><circle cx="16" cy="12.5" r=".6" fill="currentColor"/></svg>',
};

const MODES = {
  tor: {
    title: "Browse with Tor",
    sub: "Once Tor connects, sites can't see your IP address, and .onion sites open here.",
    icon: ICONS.onion,
    status: "Tor is not connected yet",
    primary: "Connect Tor",
    secondary: "New identity",
    secondaryEnabled: false,
    honest: "Until Tor connects, pages here stay blocked \u2014 they never load over your normal connection.",
    placeholder: "Search with DuckDuckGo Onion or enter an .onion address",
    label: "Tor",
    /* Two-column saved / not-saved (finding 25). Tor cookies are
       cleared when the last Tor tab closes (background.js); no
       history claim is made for Tor. */
    notSavedTitle: "Hidden or not kept",
    notSaved: [
      "Your IP address, once Tor is connected",
      "Cookies — cleared when the last Tor tab closes",
      "Pages stay blocked until Tor connects",
    ],
    savedTitle: "Still kept or visible",
    saved: [
      "Downloads and bookmarks you save stay",
      "Sites see what you do on them — signing in identifies you",
      "Your network can see you use Tor, not where you go",
    ],
  },
  private: {
    title: "Browse privately",
    sub: "History, cookies and searches from this window are forgotten when you close it. Sites can still see your IP address.",
    icon: ICONS.eyeOff,
    status: "Nothing from this session is saved",
    primary: "Open private window",
    secondary: "Burn private windows",
    secondaryEnabled: true,
    honest: "Private is a separate window. Downloads you save stay on this computer.",
    placeholder: "Search with DuckDuckGo or enter an address",
    label: "Private",
    notSavedTitle: "Not saved",
    notSaved: [
      "Browsing history",
      "Cookies and site data",
      "Searches and form entries",
    ],
    savedTitle: "Still kept or visible",
    saved: [
      "Downloads you save stay on this computer",
      "Bookmarks still work here — any you add are kept",
      "Sites and your network can still see your IP address",
    ],
  },
};

const params = new URLSearchParams(location.search);
let mode = params.get("mode") === "private" ? "private" : "tor";
const wasBlocked = params.get("blocked") === "1";
const $ = (id) => document.getElementById(id);

// Engine choices handed in by privileged chrome (oxide-native.js
// applySearchToBrowser): private pref / Tor pref (DuckDuckGo Onion
// by default). Absent in preview, where DuckDuckGo stays the label.
function chosenEngine() {
  const all = (typeof window !== "undefined" &&
    window.__oxideSearchEngines) || {};
  return all[mode] || null;
}
function render() {
  const m = MODES[mode];
  document.body.dataset.mode = mode;
  document.title = mode === "tor" ? "Oxide — Tor" : "Oxide — Private";
  $("medallion").innerHTML = m.icon;
  $("title").textContent = m.title;
  $("sub").textContent = m.sub;
  $("status-text").textContent = m.status;
  $("primary").textContent = m.primary;
  $("secondary-label").textContent = m.secondary;
  $("secondary").disabled = !m.secondaryEnabled;
  $("secondary").title = m.secondaryEnabled ? "" : "Available once Tor is connected";
  $("honest").textContent = m.honest;
  const eng = chosenEngine();
  $("q").placeholder = eng
    ? "Search with " + eng.name + (mode === "private"
        ? " or enter an address" : " or enter an .onion address")
    : m.placeholder;
  const en = $("engine-name");
  // Default label per mode too: Private must not say DuckDuckGo
  // Onion (the HTML default) when no engine was handed in.
  if (en) en.textContent = eng ? eng.name
    : mode === "private" ? "DuckDuckGo" : "DuckDuckGo Onion";
  $("mode-label").innerHTML = m.icon + "<span>" + m.label + "</span>";
  $("mode-label").setAttribute("aria-label", m.label + " window");
  const col = (icon, title, items) =>
    `<div class="saved-col"><h2>${icon}${title}</h2><ul>` +
    items.map((t) => `<li>${t}</li>`).join("") + "</ul></div>";
  $("facts").innerHTML =
    col(ICONS.eyeOff, m.notSavedTitle, m.notSaved) +
    col(ICONS.eye, m.savedTitle, m.saved);
  $("switch-mode").textContent = mode === "tor"
    ? "Open Private window" : "Open Tor window";
  // Configure / New circuit are Tor-only; Private keeps the same
  // skeleton without them (UIUX handover §5).
  $("configure").hidden = mode !== "tor";
  $("new-circuit").hidden = mode !== "tor";
  $("circuit-sep").hidden = mode !== "tor";
  if (mode !== "tor") {
    $("configure-panel").hidden = true;
    $("assist").hidden = true;
    $("stage").hidden = true;
  }
}
// Private and Tor are separate native windows (Qasim
// 2026-12-26): switching opens that mode's NEW window, never a
// toggle inside this tab. This page is the blocked/fallback
// landing; the native homes are the Android screens.
async function switchMode(next) {
  if (next === mode) return;
  if (!ext) { $("honest").textContent =
    "Open this inside Oxide to use Private and Tor."; return; }
  try {
    await send({ type: next === "private"
      ? "tor:openPrivate" : "tor:openTorWindow" });
    $("honest").textContent = next === "private"
      ? "Private window opened."
      : "Tor window opened.";
  } catch (e) { $("honest").textContent = e.message; }
}

// No Android tab switching / bottom menu / compare cards on
// desktop (Qasim 2026-12-26/27): one quiet text button opens
// the other mode's own NEW window; Burn stays in desktop
// chrome (and the Private secondary button).
$("switch-mode").addEventListener("click", () =>
  switchMode(mode === "tor" ? "private" : "tor"));

const ext = (typeof browser !== "undefined" && browser.runtime) ? browser : null;
const send = (msg) => ext.runtime.sendMessage(msg).then((r) => {
  if (!r || !r.ok) throw new Error((r && r.error) || "Unavailable.");
  return r.result;
});
let torStatus = null;
let pollTimer = null;
let connectInFlight = false;
async function refreshStatus() {
  if (!ext) return;
  try { torStatus = await send({ type: "tor:status" }); } catch { return; }
  $("manualTor").checked = !!torStatus.manualTor;
  if (mode !== "tor") { $("progress").hidden = true; return; }
  const h = torStatus.helper;
  const starting = h.state === "starting" || connectInFlight;
  const failed = !torStatus.torActive && !starting &&
    (h.state === "error" ||
     (h.state === "unavailable" &&
      /not registered|helper stopped|could not|in time/i
        .test(h.message || "")));
  $("status-text").textContent = torStatus.torActive
    ? (torStatus.torVerified
        ? "Tor connected" + (h.circuitEstablished ? " · circuit ready" : "")
        : "This window uses the Tor you already run" +
          " (not checked by Oxide)")
    : starting
      ? "Connecting to Tor…" + (h.bootstrap != null ? " " + h.bootstrap + "%" : "")
      : failed ? "Tor could not connect"
      : "Tor is not connected yet";
  $("progress").hidden = !starting;
  if (starting) {
    const pct = h.bootstrap ?? 0;
    $("progress-bar").style.width = pct + "%";
    $("progress").setAttribute("aria-valuenow", pct);
  }
  $("primary").textContent = torStatus.torActive ? "Open Tor window"
    : starting ? "Connecting…" : failed ? "Try again" : "Connect Tor";
  $("primary").disabled = starting;
  // New identity only means something on a live, verified circuit.
  $("secondary").disabled = !torStatus.torVerified;
  $("secondary").title = torStatus.torVerified ? ""
    : "Available once Tor is connected";
  $("disconnect").hidden = !(torStatus.torActive || starting);
  $("disconnect").textContent = starting && !torStatus.torActive
    ? "Cancel" : "Disconnect Tor";
  $("new-circuit").disabled = !torStatus.torVerified;
  $("new-circuit").title = torStatus.torVerified
    ? "Fresh route for this tab. Keeps you signed in."
    : "Available once Tor is connected";
  trackProgress(h, starting, failed);
  if (wasBlocked && !torStatus.torActive)
    $("honest").textContent = "That page was blocked: Tor is not " +
      "connected, and Tor tabs never load over your normal " +
      "connection. Connect Tor, then try again.";
  else if (starting)
    $("honest").textContent = "Pages stay blocked until Tor is " +
      "ready — they never load over your normal connection.";
  else if (h.message && !torStatus.torActive)
    $("honest").textContent = h.message;
  // Keep the % honest and live while connecting; stop when settled.
  // connectInFlight matters: tor:connect itself blocks in the
  // background until Tor settles, so without polling alongside it
  // this page showed no % for the whole attempt (defect 25).
  clearTimeout(pollTimer);
  if (starting) pollTimer = setTimeout(refreshStatus, 1000);
}
$("disconnect").addEventListener("click", async () => {
  try {
    torStatus = await send({ type: "tor:disconnect" });
    $("honest").textContent = "Tor disconnected. Tor tabs are " +
      "blocked until you connect again.";
    refreshStatus();
  } catch (e) { $("honest").textContent = e.message; }
});
$("manualTor").addEventListener("change", async (e) => {
  try {
    torStatus = await send({ type: "tor:setManual", on: e.target.checked });
    $("honest").textContent = e.target.checked
      ? "Tor windows now use the Tor you already run. If Tor is not actually running, pages will not load — they never fall back to your normal connection."
      : "Manual Tor off. Tor windows stay blocked until Tor is connected.";
    refreshStatus();
  } catch (err) { $("honest").textContent = err.message; }
});
$("primary").addEventListener("click", async () => {
  if (!ext) { $("honest").textContent = "Open this inside Oxide to use Private and Tor."; return; }
  try {
    if (mode === "private") {
      await send({ type: "tor:openPrivate" });
      $("honest").textContent = "Private window opened. Everything in it is forgotten when it closes.";
      return;
    }
    if (!torStatus || !torStatus.torActive) {
      $("honest").textContent = "Connecting to Tor…";
      connectInFlight = true;
      $("primary").disabled = true;
      $("primary").textContent = "Connecting…";
      $("progress").hidden = false;
      refreshStatus(); // starts the 1s % poll alongside tor:connect
      try {
        torStatus = await send({ type: "tor:connect" });
      } finally {
        connectInFlight = false;
      }
      await refreshStatus();
      if (!torStatus.torActive) return; // honest message already shown
    }
    await send({ type: "tor:openTorWindow" });
  } catch (e) { $("honest").textContent = e.message; }
});
$("secondary").addEventListener("click", async () => {
  if (!ext) return;
  try {
    if (mode === "private") {
      const r = await send({ type: "tor:burnPrivate" });
      $("honest").textContent = r.windowsClosed
        ? "Burned: " + r.windowsClosed + " private window(s) closed and forgotten."
        : "No private windows are open — nothing to burn.";
    } else {
      const r = await send({ type: "tor:newIdentity" });
      $("honest").textContent = r.note;
    }
  } catch (e) { $("honest").textContent = e.message; }
});

$("search").addEventListener("submit", async (e) => {
  e.preventDefault();
  const q = $("q").value.trim();
  if (!q) return;
  const isUrl = /^https?:\/\//i.test(q) || (/^[^\s]+\.[a-z]{2,}(\/\S*)?$/i.test(q) && !q.includes(" "));
  const eng = chosenEngine();
  const tpl = (eng && eng.template) ||
    (mode === "tor"
      ? "https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/?q=%s"
      : "https://duckduckgo.com/?q=%s");
  const url = isUrl ? (/^https?:\/\//i.test(q) ? q : "https://" + q)
    : tpl.replace("%s", encodeURIComponent(q));
  if (mode === "tor") { // never leak a Tor-tab query onto the clearnet
    if (!torStatus || !torStatus.torActive) {
      $("honest").textContent = "Connect Tor first — searches from a Tor tab never go over your normal connection.";
      return;
    }
    try { await send({ type: "tor:openTorWindow", url }); }
    catch (err) { $("honest").textContent = err.message; }
    return;
  }
  const inPrivate = ext && ext.extension && ext.extension.inIncognitoContext;
  if (inPrivate || !ext) location.href = url;
  else {
    try { await send({ type: "tor:openPrivate", url }); }
    catch { location.href = url; }
  }
});

/* ---- Configure connection + Connection Assist (UIUX §5) ---- */
const LEVEL_DESCS = {
  standard: "Standard: everything works as usual. Tor hides your IP address.",
  safer: "Safer: some risky features are off on sites that are not secure, like JavaScript on plain HTTP pages.",
  safest: "Safest: JavaScript and some fonts, icons and media are off everywhere. Many sites will look broken.",
};
let securityLevel = "standard";
function paintLevel() {
  document.querySelectorAll("#levels button").forEach((b) =>
    b.classList.toggle("sel", b.dataset.level === securityLevel));
  $("level-desc").textContent = LEVEL_DESCS[securityLevel] +
    " Applies to Tor windows; reload open Tor tabs to use it there.";
}
document.querySelectorAll("#levels button").forEach((b) =>
  b.addEventListener("click", async () => {
    securityLevel = b.dataset.level;
    paintLevel();
    if (ext) {
      try { await send({ type: "tor:setSecurityLevel", level: securityLevel }); }
      catch (e) { $("level-desc").textContent = e.message; }
    }
  }));
function toggleConfigure(open) {
  const panel = $("configure-panel");
  panel.hidden = open != null ? !open : !panel.hidden;
  $("configure").setAttribute("aria-expanded", String(!panel.hidden));
  // Configure is its own stage: search/facts/controls step aside
  // so the panel fits 768px with no scrolling (deep research §3).
  document.body.classList.toggle("configuring", !panel.hidden);
  paintCrumbs(false, false);
}
$("configure").addEventListener("click", () => toggleConfigure());
$("try-bridge").addEventListener("click", () => {
  toggleConfigure(true);
  $("bridges").focus();
});
$("assist-retry").addEventListener("click", () => $("primary").click());
$("details-toggle").addEventListener("click", () => {
  const d = $("details");
  d.hidden = !d.hidden;
  $("details-toggle").setAttribute("aria-expanded", String(!d.hidden));
  $("details-log").textContent = detailLines.join("\n") ||
    "No connection details yet.";
});
$("details-copy").addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(detailLines.join("\n"));
    $("details-copy").textContent = "Copied";
  } catch { $("details-copy").textContent = "Copy failed"; }
});
$("bridges-save").addEventListener("click", async () => {
  if (!ext) { $("bridges-note").textContent = "Open this inside Oxide."; return; }
  try {
    const r = await send({ type: "tor:setBridges",
      lines: $("bridges").value.split(/\r?\n/) });
    $("bridges-note").textContent = r.saved
      ? r.saved + " bridge line(s) saved. Disconnect and connect Tor to use them."
      : "Bridges cleared. Tor will connect directly.";
  } catch (e) { $("bridges-note").textContent = e.message; }
});
$("bridges-clear").addEventListener("click", async () => {
  $("bridges").value = "";
  if (ext) {
    try { await send({ type: "tor:setBridges", lines: [] }); } catch { /* */ }
  }
  $("bridges-note").textContent = "Bridges cleared. Tor will connect directly.";
});
$("new-circuit").addEventListener("click", async () => {
  if (!ext) return;
  try {
    const r = await send({ type: "tor:newCircuit" });
    $("honest").textContent = r.note;
  } catch (e) { $("honest").textContent = e.message; }
});
async function loadConfig() {
  paintLevel();
  if (!ext || mode !== "tor") return;
  try {
    const cfg = await send({ type: "tor:getConfig" });
    securityLevel = cfg.securityLevel;
    paintLevel();
    if (cfg.bridges.length) {
      $("bridges").value = cfg.bridges.join("\n");
      $("bridges-note").textContent =
        cfg.bridges.length + " bridge line(s) saved.";
    }
  } catch { /* defaults stay honest */ }
}

/* Stage in plain words + elapsed + stall -> Connection Assist.
   Details are plain status lines only, never raw logs/paths. */
const detailLines = [];
let connectStartedAt = null;
let lastBootstrap = null;
let lastProgressAt = null;
function stageWords(pct) {
  if (pct == null || pct < 10) return "Starting Tor";
  if (pct < 50) return "Connecting to a relay";
  if (pct < 90) return "Building a circuit";
  if (pct < 100) return "Almost ready";
  return "Done";
}
function trackProgress(h, starting, failed) {
  const now = Date.now();
  const line = h.message && h.message !== detailLines.at(-1)
    ? h.message : null;
  if (line) detailLines.push(line);
  if (detailLines.length > 20) detailLines.shift();
  if (starting) {
    if (!connectStartedAt) {
      // Cancel is the one safe action while connecting: focus it.
      $("disconnect").focus();
      connectStartedAt = now;
      lastBootstrap = h.bootstrap;
      lastProgressAt = now;
    }
    if (h.bootstrap !== lastBootstrap) {
      lastBootstrap = h.bootstrap;
      lastProgressAt = now;
    }
    const secs = Math.round((now - connectStartedAt) / 1000);
    $("stage").hidden = false;
    $("stage").textContent = stageWords(h.bootstrap) +
      (secs >= 3 ? " · " + secs + "s" : "");
    // No progress for 25s = stalled: offer bridges, keep trying.
    $("assist").hidden = !(now - lastProgressAt >= 25000);
  } else {
    connectStartedAt = null;
    lastBootstrap = null;
    $("stage").hidden = true;
    $("assist").hidden = !failed;
  }
  document.body.classList.toggle("assisting",
    !$("assist").hidden && $("configure-panel").hidden);
  paintCrumbs(starting, failed);
}

render();
loadConfig();
refreshStatus();

function paintCrumbs(starting, failed) {
  const crumbs = $("crumbs");
  if (mode !== "tor") { crumbs.hidden = true; return; }
  const configureOpen = !$("configure-panel").hidden;
  const assistOpen = !$("assist").hidden;
  crumbs.hidden = !(starting || failed || configureOpen);
  const cur = configureOpen ? "configure"
    : (failed || assistOpen) ? "assist" : "connect";
  crumbs.querySelectorAll("button").forEach((b) =>
    b.classList.toggle("cur", b.dataset.crumb === cur));
}
document.querySelectorAll("#crumbs button").forEach((b) =>
  b.addEventListener("click", () => {
    if (b.dataset.crumb === "configure") toggleConfigure(true);
    else if (b.dataset.crumb === "assist") {
      toggleConfigure(false);
      $("assist").hidden = false;
    } else {
      toggleConfigure(false);
      $("assist").hidden = true;
    }
    paintCrumbs(false, false);
  }));
