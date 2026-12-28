"use strict";
/* Onboarding — "Your browser, your rules".
   Choices are stored on-device as oxideOnboarding {completed, engine,
   shield, language, accent} plus the shared oxideSettings / oxideSearch
   shapes the other slices read (pushed to Shield/Home by external message).
   "Get started" marks onboarding complete and opens a new tab (Oxide Home
   via the new-tab override). Defaults: DuckDuckGo, Shield on, Ember. */
const LANGUAGES = [
  ["en", "English"], ["es", "Español"], ["ar", "العربية"], ["fr", "Français"],
  ["de", "Deutsch"], ["hi", "हिन्दी"], ["pt", "Português"], ["it", "Italiano"],
  ["ja", "日本語"], ["ko", "한국어"], ["zh", "中文（简体）"], ["ru", "Русский"],
  ["tr", "Türkçe"], ["id", "Bahasa Indonesia"], ["ur", "اردو"], ["bn", "বাংলা"],
];
const ACCENTS = [
  ["oxideEmber", "Ember", "#ff6b2b"], ["torViolet", "Violet", "#a855f7"],
  ["cobaltBlue", "Cobalt", "#3b82f6"], ["emerald", "Emerald", "#22c55e"],
  ["white", "White", "#ffffff"],
];
const state = { engine: "DuckDuckGo", shield: true, language: "en", accent: "oxideEmber" };
const $ = (s) => document.querySelector(s);
const hasExt = () => typeof browser !== "undefined" && browser.storage && browser.storage.local;
async function set(key, value) {
  try { if (hasExt()) { await browser.storage.local.set({ [key]: value }); return; } }
  catch { /* plain page */ }
  try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* private */ }
}
const ENGINES = ["DuckDuckGo", "Startpage", "Qwant", "Mojeek",
  "Ecosia", "Google", "Kagi", "SearXNG", "Wikipedia"];
async function persist(completed) {
  if (!LANGUAGES.some(([c]) => c === state.language))
    state.language = "en";
  if (!ACCENTS.some(([id]) => id === state.accent))
    state.accent = "oxideEmber";
  if (!ENGINES.includes(state.engine)) state.engine = "DuckDuckGo";
  state.shield = state.shield !== false;
  await set("oxideOnboarding", { completed: !!completed, ...state });
  const accentHex = (ACCENTS.find(([id]) => id === state.accent) || ACCENTS[0])[2];
  // Merge into existing settings: overwriting wiped choices the
  // user had already made elsewhere (incl. the VT key fallback).
  let existing = {};
  try {
    if (hasExt()) {
      const got = await browser.storage.local.get("oxideSettings");
      existing = got.oxideSettings || {};
    } else existing = JSON.parse(
      localStorage.getItem("oxideSettings") || "{}");
  } catch {}
  if (!existing || typeof existing !== "object") existing = {};
  await set("oxideSettings", { ...existing,
    language: state.language, accent: state.accent,
    customAccentHex: accentHex.toUpperCase() });
  await set("oxideSearch", { engine: state.engine });
  // Cross-extension wiring: storage is per-extension, so choices are
  // pushed to Shield (master switch) and Home (engine/accent/language/
  // Shield chip) by external message. Their backgrounds whitelist this id.
  if (typeof browser !== "undefined" && browser.runtime?.sendMessage) {
    const accentHex = (ACCENTS.find(([id]) => id === state.accent) || ACCENTS[0])[2];
    browser.runtime.sendMessage("shield@oxide.orin",
      { type: "oxide-apply", scope: "shield", values: { shield: state.shield } })
      .catch(() => {});
    browser.runtime.sendMessage("home@oxide.orin",
      { type: "oxide-apply", scope: "home",
        values: { engine: state.engine, accentHex,
          language: state.language, shield: state.shield } })
      .catch(() => {});
  }
}
function render() {
  document.documentElement.lang = state.language;
  document.documentElement.dir =
    ["ar", "ur"].includes(state.language) ? "rtl" : "ltr";
  $("#language").innerHTML = LANGUAGES.map(([code, name]) =>
    `<option value="${code}"${code === state.language ? " selected" : ""}>${name}</option>`).join("");
  $("#accents").innerHTML = ACCENTS.map(([id, label, hex]) =>
    `<button type="button" role="radio" aria-checked="${state.accent === id}" aria-label="${label}"
       data-accent="${id}" class="${state.accent === id ? "on" : ""}" style="--sw:${hex}"></button>`).join("");
  $("#accent-name").textContent = (ACCENTS.find(([id]) => id === state.accent) || ACCENTS[0])[1];
  $("#engine").value = state.engine;
  $("#shield").checked = state.shield;
}
$("#engine").addEventListener("change", (e) => { state.engine = e.target.value; persist(false); });
$("#shield").addEventListener("change", (e) => { state.shield = e.target.checked; persist(false); });
$("#language").addEventListener("change", (e) => { state.language = e.target.value; persist(false); });
$("#accents").addEventListener("click", (e) => {
  const b = e.target.closest("[data-accent]"); if (!b) return;
  state.accent = b.dataset.accent; render(); persist(false);
});
async function finish(skip) {
  // Skip means defaults, not whatever was half-chosen on the page.
  if (skip) Object.assign(state,
    { engine: "DuckDuckGo", shield: true, language: "en", accent: "oxideEmber" });
  await persist(true);
  $("#saved").textContent = "Saved on this device. Welcome to Oxide.";
  try {
    if (typeof browser !== "undefined" && browser.tabs) {
      const me = await browser.tabs.getCurrent();
      if (me) await browser.tabs.update(me.id, { url: "about:newtab" });
    }
  } catch { /* plain page preview */ }
}
$("#start").addEventListener("click", () => finish(false));
$("#skip").addEventListener("click", () => finish(true));
render();

// Reopening onboarding shows the saved choices, not defaults.
(async () => {
  try {
    if (!hasExt()) return;
    const r = await browser.storage.local.get("oxideOnboarding");
    const saved = r.oxideOnboarding;
    if (!saved) return;
    if (saved.engine) state.engine = saved.engine;
    if (typeof saved.shield === "boolean") state.shield = saved.shield;
    if (saved.language) state.language = saved.language;
    if (saved.accent) state.accent = saved.accent;
    render();
  } catch { /* first run */ }
})();
