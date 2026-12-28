"use strict";
/* Oxide Burn — desktop. The Android centre/dock-button choice was
   removed 2026-12-26 (no dock on desktop; Burn is a toolbar button and
   a Settings → Privacy & security row). History range = Last hour /
   24h / 7 / 14 / 21 days / Last 4 weeks / Everything (default
   Everything), same ids/labels as native Burn (BURN_RANGES).
   Range limits standard history + recently closed only; cookies/cache/site
   data are always cleared fully; Private/Tor burn the whole session. */
const RANGES = [
  { id: "1h", label: "Last hour", days: 1 / 24 },
  { id: "24h", label: "Last 24 hours", days: 1 },
  { id: "7d", label: "Last 7 days", days: 7 },
  { id: "14d", label: "Last 14 days", days: 14 },
  { id: "21d", label: "Last 21 days", days: 21 },
  { id: "4w", label: "Last 4 weeks", days: 28 },
  { id: "all", label: "Everything", days: null },
];
const ext = typeof browser !== "undefined" ? browser : null;
const state = { range: "all" };

const rangesEl = document.getElementById("ranges");
rangesEl.innerHTML = RANGES.map(r =>
  `<label class="range"><input type="radio" name="range" value="${r.id}"${r.id === "all" ? " checked" : ""}><span>${r.label}</span></label>`
).join("");

function range() { return RANGES.find(r => r.id === state.range) || RANGES[RANGES.length - 1]; }
function since() { const d = range().days; return d === null ? 0 : Date.now() - d * 864e5; }
function scopeText() {
  const r = range().label;
  return `History (${r.toLowerCase()}), recently closed tabs (${r.toLowerCase()}), ` +
    `and all cookies, cache, site data, downloads list and form data.`;
}
function render() {
  const r = range().label;
  document.getElementById("scope-list").innerHTML = [
    ["History", r], ["Recently closed tabs", r],
    ["Cookies", "Always fully"], ["Cache & site data", "Always fully"],
    ["Downloads list & form data", "Always fully"],
    ["Private session", "Whole session"], ["Tor session", "Whole session"],
  ].map(([k, v]) => `<li><span>${k}</span><b>${v}</b></li>`).join("");
}
async function save() {
  try { localStorage.setItem("oxide-burn", JSON.stringify(state)); } catch (e) { /* file preview */ }
  if (ext && ext.storage) { try { await ext.storage.local.set({ oxideBurn: state }); } catch (e) { /* not installed */ } }
}
async function load() {
  let saved = null;
  if (ext && ext.storage) { try { saved = (await ext.storage.local.get("oxideBurn")).oxideBurn; } catch (e) { /* ignore */ } }
  if (!saved) { try { saved = JSON.parse(localStorage.getItem("oxide-burn")); } catch (e) { /* ignore */ } }
  if (saved) {
    if (RANGES.some(r => r.id === saved.range)) state.range = saved.range;
  }
  document.querySelector(`input[name=range][value=${state.range}]`).checked = true;
  render();
}
rangesEl.addEventListener("change", e => { state.range = e.target.value; render(); save(); });

const dialog = document.getElementById("confirm");
const status = document.getElementById("status");
document.getElementById("burn-now").addEventListener("click", () => {
  document.getElementById("confirm-scope").textContent = "This will clear " + scopeText();
  dialog.showModal();
});
document.getElementById("cancel").addEventListener("click", () => dialog.close());
/* Chrome dialog grammar: Esc (native) and backdrop click dismiss;
   dismissing a destructive confirm is always the safe cancel. */
dialog.addEventListener("click", (e) => {
  if (e.target === dialog) dialog.close();
});
document.getElementById("confirm-burn").addEventListener("click", async () => {
  dialog.close();
  if (!ext || !ext.browsingData || !ext.history) {
    status.textContent = "Preview only — Burn is not connected to the browser here, so nothing was cleared.";
    return;
  }
  status.textContent = "Burning…";
  document.querySelector("main").setAttribute("aria-busy", "true");
  window.OxideState?.announce("Burning browsing data");
  try {
    const from = since();
    if (from === 0) await ext.history.deleteAll();
    else await ext.history.deleteRange({ startTime: from, endTime: Date.now() });
    if (ext.sessions && ext.sessions.getRecentlyClosed) {
      // Forget in batches until none in range remain (API caps each call).
      for (let batch = 0; batch < 40; batch++) {
        const closed = await ext.sessions.getRecentlyClosed({ maxResults: 25 });
        const inRange = closed.filter(item => item.lastModified >= from);
        if (!inRange.length) break;
        for (const item of inRange) {
          if (item.tab) await ext.sessions.forgetClosedTab(item.tab.windowId, item.tab.sessionId);
          else if (item.window) await ext.sessions.forgetClosedWindow(item.window.sessionId);
        }
      }
    }
    await ext.browsingData.remove({ since: 0 },
      { cookies: true, cache: true, localStorage: true, indexedDB: true,
        serviceWorkers: true, downloads: true, formData: true });
    status.textContent = "Burned: " + scopeText();
    window.OxideState?.announce(status.textContent);
  } catch (err) {
    status.textContent = "Burn could not finish: " + (err && err.message ? err.message : err);
    window.OxideState?.announce(status.textContent, true);
  } finally {
    document.querySelector("main").removeAttribute("aria-busy");
  }
});
OxideState.busy(document.querySelector("main"), load(), "Loading Burn");
