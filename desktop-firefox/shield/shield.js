// Oxide Shield popup. Toggles drive the background engine
// (background.js): blocking list, privacy API, HTTPS upgrade, GPC,
// cookie stripping. Top switch = this site only (exception list);
// the rest are global. Counts are real per-tab numbers from background.
const panel = document.getElementById("panel");
const master = document.getElementById("master");
const pill = document.getElementById("statusPill");
const toggles = [...document.querySelectorAll("[data-key]")];
const note = document.getElementById("statsNote");
let siteHost = "";
let siteCheckFailed = false; // tab query failed: master scope unknown
let globalMaster = true;

const hasStorage = () =>
  typeof browser !== "undefined" && !!browser.storage?.local;
const hasRuntime = () =>
  typeof browser !== "undefined" && !!browser.runtime?.sendMessage;
function say(msg) { if (note) note.textContent = msg;
  window.OxideState?.announce(msg); }

// Persist + apply a global change, awaiting both. Returns true only
// when the stored state was written AND the background engine
// confirmed the apply message. On failure the caller puts its switch
// back; here we first try to roll the stored state (and the engine,
// via the previous values) back so storage, engine and switch agree.
async function save(prevPatch) {
  const patch = { master: globalMaster };
  toggles.forEach(t => { patch[t.dataset.key] = t.checked; });
  if (!hasStorage() || !hasRuntime()) {
    say("Preview only — Shield changes are not saved or applied here. " +
      "Open Shield from the Oxide toolbar to change them.");
    return false;
  }
  let priorState = null;
  let wrote = false;
  try {
    // Merge into the stored state: writing only the popup's keys
    // used to drop securityLevel and native-synced choices. If the
    // read fails we stop rather than clobber those keys.
    const r = await browser.storage.local.get("oxideShield");
    priorState = r.oxideShield || {};
    await browser.storage.local.set(
      { oxideShield: { ...priorState, ...patch } });
    wrote = true;
    const res = await browser.runtime.sendMessage(
      { type: "oxide-shield-apply", values: patch });
    if (res !== true) throw new Error("apply not confirmed");
  } catch (e) {
    let rolledBack = true;
    if (wrote) {
      try {
        await browser.storage.local.set({ oxideShield: priorState });
      } catch (e2) { rolledBack = false; }
      // Best effort: tell the engine the previous values too. The
      // storage rollback above also reaches it via storage.onChanged.
      try {
        await browser.runtime.sendMessage(
          { type: "oxide-shield-apply", values: prevPatch });
      } catch (e2) { /* storage rollback is the record */ }
    }
    say(rolledBack
      ? "Couldn't save that change, so the switch is back where it was. Try again."
      : "Couldn't save or undo that change. Close and reopen Shield to see the current setting.");
    return false;
  }
  try { localStorage.setItem("oxide-shield", JSON.stringify(patch)); } catch (e) {}
  return true;
}
function apply(state) {
  if (!state) return;
  if (typeof state.master === "boolean") globalMaster = state.master;
  toggles.forEach(t => {
    if (typeof state[t.dataset.key] === "boolean") t.checked = state[t.dataset.key];
  });
  sync();
}
function sync() {
  panel.classList.toggle("off", !master.checked);
  pill.innerHTML = "<i></i>" + (master.checked ? "On" : "Off");
}
master.addEventListener("change", async () => {
  const intended = master.checked;
  const prev = !intended;
  sync();
  if (siteHost) {
    // Per-site: exception list in the background engine, not global state.
    if (!hasRuntime()) {
      master.checked = prev; sync();
      say("Preview only — Shield for " + siteHost +
        " was not changed. Open Shield from the Oxide toolbar.");
      return;
    }
    master.disabled = true;
    try {
      const res = await browser.runtime.sendMessage(
        { type: "oxide-shield-set-site", host: siteHost, on: intended });
      if (res !== true) throw new Error("set-site not confirmed");
      say(intended
        ? "Shield on for " + siteHost + ". Reload the page to apply."
        : "Shield off for " + siteHost + " only. Reload the page to apply.");
    } catch (e) {
      master.checked = prev; sync();
      say("Couldn't change Shield for " + siteHost +
        ", so the switch is back where it was. Try again.");
    } finally { master.disabled = false; }
  } else if (siteCheckFailed) {
    // Never silently turn a per-site switch into a global one.
    master.checked = prev; sync();
    say("Couldn't tell which site this tab is, so Shield was not " +
      "changed. Close and reopen Shield to try again.");
  } else {
    const prevGlobal = globalMaster;
    globalMaster = intended;
    const prevPatch = { master: prevGlobal };
    toggles.forEach(t => { prevPatch[t.dataset.key] = t.checked; });
    master.disabled = true;
    const ok = await OxideState.busy(panel, save(prevPatch), "Saving Shield change");
    master.disabled = false;
    if (!ok) { globalMaster = prevGlobal; master.checked = prev; sync(); }
  }
});
toggles.forEach(t => t.addEventListener("change", async () => {
  const intended = t.checked;
  const prevPatch = { master: globalMaster };
  toggles.forEach(x => {
    prevPatch[x.dataset.key] = x === t ? !intended : x.checked;
  });
  t.disabled = true;
  const ok = await OxideState.busy(panel, save(prevPatch), "Saving Shield change");
  t.disabled = false;
  if (!ok) t.checked = !intended;
}));
sync();

