"use strict";
/* Home widget WIRING test (2026-12-27): runs the real home.js in a
   DOM stub and drives clicks/submits/drag, asserting the storage
   actions, renders and persistence each widget produces; runs
   shield/background.js + home/background.js in vm for the totals
   and cross-extension contracts; and extracts the action/payload
   contract between home.js and oxide-native.js so a renamed action
   or payload key fails here, not on Qasim's screen.
   Run: node tests/home-wiring.test.js */
const fs = require("fs"), path = require("path"), vm = require("vm");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const flush = async () => { for (let i = 0; i < 8; i++)
  await new Promise((r) => setImmediate(r)); };

/* ---------- minimal DOM ---------- */
class El {
  constructor(tag) {
    this.tagName = (tag || "div").toUpperCase();
    this.children = []; this.dataset = {}; this.attrs = {};
    this.listeners = {}; this.hidden = false; this.disabled = false;
    this.className = ""; this.value = ""; this._text = "";
    this.style = { setProperty(k, v) { this[k] = v; } };
    const set = new Set();
    this.classList = {
      add: (...c) => c.forEach((x) => set.add(x)),
      remove: (...c) => c.forEach((x) => set.delete(x)),
      toggle: (c, force) => { force ? set.add(c) : set.delete(c); },
      contains: (c) => set.has(c),
    };
    this._classes = set;
  }
  set textContent(v) { this._text = String(v); if (v === "") this.children = []; }
  get textContent() {
    return this._text + this.children.map((c) => c.textContent).join("");
  }
  set innerHTML(v) { this._html = String(v); this.children = []; }
  get innerHTML() { return this._html || ""; }
  get lastChild() { return this.children[this.children.length - 1]; }
  appendChild(c) {
    const i = this.children.indexOf(c);
    if (i >= 0) this.children.splice(i, 1);
    this.children.push(c); c.parent = this; return c;
  }
  append(...cs) { cs.forEach((c) => this.appendChild(c)); }
  replaceChildren(...cs) { this.children = []; this.append(...cs); }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return this.attrs[k]; }
  addEventListener(t, fn) { (this.listeners[t] ||= []).push(fn); }
  remove() {
    if (this.parent) this.parent.children =
      this.parent.children.filter((c) => c !== this);
  }
  contains(el) { return el === this ||
    this.children.some((c) => c.contains && c.contains(el)); }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  querySelectorAll(sel) {
    const out = [];
    const match = (el) => sel.split(",").some((part) => {
      part = part.trim();
      if (part.startsWith(".")) return part.slice(1).split(".")
        .every((c) => el._classes.has(c) ||
          (el.className || "").split(" ").includes(c));
      const m = /^\[data-section="([^"]+)"\]$/.exec(part);
      if (m) return el.dataset.section === m[1];
      return el.tagName === part.toUpperCase();
    });
    const walk = (el) => { for (const c of el.children) {
      if (match(c)) out.push(c); walk(c); } };
    walk(this); return out;
  }
  getBoundingClientRect() {
    return { left: 0, top: 0, width: 100, height: 100, right: 100, bottom: 100 };
  }
  focus() { this.focused = true; }
  async fire(type, ev) {
    const e = { preventDefault() {}, target: this, ...ev };
    for (const fn of this.listeners[type] || []) await fn(e);
    await flush();
  }
}