try { apply(JSON.parse(localStorage.getItem("oxide-shield"))); } catch (e) {}
if (!hasStorage() || !hasRuntime()) {
  say("Preview only — these switches are not saved or applied here. " +
    "Open Shield from the Oxide toolbar to change them.");
} else {
  const tabsPromise = browser.tabs?.query
    ? browser.tabs.query({ active: true, currentWindow: true }) : null;
  OxideState.busy(panel, Promise.allSettled([
    browser.storage.local.get("oxideShield")
    .then(r => apply(r.oxideShield))
    .catch(() => say("Couldn't load your saved Shield settings. " +
      "The switches may not show the current choices.")),
    tabsPromise || Promise.resolve([])]), "Loading Shield settings");
  if (tabsPromise) {
    tabsPromise.then(async tabs => {
      const tab = tabs[0];
      try {
        siteHost = new URL(tab.url).hostname;
        if (siteHost) document.getElementById("site").textContent = siteHost;
      } catch (e) {}
      if (siteHost) {
        const info = await browser.runtime.sendMessage(
          { type: "oxide-shield-site", host: siteHost }).catch(() => null);
        if (info) { master.checked = !info.offForSite; sync(); }
        else say("Couldn't check Shield for " + siteHost +
          ". The top switch may not show its current state.");
      }
      const c = await browser.runtime.sendMessage(
        { type: "oxide-shield-counts", tabId: tab.id }).catch(() => null);
      if (c) {
        document.getElementById("statAds").textContent = c.blocked;
        document.getElementById("statFp").textContent = c.upgraded;
        document.getElementById("statCookies").textContent = c.cookies;
      }
    }).catch(() => {
      siteCheckFailed = true;
      say("Couldn't tell which site this tab is. The top switch " +
        "won't change anything until Shield is reopened.");
    });
  }
}
document.getElementById("fixSiteBtn").addEventListener("click", async (e) => {
  // One tap: Shields down for this site only. The background asks the
  // tab to reload, but that reload is fire-and-forget there, so this
  // popup never claims the page reloaded. Undo with the top switch.
  // Nothing is sent anywhere.
  if (!siteHost) {
    say("Open a website first, then use Fix it if the site is broken.");
    return;
  }
  if (!hasRuntime()) {
    say("Preview only — Shields for " + siteHost +
      " were not changed. Open Shield from the Oxide toolbar.");
    return;
  }
  const btn = e.currentTarget;
  btn.disabled = true;
  try {
    let tabId;
    if (browser.tabs?.query) {
      const [tab] = await browser.tabs.query(
        { active: true, currentWindow: true }).catch(() => []);
      tabId = tab && tab.id;
    }
    const res = await browser.runtime.sendMessage(
      { type: "oxide-shield-fix-site", host: siteHost, tabId });
    if (res !== true) throw new Error("fix-site not confirmed");
    master.checked = false; sync();
    say("Shields down for " + siteHost + " only. If the page doesn't " +
      "reload on its own, reload it to apply. Turn the top switch " +
      "back on to undo.");
  } catch (err) {
    say("Couldn't turn Shields down for " + siteHost +
      ". The top switch still shows the current state — try again.");
  } finally { btn.disabled = false; }
});
document.getElementById("settingsBtn").addEventListener("click", async () => {
  if (typeof browser !== "undefined" && browser.tabs?.query &&
      browser.tabs?.update && browser.runtime?.getURL) {
    // Same tab/window, like other browsers — never a new tab/window.
    const [tab] = await browser.tabs.query({ active: true, currentWindow: true }).catch(() => []);
    // Shield settings live INSIDE the Oxide Settings window
    // (settings.html#privacy/shield), same tab (Qasim). Own page only
    // as fallback if Settings is missing. The popup itself stays: it is
    // the per-site Shield control, like Brave's.
    let url = browser.runtime.getURL("shield.html");
    try {
      const all = await browser.management.getAll();
      const settings = all.find(e =>
        e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
      if (settings) url = settings.optionsUrl.split("#")[0] + "#privacy/shield";
    } catch (e) { /* no management access / no Settings: own page */ }
    try {
      if (!tab) throw new Error("no active tab");
      await browser.tabs.update(tab.id, { url });
    } catch (e) {
      say("Couldn't open Shield settings in this tab. Try again.");
      return;
    }
    window.close();
  } else {
    say("Preview only — Shield settings open from the Oxide toolbar.");
  }
});

/* Chrome whole-row click: label/icon/description toggles the row's
   switch (guarded so the switch itself never double-toggles).
   Dependent rows stay in place, dimmed, when Shield is off. */
document.addEventListener("click", (e) => {
  if (e.target.closest("button,a,input,select,textarea,label")) return;
  const row = e.target.closest(".row"); if (!row) return;
  const box = row.querySelector('input[type="checkbox"]');
  if (box && !box.disabled) { box.checked = !box.checked;
    box.dispatchEvent(new Event("change", { bubbles: true })); }
});