function loadHome(seed) {
  const store = JSON.parse(JSON.stringify(seed || {}));
  const calls = { actions: [], search: [], open: [], sendMessage: [],
    tabsQuery: 0, topSites: 0, history: 0, fetch: [] };
  const byId = {};
  const html = read("home/home.html");
  for (const m of html.matchAll(/ id="([^"]+)"/g)) {
    const el = new El("div"); el.id = m[1]; byId[m[1]] = el;
  }
  for (const id of ["weather-card", "weather-pill", "weather-on",
      "np-seek-row", "tile-dots", "sheet-backdrop", "tile-menu",
      "np-queue"]) byId[id].hidden = true;
  const badge = byId["shield-active"];
  badge.appendChild(new El("span")); badge.appendChild(new El("span"));
  const sectionsWrap = byId["sections"];
  const sectionEls = {};
  for (const id of ["shortcuts", "weather", "nowPlaying", "focus",
      "shield", "jump", "topSites"]) {
    const sec = new El("section"); sec.dataset.section = id;
    sec.className = "home-section";
    if (id === "jump" || id === "topSites") sec.hidden = true;
    sectionEls[id] = sec; sectionsWrap.appendChild(sec);
  }
  /* No Private/Tor/Burn footer on Home (Qasim handover #11:
     toolbar/menu own those); derive any footer actions from the
     real html so a re-added footer is exercised, not invented. */
  const footerBtns = [...html.matchAll(/data-home-action="([^"]+)"/g)]
    .map((m) => { const b = new El("button");
      b.dataset.homeAction = m[1]; return b; });
  const docListeners = {};
  const document = {
    body: new El("body"), documentElement: new El("html"),
    getElementById: (id) => byId[id] || (byId[id] = new El("div")),
    createElement: (tag) => new El(tag),
    querySelector: (sel) => {
      const m = /\[data-section="([^"]+)"\]/.exec(sel);
      return m ? sectionEls[m[1]] : null;
    },
    querySelectorAll: (sel) => {
      if (sel === "[data-home-action]") return footerBtns;
      if (sel === ".home-section") return Object.values(sectionEls);
      if (sel.includes(".tile")) return byId["tiles"].children;
      if (sel.includes(".drop-")) return Object.values(sectionEls);
      return [];
    },
    addEventListener: (t, fn) => { (docListeners[t] ||= []).push(fn); },
    dispatchEvent: (ev) => {
      (docListeners[ev.type] || []).forEach((fn) => fn(ev)); return true;
    },
  };
  const changeListeners = [];
  const browser = {
    storage: {
      local: {
        get: async (keys) => {
          const out = {};
          for (const k of [].concat(keys))
            if (k in store) out[k] = JSON.parse(JSON.stringify(store[k]));
          return out;
        },
        set: async (bag) => {
          const changes = {};
          for (const [k, v] of Object.entries(bag)) {
            changes[k] = { newValue: v };
            store[k] = JSON.parse(JSON.stringify(v));
            if (k === "oxideHomeAction") calls.actions.push(v);
          }
          queueMicrotask(() =>
            changeListeners.forEach((fn) => fn(changes)));
        },
        remove: async (keys) => { [].concat(keys)
          .forEach((k) => delete store[k]); },
      },
      onChanged: { addListener: (fn) => changeListeners.push(fn) },
    },
    runtime: { sendMessage: async (ext, msg) => {
      calls.sendMessage.push([ext, msg]);
      if (msg.type === "oxide-shield-totals")
        return { blocked: 1234, upgraded: 5, cookies: 67 };
      return true;
    } },
    tabs: { query: async () => { calls.tabsQuery++;
      return [{ active: false, incognito: false,
        url: "https://tor-only.example/", title: "Tor tab",
        lastAccessed: 9 }]; } },
    topSites: { get: async () => { calls.topSites++; return [
      { title: "YouTube", url: "https://www.youtube.com/" },
      { title: "Other", url: "https://other.example/",
        favicon: "data:image/png;base64,AA==" },
      { title: "Other again", url: "https://other.example/x" },
    ]; } },
    history: { search: async () => { calls.history++; return []; } },
    search: { search: async (opts) => { calls.search.push(opts); } },
  };
  const location = { href: "" };
  const fetchStub = async (url) => {
    calls.fetch.push(String(url));
    const body = String(url).includes("geocoding")
      ? { results: [{ name: "Testville", admin1: "Testland",
          country: "Testia", latitude: 1, longitude: 2 }] }
      : { current: { time: "2026-12-27T10:00", temperature_2m: 21.4,
            weather_code: 0, is_day: 1 },
          daily: { temperature_2m_max: [25], temperature_2m_min: [15] },
          hourly: { time: ["2026-12-27T09:00", "2026-12-27T10:00",
              "2026-12-27T11:00", "2026-12-27T12:00",
              "2026-12-27T13:00", "2026-12-27T14:00"],
            temperature_2m: [18, 21, 23, 24, 25, 24] } };
    return { ok: true, text: async () => JSON.stringify(body) };
  };
  const sandbox = {
    console, document, browser, location, fetch: fetchStub, URL,
    AbortController, TextDecoder,
    CustomEvent: class { constructor(type, init) {
      this.type = type; this.detail = init && init.detail; } },
    innerWidth: 1200, innerHeight: 900,
    setInterval: () => 0, setTimeout, clearTimeout,
    localStorage: { getItem: () => null, setItem() {}, removeItem() {} },
  };
  sandbox.window = { open: (u, t) => calls.open.push([u, t]),
    /* Native chrome marked this Home (frame script): shortcut
       edit/remove/add delegate to the native form instead of the
       in-page fallback sheet, so the tile list is not mutated. */
    __oxideNativeHome: true };
  vm.createContext(sandbox);
  vm.runInContext(read("home/home.js"), sandbox);
  return { store, calls, byId, sectionEls, footerBtns, browser,
    location, sandbox };
}
const actionsOf = (h) => h.calls.actions.map((a) => a.action);

async function main() {
  const today = new Date();
  const day = today.getFullYear() + "-" +
    String(today.getMonth() + 1).padStart(2, "0") + "-" +
    String(today.getDate()).padStart(2, "0");
  const prefs = {
    name: "Sam", shieldOn: false, engine: "DuckDuckGo",
    searchTemplate: "https://duckduckgo.com/?q=%s",
    shortcuts: [["YouTube", "https://www.youtube.com", "youtube"],
      ["GitHub", "https://github.com", "github"],
      ["Example", "https://example.com", null]],
    jumpTabs: [{ title: "News", host: "news.example",
      url: "https://news.example/a" }],
    nowPlaying: { title: "Song", artist: "Artist",
      host: "music.example", url: "https://music.example/",
      artwork: "", muted: false, paused: false,
      position: 30, duration: 120, canPrev: true, canNext: false },
    mediaQueue: [{ title: "Song", host: "music.example",
      url: "https://music.example/" }],
  };
  const h = loadHome({
    oxideHomePrefs: prefs,
    oxideWeatherCity: "Testville", oxideWeatherLat: 1,
    oxideWeatherLon: 2, oxideWeatherFetchedAt: Date.now(),
    oxideWeatherCache: { tempC: 21.4, condition: "Clear sky", code: 0,
      highC: 25, lowC: 15, isNight: false, city: "Testville",
      hourly: [["Now", 21], ["11:00", 23]] },
    oxideFocusDay: day, oxideFocusSeconds: 0, oxideFocusGoal: 60,
    oxideFocusRunningSince: Date.now() - 3600 * 1000,
    oxideWallpaperPhoto: "data:image/jpeg;base64,PHOTO",
  });
  await flush();
  const $ = (id) => h.byId[id];

  check("clock/greeting name/shield chip from prefs",
    /^\d{2}:\d{2}$/.test($("clock").textContent) &&
    $("greeting").textContent.endsWith(", Sam") &&
    $("shield-chip-text").textContent === "Shield off");
  check("weather cached render, no refetch while fresh",
    $("weather-temp").textContent === "21°" &&
    $("weather-pill-text").textContent === "21°" &&
    h.calls.fetch.length === 0);
  check("shield stats via external totals message, formatted",
    $("shield-blocked").textContent === "1,234" &&
    $("shield-upgraded").textContent === "5" &&
    $("shield-cookies").textContent === "67" &&
    h.calls.sendMessage.some(([e, m]) => e === "shield@oxide.orin" &&
      m.type === "oxide-shield-totals"));
  check("now playing render: artist, seek, prev on / next off",
    $("np-title").textContent === "Song" &&
    $("np-host").textContent.includes("Artist") &&
    $("np-seek").value === "250" &&
    $("np-prev").disabled === false && $("np-next").disabled === true &&
    $("np-toggle").disabled === false);
  check("jump back in native rows only, tabs.query never used (Tor leak)",
    $("jump-list").children.length === 1 &&
    h.calls.tabsQuery === 0 &&
    !h.sectionEls.jump.hidden);
  check("top sites deduped, shortcut hosts excluded",
    $("top-tiles").children.length === 1 &&
    $("top-tiles").children[0].href === "https://other.example/" &&
    !h.sectionEls.topSites.hidden);
  check("focus running render percent/goal",
    $("focus-percent").textContent === "100%" &&
    $("focus-state").textContent === "Deep work session");

  /* actions: every button emits its native action with a unique id */
  await $("customize").fire("click");
  for (const b of h.footerBtns) await b.fire("click");
  await $("shield-card").fire("click");
  await $("np-toggle").fire("click");
  await $("np-prev").fire("click");
  await $("np-art").fire("click");
  await $("np-queue-btn").fire("click");
  const queueRow = $("np-queue").children.find((c) =>
    (c.className || "").includes("q-row"));
  await queueRow.fire("click");
  await $("jump-list").children[0].fire("click");
  $("np-seek").value = "500";
  await $("np-seek").fire("change");
  const panel = h.sandbox.document.body.children.find((c) =>
    c.id === "customize-panel");
  check("customize tune opens in-page panel (not dead native action)",
    !!panel && !panel.hidden &&
    panel.children.some((c) => c.id === "cp-widgets" &&
      c.children.length === 7) &&
    panel.children.some((c) => c.id === "cp-wallpapers" &&
      c.children.length === 10));
  check("no footer actions; shield/NP/queue/jump/seek wired",
    h.footerBtns.length === 0 &&
    JSON.stringify(actionsOf(h)) === JSON.stringify([
      "open-shield",
      "np-toggle", "np-prev", "np-open",
      "media-tab:https://music.example/",
      "jump-tab:https://news.example/a", "np-seek:0.5"]) &&
    new Set(h.calls.actions.map((a) => a.id)).size ===
      h.calls.actions.length);

  /* shortcut context menu */
  const tile0 = $("tiles").children[0];
  await tile0.fire("contextmenu", { clientX: 10, clientY: 10 });
  const menuLabels = $("tile-menu").children.map((c) => c.textContent);
  check("tile menu labels", JSON.stringify(menuLabels) ===
    JSON.stringify(["Open", "Open in new tab", "Open in Private Tab",
      "Open in Tor Tab", "Edit shortcut", "Remove"]));
  await $("tile-menu").children[2].fire("click");
  await tile0.fire("contextmenu", { clientX: 10, clientY: 10 });
  await $("tile-menu").children[3].fire("click");
  await tile0.fire("contextmenu", { clientX: 10, clientY: 10 });
  await $("tile-menu").children[4].fire("click");
  await tile0.fire("contextmenu", { clientX: 10, clientY: 10 });
  await $("tile-menu").children[5].fire("click");
  check("tile menu private/tor/edit/remove actions",
    actionsOf(h).slice(-4).join("|") ===
    "shortcut-private:https://www.youtube.com/|" +
    "shortcut-tor:https://www.youtube.com/|" +
    "shortcut-edit:https://www.youtube.com/|" +
    "shortcut-remove:https://www.youtube.com/");

  /* tile drag reorder */
  const tiles = $("tiles").children;
  const dt = { data: {}, setData(k, v) { this.data[k] = v; },
    getData(k) { return this.data[k]; } };
  await tiles[0].fire("dragstart", { dataTransfer: dt });
  await tiles[2].fire("dragover", { dataTransfer: dt, clientX: 90 });
  await tiles[2].fire("drop", { dataTransfer: dt });
  check("tile drag reorder emits shortcut-order + re-renders",
    actionsOf(h).at(-1) === 'shortcut-order:["https://github.com/",' +
      '"https://example.com/","https://www.youtube.com/"]' &&
    $("tiles").children[0].dataset.url === "https://github.com/");

  /* search pill */
  $("q").value = "localhost:8080/x";
  await $("search").fire("submit");
  check("search localhost URL", h.location.href ===
    "http://localhost:8080/x");
  $("q").value = "!w cats";
  await $("search").fire("submit");
  check("search bang", h.location.href.includes("wikipedia.org") &&
    h.location.href.includes("cats"));
  $("q").value = "oxide browser";
  await $("search").fire("submit");
  check("search engine via chosen-engine template, no browser.search",
    h.location.href === "https://duckduckgo.com/?q=oxide%20browser" &&
    h.calls.search.length === 0);

  /* prefs update: searchNewTab, wallpaper photo, toggles */
  const setPrefs = async (patch) => {
    Object.assign(prefs, patch);
    await h.browser.storage.local.set(
      { oxideHomePrefs: JSON.parse(JSON.stringify(prefs)) });
    await flush();
  };
  await setPrefs({ searchNewTab: true });
  $("q").value = "new tab query";
  await $("search").fire("submit");
  check("searchNewTab honored", h.calls.open.at(-1)[0] ===
    "https://duckduckgo.com/?q=new%20tab%20query");
  await setPrefs({ wallpaper: "photo" });
  check("photo wallpaper applied from storage",
    String(h.sandbox.document.body.style.backgroundImage)
      .includes("data:image/jpeg;base64,PHOTO"));
  await setPrefs({ wallpaper: "misty_lake" });
  check("android wallpaper applied",
    String(h.sandbox.document.body.style.backgroundImage)
      .includes("wallpapers/wallpaper_misty_lake.jpg"));
  const topBefore = h.calls.topSites + h.calls.history;
  await setPrefs({ showWeather: false, showNowPlaying: false,
    showFocus: false, showShieldStats: false, showJumpBackIn: false,
    showTopSites: false, showShortcuts: false, showSearch: false,
    showClock: false, showGreeting: false, showShield: false });
  check("customize toggles hide every widget",
    h.sectionEls.weather.hidden && h.sectionEls.nowPlaying.hidden &&
    h.sectionEls.focus.hidden && h.sectionEls.shield.hidden &&
    h.sectionEls.jump.hidden && h.sectionEls.topSites.hidden &&
    h.sectionEls.shortcuts.hidden && $("search").hidden &&
    $("clock").hidden && $("greeting").hidden &&
    $("shield-chip").hidden && $("weather-pill").hidden);
  check("top sites/history not read while toggle off",
    h.calls.topSites + h.calls.history === topBefore);
  await setPrefs({ showWeather: true, showNowPlaying: true,
    showFocus: true, showShieldStats: true, showJumpBackIn: true,
    showTopSites: true, showShortcuts: true, showSearch: true,
    showClock: true, showGreeting: true, showShield: true,
    dragRearrange: true });

  /* section drag grips + keyboard reorder */
  const grip = h.sectionEls.shortcuts.querySelector(".grip");
  check("drag grips appear when enabled", !!grip);
  await grip.fire("keydown", { key: "ArrowDown" });
  check("section keyboard reorder emits section-order",
    actionsOf(h).at(-1).startsWith("section-order:") &&
    JSON.parse(actionsOf(h).at(-1).slice(14))[0] === "weather");

  /* focus pause/resume/goal persistence */
  await $("focus-card").fire("click");
  check("focus pause persists seconds, clears running",
    h.store.oxideFocusSeconds >= 3599 &&
    !("oxideFocusRunningSince" in h.store));
  await $("focus-card").fire("click");
  check("focus resume persists runningSince",
    typeof h.store.oxideFocusRunningSince === "number");
  await $("focus-card").fire("contextmenu");
  const goalBtn = $("sheet-body").children[0].children
    .find((b) => b.textContent === "2h");
  await goalBtn.fire("click");
  check("focus goal persists", h.store.oxideFocusGoal === 120);

  /* weather turn off, then typed-city on again (real fetch shape) */
  await $("weather-card").fire("click");
  let sheetBtns = $("sheet-body").children.at(-1).children;
  const offBtn = sheetBtns.find((b) =>
    b.textContent === "Turn off weather");
  check("weather turn-off offered", !!offBtn);
  await offBtn.fire("click");
  check("weather off clears stored city + honest off state",
    !("oxideWeatherCity" in h.store) &&
    $("weather-off").hidden === false &&
    $("weather-pill-text").textContent === "--°");
  await $("weather-pill").fire("click");
  const input = $("sheet-body").children[0];
  input.value = "Testville";
  sheetBtns = $("sheet-body").children.at(-1).children;
  await sheetBtns.find((b) => b.textContent === "Search").fire("click");
  const cityBtn = $("sheet-body").children[2].children[0];
  check("weather geocoding results listed",
    !!cityBtn && cityBtn.textContent.includes("Testville"));
  await cityBtn.fire("click");
  check("weather typed city saved + forecast rendered",
    h.store.oxideWeatherCity === "Testville" &&
    $("weather-temp").textContent === "21°" &&
    h.calls.fetch.some((u) => u.includes("geocoding-api.open-meteo")) &&
    h.calls.fetch.some((u) => u.includes("api.open-meteo.com")));

  /* shortcut paging: 9 tiles, 2 rows -> 2 pages, dots navigate */
  await setPrefs({ shortcuts: Array.from({ length: 9 }, (_, i) =>
    ["S" + i, "https://s" + i + ".example", null]) });
  check("shortcut paging dots", $("tile-dots").children.length === 2 &&
    !$("tile-dots").hidden && $("tiles").children.length === 8);
  await $("tile-dots").children[1].fire("click");
  check("shortcut page 2 has last tile + Add",
    $("tiles").children.length === 2 &&
    $("tiles").children[0].dataset.url === "https://s8.example/");
  await setPrefs({ clockFormat: "12" });
  check("12-hour clock format", !/^(1[3-9]|2[0-3]):/.test(
    $("clock").textContent));

  /* empty shortcuts honest + Add wired */
  await setPrefs({ shortcuts: [] });
  check("zero shortcuts renders only Add",
    $("tiles").children.length === 1 &&
    $("tiles").children[0].className.includes("add"));
  await $("tiles").children[0].fire("click");
  check("add shortcut action", actionsOf(h).at(-1) === "add-shortcut");

  /* focus across midnight keeps running */
  const yesterday = new Date(Date.now() - 86400000);
  const yDay = yesterday.getFullYear() + "-" +
    String(yesterday.getMonth() + 1).padStart(2, "0") + "-" +
    String(yesterday.getDate()).padStart(2, "0");
  const midnight = new Date(); midnight.setHours(0, 0, 0, 0);
  const h2 = loadHome({ oxideHomePrefs: { shortcuts: [] },
    oxideFocusDay: yDay, oxideFocusSeconds: 7200,
    oxideFocusRunningSince: midnight.getTime() - 3600000,
    oxideFocusGoal: 180 });
  await flush();
  check("focus session survives midnight, counts from midnight",
    h2.store.oxideFocusRunningSince >= midnight.getTime() &&
    h2.byId["focus-state"].textContent === "Deep work session" &&
    h2.store.oxideFocusDay === day);

  /* weather widget off at boot: no network fetch */
  const h3 = loadHome({
    oxideHomePrefs: { shortcuts: [], showWeather: false,
      showTopSites: false },
    oxideWeatherCity: "Testville", oxideWeatherLat: 1,
    oxideWeatherLon: 2, oxideWeatherFetchedAt: 0 });
  await flush();
  check("empty now playing honest + controls disabled",
    h3.byId["np-title"].textContent === "Nothing playing" &&
    h3.byId["np-toggle"].disabled === true &&
    h3.byId["np-prev"].disabled === true);
  check("weather off toggle: no fetch, no history read",
    h3.calls.fetch.length === 0 && h3.calls.history === 0 &&
    h3.calls.topSites === 0 && h3.sectionEls.weather.hidden);

  /* stale weather cache refetches and re-renders */
  const h4 = loadHome({ oxideHomePrefs: { shortcuts: [] },
    oxideWeatherCity: "Testville", oxideWeatherLat: 1,
    oxideWeatherLon: 2, oxideWeatherFetchedAt: 0,
    oxideWeatherCache: { tempC: 5, condition: "Rain", code: 61,
      highC: 8, lowC: 2, isNight: false, city: "Testville",
      hourly: [["Now", 5], ["11:00", 6]] } });
  await flush();
  check("stale weather refetched from Open-Meteo",
    h4.calls.fetch.some((u) => u.includes("api.open-meteo.com")) &&
    h4.byId["weather-temp"].textContent === "21°" &&
    h4.store.oxideWeatherFetchedAt > 0);

  /* ---- contract: home.js actions <-> native handler ---- */
  const homeJs = read("home/home.js");
  const native = read("build/autoconfig/oxide-native.js");
  const handler = native.slice(native.indexOf("function handleHomeAction"),
    native.indexOf("async function pollHomeAction"));
  const emitted = new Set();
  for (const m of homeJs.matchAll(/homeAction\("([^"]+)"/g))
    emitted.add(m[1]);
  for (const m of read("home/home.html")
      .matchAll(/data-home-action="([^"]+)"/g)) emitted.add(m[1]);
  const unhandled = [...emitted].filter((a) => {
    const base = a.endsWith(":") ? a : a;
    return !handler.includes('"' + base + '"') &&
      !handler.includes('startsWith("' + base + '")');
  });
  check("every emitted home action handled natively (" +
    [...emitted].join(",") + ")", unhandled.length === 0);
  const payloadKeys = new Set();
  const prefsFn = native.slice(native.indexOf("function homePrefs()"),
    native.indexOf("function probeHomeMedia"));
  for (const m of prefsFn.matchAll(/^ {6}([A-Za-z]+):/gm))
    payloadKeys.add(m[1]);
  for (const m of native.matchAll(/p\.(nowPlaying|mediaQueue|jumpTabs|theme) =/g))
    payloadKeys.add(m[1]);
  const readKeys = new Set([...homeJs.matchAll(/homePrefs\.([A-Za-z]+)/g)]
    .map((m) => m[1]));
  const fallbackKeys = new Set(["accentHex", "shieldStats", "topSites"]);
  const missing = [...readKeys].filter((k) =>
    !payloadKeys.has(k) && !fallbackKeys.has(k));
  check("every homePrefs key supplied by native payload (missing: " +
    missing.join(",") + ")", missing.length === 0);
  const togglePrefs = ["showClock", "showShortcuts", "showSearch",
    "showGreeting", "showShield", "showNowPlaying", "showWeather",
    "showFocus", "showShieldStats", "showJumpBackIn", "showTopSites",
    "dragRearrange"];
  check("customize toggle pref for every widget",
    togglePrefs.every((k) =>
      native.includes('"oxide.home.' + k + '"')));

  /* ---- shield totals: load race, cookies count, onion/private ---- */
  {
    const listeners = { before: [], headers: [], created: [],
      external: [] };
    let resolveGet;
    const shieldStore = { oxideShieldTotals:
      { blocked: 10, upgraded: 1, cookies: 2 } };
    const browser = {
      storage: { local: {
        get: (keys) => new Promise((res) => {
          resolveGet = () => { const out = {};
            for (const k of [].concat(keys))
              if (k in shieldStore) out[k] = shieldStore[k];
            res(out); };
        }),
        set: async (bag) => Object.assign(shieldStore, bag),
      }, onChanged: { addListener() {} } },
      webRequest: {
        onBeforeRequest: { addListener: (fn) => listeners.before.push(fn) },
        onHeadersReceived: { addListener: (fn) =>
          listeners.headers.push(fn) },
        onBeforeSendHeaders: { addListener() {} },
      },
      tabs: { onRemoved: { addListener() {} },
        onCreated: { addListener: (fn) => listeners.created.push(fn) },
        onUpdated: { addListener() {} },
        query: async () => [] },
      runtime: { onMessage: { addListener() {} },
        onMessageExternal: { addListener: (fn) =>
          listeners.external.push(fn) },
        sendMessage: async () => true },
      alarms: { create() {}, onAlarm: { addListener() {} } },
    };
    const sandbox = { console, browser, URL, setInterval: () => 0,
      setTimeout, clearTimeout, fetch: async () => { throw new Error("off"); } };
    vm.createContext(sandbox);
    vm.runInContext(read("shield/background.js"), sandbox);
    const blockedReq = (tabId, origin) => ({
      tabId, type: "script", originUrl: origin,
      url: "https://ads.doubleclick.net/x.js" });
    /* bump BEFORE stored totals finish loading */
    listeners.before[0](blockedReq(1, "https://example.com/"));
    resolveGet(); await flush();
    if (resolveGet) { /* filter-cache get */ }
    let totals = await listeners.external[0](
      { type: "oxide-shield-totals" }, { id: "home@oxide.orin" });
    check("shield totals load race keeps stored + early bump",
      totals.blocked === 11 && totals.cookies === 2);
    listeners.headers[0]({ tabId: 1,
      originUrl: "https://example.com/",
      url: "https://tracker.example/pixel",
      responseHeaders: [{ name: "Set-Cookie", value: "a=1" },
        { name: "set-cookie", value: "b=2" },
        { name: "Set-Cookie", value: "c=3" },
        { name: "Content-Type", value: "text/html" }] });
    listeners.before[0](blockedReq(2, "https://secret.onion/"));
    listeners.created[0]({ id: 3, incognito: true });
    listeners.before[0](blockedReq(3, "https://example.com/"));
    totals = await listeners.external[0](
      { type: "oxide-shield-totals" }, { id: "home@oxide.orin" });
    check("cookies counted per cookie; onion/private never in totals",
      totals.cookies === 5 && totals.blocked === 11);
    const denied = await listeners.external[0](
      { type: "oxide-shield-totals" }, { id: "evil@example" });
    check("shield totals sender whitelist", denied === undefined);
  }

  /* ---- home/background cross-extension contract ---- */
  {
    let listener; const store = {};
    const browser = {
      browserAction: { onClicked: { addListener() {} } },
      tabs: { update() {} }, runtime: {
        getURL: (p) => p,
        onMessageExternal: { addListener: (fn) => { listener = fn; } } },
      storage: { local: {
        get: async (k) => ({ [k]: store[k] }),
        set: async (bag) => Object.assign(store, bag) } },
    };
    const sandbox = { console, browser, URL };
    vm.createContext(sandbox);
    vm.runInContext(read("home/background.js"), sandbox);
    await listener({ type: "oxide-apply", scope: "home", values: {
      wallpaper: "misty_lake",
      searchTemplate: "https://example.com/?q=%s",
      showFocus: false, name: "Sam",
      shortcuts: [["Ok", "https://ok.example"],
        ["Bad", "javascript:alert(1)"]] } },
      { id: "settings@oxide.orin" });
    const p = store.oxideHomePrefs || {};
    check("home background accepts real wallpaper/template/toggles, " +
      "filters bad shortcuts",
      p.wallpaper === "misty_lake" &&
      p.searchTemplate === "https://example.com/?q=%s" &&
      p.showFocus === false && p.name === "Sam" &&
      p.shortcuts.length === 1);
    await listener({ type: "oxide-apply", scope: "home",
      values: { wallpaper: "none" } }, { id: "evil@example" });
    check("home background sender whitelist",
      store.oxideHomePrefs.wallpaper === "misty_lake");
  }

  /* ---- customize panel: toggle / wallpaper / reorder persist ---- */
  {
    const panel = h.sandbox.document.body.children.find((c) =>
      c.id === "customize-panel");
    const widgets = panel.children.find((c) => c.id === "cp-widgets");
    const weatherRow = widgets.children.find((r) =>
      r.dataset.section === "weather");
    const sw = weatherRow.children.at(-1);
    sw.checked = false;
    await sw.fire("change");
    check("panel widget toggle hides section + persists + native sync",
      h.sectionEls.weather.hidden &&
      h.store.oxideHomePrefs.showWeather === false &&
      actionsOf(h).at(-1) === 'home-prefs:{"showWeather":false}');
    const grid = panel.children.find((c) => c.id === "cp-wallpapers");
    await grid.children[1].fire("click"); // Misty Lake
    check("panel wallpaper applies + persists + native sync",
      String(h.sandbox.document.body.style.backgroundImage)
        .includes("wallpaper_misty_lake.jpg") &&
      h.store.oxideHomePrefs.wallpaper === "misty_lake" &&
      actionsOf(h).at(-1) === 'home-prefs:{"wallpaper":"misty_lake"}');
    const firstRow = panel.children.find((c) => c.id === "cp-widgets")
      .children[0];
    await firstRow.children[3].fire("click"); // move down
    check("panel reorder emits section-order",
      actionsOf(h).at(-1).startsWith("section-order:"));
    await $("customize").fire("click");
    check("customize tune toggles panel closed", panel.hidden);
  }

  console.log(`\nhome-wiring: ${pass}/${pass + fail}`);
  process.exit(fail ? 1 : 0);
}
main().catch((e) => { console.error(e); process.exit(1); });

