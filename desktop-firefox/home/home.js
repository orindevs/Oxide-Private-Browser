"use strict";
/* Oxide Home — Android Home widgets on desktop, real data only.
   Shortcuts/search/clock as before; weather is opt-in (typed city,
   Open-Meteo, no location ever), Focus is a local timer, Now Playing
   is real tab media (native feed, never Private/Tor), Shield stats
   are the Shield slice's real cumulative counts (no ads/trackers
   split — desktop has no such source), Jump back in is other open
   tabs, Top Sites is the browser's own top-sites list. */
const DEFAULT_SITES = [
  ["YouTube", "https://www.youtube.com", "youtube"],
  ["GitHub", "https://github.com", "github"],
  ["X", "https://x.com", "x"],
  ["Figma", "https://www.figma.com", "figma"],
  ["Reddit", "https://www.reddit.com", "reddit"],
  ["Twitch", "https://www.twitch.tv", "twitch"],
  ["Notion", "https://www.notion.so", "notion"],
  ["Linear", "https://linear.app", "linear"],
];
const KNOWN_ICONS = new Set(DEFAULT_SITES.map((s) => s[2]));
const $ = (id) => document.getElementById(id);
let homePrefs = {};
let pendingLocalPrefs = {}; // Customize choices native must not revert
const hasBrowser = typeof browser !== "undefined" && !!browser.storage;
/* Clock/greeting FIRST (Qasim PC: "--:--", no greeting). tick is a
   hoisted declaration below; calling it before any widget wiring
   means a throw in a later top-level listener/renderer (e.g. a
   packaged home.html/home.js mismatch) can never strand the
   placeholders. The old packaged boot ran renderTiles/
   renderWeather/renderNowPlaying before tick with no guard. */
let clockStarted = false;
try {
  tick();
  setInterval(tick, 10000);
  clockStarted = true;
} catch { /* boot below retries */ }

function validSites(list) {
  if (!Array.isArray(list)) return null;
  if (!list.length) return []; // user removed every shortcut: honest empty
  const out = [];
  for (const item of list.slice(0, 16)) {
    if (!Array.isArray(item)) continue;
    const [name, url, icon] = item;
    try {
      const u = new URL(url);
      if (u.protocol !== "https:" && u.protocol !== "http:") continue;
      u.username = ""; u.password = "";
      if (u.href.length > 4096) continue;
      out.push([String(name || u.hostname).slice(0, 40),
        u.href,
        KNOWN_ICONS.has(icon) ? icon : null]);
    } catch { /* skip invalid stored shortcut */ }
  }
  return out.length ? out : null; // all-invalid stored list: keep defaults
}

/* ---------- storage (extension storage, localStorage preview) --- */
const store = {
  async get(keys) {
    if (hasBrowser) return browser.storage.local.get(keys);
    const out = {};
    for (const k of keys) {
      try { out[k] = JSON.parse(localStorage.getItem("oxide-home:" + k)); }
      catch { out[k] = null; }
    }
    return out;
  },
  async set(bag) {
    if (hasBrowser) return browser.storage.local.set(bag);
    for (const [k, v] of Object.entries(bag))
      localStorage.setItem("oxide-home:" + k, JSON.stringify(v));
  },
  async remove(keys) {
    if (hasBrowser) return browser.storage.local.remove(keys);
    for (const k of keys) localStorage.removeItem("oxide-home:" + k);
  },
};

/* Real actions run in privileged chrome via storage poll + event. */
let homeActionSeq = 0;
function homeAction(action) {
  const ts = Date.now();
  const id = ts + "-" + (++homeActionSeq);
  if (hasBrowser) {
    browser.storage.local.set({ oxideHomeAction:
      { action, ts, id } }).catch(() => {});
  }
  document.dispatchEvent(new CustomEvent("oxide-home-action",
    { detail: { action, ts, id } }));
}
$("customize").addEventListener("click", () => toggleCustomizePanel());
function openShieldFromHome() {
  homeAction("open-shield");
  // Fallback if the native bridge missed the click: ask the
  // Settings slice to navigate this tab to Shield (native then
  // intercepts it). Skipped when native already switched tabs
  // (this Home tab is then hidden), so no duplicate Shield tab.
  setTimeout(() => {
    if (document.hidden || !hasBrowser) return;
    try {
      browser.runtime.sendMessage("settings@oxide.orin",
        { type: "oxide-open", hash: "privacy/shield" })
        .catch(() => {});
    } catch { /* native path only */ }
  }, 900);
}
$("shield-chip").addEventListener("click", openShieldFromHome);

/* ---------- shortcuts: paging + context menu ---------- */
let tileRows = 2, tilePage = 0, currentSites = DEFAULT_SITES;
let tileDraggedAt = 0;
function tileIcon(name, url, icon, favicon) {
  const box = document.createElement("span");
  box.className = "tile-icon";
  const initial = () => {
    const chip = document.createElement("span");
    chip.className = "initial";
    chip.textContent = (name || "?").trim().charAt(0).toUpperCase() || "?";
    box.replaceChildren(chip);
  };
  const img = document.createElement("img");
  img.alt = "";
  img.addEventListener("error", initial);
  if (icon && /^[a-z0-9-]+$/i.test(icon))
    img.src = "shortcuts/" + icon + ".svg";
  else if (/^data:image\//i.test(favicon || "")) img.src = favicon;
  else {
    try {
      const u = new URL(url);
      if (!/^https?:$/.test(u.protocol) ||
          u.hostname.toLowerCase().endsWith(".onion")) {
        initial(); return box;
      }
      img.src = u.origin + "/favicon.ico";
    } catch { initial(); return box; }
  }
  box.appendChild(img);
  return box;
}
let lastTilesKey = "";
const tileCols = () => (typeof matchMedia === "function" &&
  matchMedia("(min-width: 760px)").matches ? 9 : 4);
function renderTiles(sites, force) {
  const key = JSON.stringify([sites, tileRows, tilePage, tileCols()]);
  if (!force && key === lastTilesKey) { currentSites = sites; return; }
  lastTilesKey = key;
  currentSites = sites;
  const perPage = Math.max(1, tileRows) * tileCols();
  const pages = Math.max(1, Math.ceil((sites.length + 1) / perPage));
  tilePage = Math.min(tilePage, pages - 1);
  const tiles = $("tiles");
  tiles.textContent = "";
  const start = tilePage * perPage;
  for (const [name, url, icon] of sites.slice(start, start + perPage)) {
    const a = document.createElement("a");
    a.className = "tile";
    a.href = url;
    a.title = name + " — " + url;
    if (icon) a.dataset.icon = icon;
    a.appendChild(tileIcon(name, url, icon));
    const label = document.createElement("span");
    label.className = "label";
    label.textContent = name;
    a.appendChild(label);
    const pencil = document.createElement("button");
    pencil.type = "button"; pencil.className = "tile-edit";
    pencil.setAttribute("aria-label", "Edit " + name + " shortcut");
    pencil.innerHTML = '<svg viewBox="0 0 24 24" fill="none" ' +
      'stroke="currentColor" stroke-width="2" stroke-linecap="round" ' +
      'stroke-linejoin="round" aria-hidden="true">' +
      '<path d="M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z"/></svg>';
    pencil.addEventListener("click", (e) => {
      e.preventDefault(); e.stopPropagation();
      const r = a.getBoundingClientRect();
      showTileMenu(r.left, r.bottom + 4, name, url);
    });
    a.appendChild(pencil);
    a.addEventListener("contextmenu", (e) => {
      e.preventDefault();
      showTileMenu(e.clientX, e.clientY, name, url);
    });
    /* Drag to reorder (persisted via native, the shortcut source).
       A plain click still opens; the click after a drag is eaten. */
    a.draggable = true;
    a.dataset.url = url;
    a.addEventListener("dragstart", (e) => {
      a.classList.add("dragging");
      e.dataTransfer.setData("text/plain", url);
      e.dataTransfer.effectAllowed = "move";
    });
    a.addEventListener("dragend", () => {
      a.classList.remove("dragging");
      document.querySelectorAll(".tile.drop-before,.tile.drop-after")
        .forEach((el) => el.classList.remove("drop-before", "drop-after"));
      setTimeout(() => { tileDraggedAt = 0; }, 0);
    });
    a.addEventListener("dragover", (e) => {
      e.preventDefault();
      const r = a.getBoundingClientRect();
      const after = e.clientX > r.left + r.width / 2;
      a.classList.toggle("drop-after", after);
      a.classList.toggle("drop-before", !after);
    });
    a.addEventListener("dragleave", () =>
      a.classList.remove("drop-before", "drop-after"));
    a.addEventListener("drop", (e) => {
      e.preventDefault();
      const dragged = e.dataTransfer.getData("text/plain");
      const after = a.classList.contains("drop-after");
      a.classList.remove("drop-before", "drop-after");
      if (!dragged || dragged === url) return;
      tileDraggedAt = Date.now();
      const order = currentSites.map((t) => t[1]).filter((u) => u !== dragged);
      order.splice(order.indexOf(url) + (after ? 1 : 0), 0, dragged);
      const byUrl = new Map(currentSites.map((t) => [t[1], t]));
      renderTiles(order.map((u) => byUrl.get(u)), true);
      homeAction("shortcut-order:" + JSON.stringify(order));
    });
    a.addEventListener("click", (e) => {
      if (Date.now() - tileDraggedAt < 400) e.preventDefault();
    });
    tiles.appendChild(a);
  }
  if (sites.length - start < perPage) { /* Add after last, next page if full */
    const add = document.createElement("button");
    add.type = "button";
    add.className = "tile add";
    add.setAttribute("aria-label", "Add shortcut");
    add.innerHTML = '<span class="tile-icon"><svg viewBox="0 0 24 24" fill="none" ' +
      'stroke-width="2" stroke-linecap="round" aria-hidden="true">' +
      '<path d="M12 5v14M5 12h14"/></svg></span><span class="label">Add</span>';
    add.addEventListener("click", () => addShortcut());
    tiles.appendChild(add);
  }
  const dots = $("tile-dots");
  dots.hidden = pages <= 1;
  dots.textContent = "";
  for (let i = 0; i < pages; i++) {
    const d = document.createElement("button");
    d.type = "button";
    d.className = i === tilePage ? "on" : "";
    d.setAttribute("aria-label", "Shortcuts page " + (i + 1));
    d.addEventListener("click", () => { tilePage = i; renderTiles(currentSites, true); });
    dots.appendChild(d);
  }
}
function showTileMenu(x, y, name, url) {
  const menu = $("tile-menu");
  menu.textContent = "";
  const items = [
    ["Open", () => { location.href = url; }],
    ["Open in new tab", () => window.open(url, "_blank")],
    ["Open in Private Tab", () => homeAction("shortcut-private:" + url)],
    ["Open in Tor Tab", () => homeAction("shortcut-tor:" + url)],
    ["Edit shortcut", () => editShortcut(name, url)],
    ["Remove", () => removeShortcut(url), "danger"],
  ];
  for (const [label, fn, cls] of items) {
    const b = document.createElement("button");
    b.type = "button";
    b.setAttribute("role", "menuitem");
    if (cls) b.className = cls;
    b.textContent = label;
    b.addEventListener("click", () => { menu.hidden = true; fn(); });
    menu.appendChild(b);
  }
  menu.hidden = false;
  menu.style.left = Math.min(x, innerWidth - 236) + "px";
  menu.style.top = Math.min(y, innerHeight - menu.offsetHeight - 12) + "px";
}
document.addEventListener("click", (e) => {
  if (!$("tile-menu").contains(e.target)) $("tile-menu").hidden = true;
});
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") { $("tile-menu").hidden = true; closeSheet();
    closeCustomizePanel(); }
});

/* Tab favicon (item 6): the <link rel=icon> in home.html is the
   source; re-assert it in case a native frame pass or a stale
   packaged home.html dropped it. about:home tabs that never load
   this document still need the native tab-icon patch (report). */
try {
  if (!document.querySelector('link[rel~="icon"]')) {
    const l = document.createElement("link");
    l.rel = "icon"; l.type = "image/svg+xml"; l.href = "oxide-logo.svg";
    document.head.appendChild(l);
  }
} catch { /* favicon only */ }

/* Home right-click (item 7): Brave/Chrome new-tab pattern. Tiles
   and Focus keep their own menus; text fields keep the native
   menu (paste/spellcheck). Everything else on Home gets this. */
function showHomeMenu(x, y) {
  const menu = $("tile-menu");
  menu.textContent = "";
  const items = [
    ["Customize Home\u2026", () => toggleCustomizePanel()],
    ["Add shortcut\u2026", () => addShortcut()],
    ["Change wallpaper\u2026", () => {
      if (!customizePanel || customizePanel.hidden) toggleCustomizePanel();
      const wp = customizePanel &&
        customizePanel.querySelector(".cp-wallpapers");
      if (wp) wp.scrollIntoView({ block: "center" });
    }],
    ["Oxide Shield settings", () => openShieldFromHome()],
    ["Refresh widgets", () => { tick(); loadShieldStats();
      loadJump(); loadTopSites(); loadWeather().catch(() => {});
      loadFocus().catch(() => {}); }],
  ];
  for (const [label, fn] of items) {
    const b = document.createElement("button");
    b.type = "button"; b.setAttribute("role", "menuitem");
    b.textContent = label;
    b.addEventListener("click", () => { menu.hidden = true; fn(); });
    menu.appendChild(b);
  }
  menu.hidden = false;
  menu.style.left = Math.max(8, Math.min(x, innerWidth - 236)) + "px";
  menu.style.top = Math.max(8,
    Math.min(y, innerHeight - menu.offsetHeight - 12)) + "px";
}
document.addEventListener("contextmenu", (e) => {
  if (e.target.closest("input,textarea,[contenteditable],.tile," +
      "#focus-card,.tile-menu,.sheet,.customize-panel")) return;
  e.preventDefault();
  showHomeMenu(e.clientX, e.clientY);
});

/* Shortcut add/edit/remove: native chrome owns the canonical
   list (oxide.home.shortcuts) and its form; only when the native
   bridge never marked this document (__oxideNativeHome, set by
   the frame script) do we fall back to an in-page sheet writing
   Home storage, so the button is never dead (items 8/16). */
const nativeBridgeAlive = () => !!window.__oxideNativeHome;
function persistLocalShortcuts(sites) {
  renderTiles(sites, true);
  homePrefs = { ...homePrefs, shortcuts: sites };
  store.set({ oxideShortcuts: sites,
    oxideHomePrefs: { ...homePrefs } }).catch(() => {});
}
function shortcutSheet(title, name, url, save) {
  openSheet(title, "Saved on this device.", (body) => {
    const n = document.createElement("input");
    n.type = "text"; n.placeholder = "Name"; n.value = name || "";
    n.setAttribute("aria-label", "Shortcut name");
    const u = document.createElement("input");
    u.type = "text"; u.placeholder = "https://example.com";
    u.value = url || ""; u.setAttribute("aria-label", "Shortcut address");
    const err = document.createElement("div");
    err.className = "sheet-error";
    const actions = document.createElement("div");
    actions.className = "sheet-actions";
    actions.appendChild(sheetButton("Save", "primary", () => {
      let href = u.value.trim();
      if (!/^https?:\/\//i.test(href)) href = "https://" + href;
      try {
        const parsed = new URL(href);
        if (!parsed.hostname.includes(".")) throw new Error("host");
        save(n.value.trim() || parsed.hostname, parsed.href);
        closeSheet();
      } catch { err.textContent = "Enter a valid web address."; }
    }));
    actions.appendChild(sheetButton("Cancel", "", closeSheet));
    body.append(n, u, err, actions);
    (name ? u : n).focus();
  });
}
function addShortcut() {
  homeAction("add-shortcut");
  if (nativeBridgeAlive()) return;
  shortcutSheet("Add shortcut", "", "", (name, url) =>
    persistLocalShortcuts([...currentSites, [name, url, null]]
      .slice(0, 16)));
}
function editShortcut(name, url) {
  homeAction("shortcut-edit:" + url);
  if (nativeBridgeAlive()) return;
  shortcutSheet("Edit shortcut", name, url, (n2, u2) =>
    persistLocalShortcuts(currentSites.map((s) =>
      s[1] === url ? [n2, u2, s[2] || null] : s)));
}
function removeShortcut(url) {
  homeAction("shortcut-remove:" + url);
  if (nativeBridgeAlive()) return;
  persistLocalShortcuts(currentSites.filter((s) => s[1] !== url));
}

/* ---------- sheet (weather city / focus goal) ---------- */
function openSheet(title, sub, build) {
  $("sheet-title").textContent = title;
  $("sheet-sub").textContent = sub;
  const body = $("sheet-body");
  body.textContent = "";
  build(body);
  $("sheet-backdrop").hidden = false;
}
function closeSheet() { $("sheet-backdrop").hidden = true; }
$("sheet-backdrop").addEventListener("click", (e) => {
  if (e.target === $("sheet-backdrop")) closeSheet();
});
function sheetButton(label, cls, fn) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "btn" + (cls ? " " + cls : "");
  b.textContent = label;
  b.addEventListener("click", fn);
  return b;
}

/* ---------- weather: opt-in typed city, Open-Meteo, no location - */
const WEATHER_ICONS = {
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>',
  moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
  cloud: '<path d="M17.5 19a4.5 4.5 0 1 0-1.41-8.78 6 6 0 1 0-10.4 3.34A3.5 3.5 0 0 0 7 19z"/>',
  cloudSun: '<path d="M12 2v8"/><path d="m4.93 10.93 1.41 1.41"/><path d="M2 18h2"/><path d="M20 18h2"/><path d="M19.07 10.93l-1.41 1.41"/><path d="M22 22H2"/><path d="m8 6 4-4 4 4"/><path d="M16 18a4 4 0 0 0-8 0"/>',
  fog: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M16 17H7"/><path d="M17 21H9"/>',
  drizzle: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M8 19v1"/><path d="M8 14v1"/><path d="M16 19v1"/><path d="M16 14v1"/><path d="M12 21v1"/><path d="M12 16v1"/>',
  rain: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M16 14v6"/><path d="M8 14v6"/><path d="M12 16v6"/>',
  snow: '<path d="M4 14.899A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 2.5 8.242"/><path d="M8 15h.01"/><path d="M8 19h.01"/><path d="M12 17h.01"/><path d="M12 21h.01"/><path d="M16 15h.01"/><path d="M16 19h.01"/>',
  storm: '<path d="M6 16.326A7 7 0 1 1 15.71 8h1.79a4.5 4.5 0 0 1 .5 8.973"/><path d="m13 12-3 5h4l-3 5"/>',
};
function weatherIconName(code, isNight) {
  if (code === 0 || code === 1) return isNight ? "moon" : "sun";
  if (code === 2) return "cloudSun";
  if (code === 3) return "cloud";
  if (code === 45 || code === 48) return "fog";
  if ([51, 53, 55, 56, 57].includes(code)) return "drizzle";
  if ([61, 63, 65, 66, 67, 80, 81, 82].includes(code)) return "rain";
  if ([71, 73, 75, 77, 85, 86].includes(code)) return "snow";
  if ([95, 96, 99].includes(code)) return "storm";
  return isNight ? "moon" : "sun";
}
function conditionLabel(code, isDay) {
  if (code === 0) return isDay ? "Clear sky" : "Clear evening";
  if (code === 1) return "Mostly clear";
  if (code === 2) return "Partly cloudy";
  if (code === 3) return "Overcast";
  if (code === 45 || code === 48) return "Foggy";
  if ([51, 53, 55, 56, 57].includes(code)) return "Drizzle";
  if ([61, 63, 65, 66, 67, 80, 81, 82].includes(code)) return "Rain";
  if ([71, 73, 75, 77, 85, 86].includes(code)) return "Snow";
  if ([95, 96, 99].includes(code)) return "Thunderstorm";
  return "—";
}
function weatherSvg(name) {
  return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" ' +
    'stroke-width="2" stroke-linecap="round" stroke-linejoin="round" ' +
    'aria-hidden="true">' + WEATHER_ICONS[name] + "</svg>";
}
let weather = null; // {tempC,condition,code,highC,lowC,isNight,hourly,city}
let weatherCity = ""; // stored city, even when the fetch failed
function renderWeather() {
  const on = !!weather;
  $("weather-off").hidden = on;
  $("weather-on").hidden = !on;
  const icon = weatherIconName(on ? weather.code : -1, on ? weather.isNight : true);
  $("weather-off-icon").innerHTML = weatherSvg("moon");
  $("weather-pill-icon").innerHTML =
    '<span class="weather-icon">' + weatherSvg(icon) + "</span>";
  $("weather-pill-text").textContent =
    on ? Math.round(weather.tempC) + "°" : "--°";
  $("weather-pill").setAttribute("aria-label", on
    ? "Weather " + Math.round(weather.tempC) + " degrees, " + weather.condition
    : "Weather is off. Add your city.");
  if (!on) return;
  $("weather-on-icon").innerHTML = weatherSvg(icon);
  $("weather-temp").textContent = Math.round(weather.tempC) + "°";
  $("weather-cond").textContent = weather.city
    ? weather.condition + " · " + weather.city : weather.condition;
  $("weather-hl").textContent = "H:" + Math.round(weather.highC) +
    "°  L:" + Math.round(weather.lowC) + "°";
  /* Hourly line chart (Android): smooth ember line + soft fill. */
  const pts = weather.hourly || [];
  const chart = $("weather-chart");
  if (pts.length < 2) { chart.textContent = ""; return; }
  const temps = pts.map((p) => p[1]);
  let lo = Math.min(...temps), hi = Math.max(...temps);
  if (hi - lo < 2) { hi += 1; lo -= 1; }
  const W = 300, H = 52, pad = 5;
  const at = (i) => [pad + (W - pad * 2) * i / (pts.length - 1),
    H - 6 - (H - 16) * (temps[i] - lo) / (hi - lo)];
  let d = "M" + at(0).join(" ");
  for (let i = 0; i < pts.length - 1; i++) {
    const [x1, y1] = at(i), [x2, y2] = at(i + 1);
    d += " Q" + x1 + " " + y1 + " " + ((x1 + x2) / 2) + " " + ((y1 + y2) / 2);
  }
  d += " L" + at(pts.length - 1).join(" ");
  const dots = pts.map((_, i) => {
    const [x, y] = at(i);
    return '<circle cx="' + x + '" cy="' + y + '" r="3" fill="#FFB27A"/>' +
      '<circle cx="' + x + '" cy="' + y + '" r="1.6" fill="#FF6B2B"/>';
  }).join("");
  chart.innerHTML = '<svg viewBox="0 0 ' + W + " " + H +
    '" preserveAspectRatio="none" aria-hidden="true">' +
    '<defs><linearGradient id="wxfill" x1="0" y1="0" x2="0" y2="1">' +
    '<stop offset="0" stop-color="#FF6B2B" stop-opacity=".30"/>' +
    '<stop offset="1" stop-color="#FF6B2B" stop-opacity="0"/></linearGradient></defs>' +
    '<path d="' + d + " L" + (W - pad) + " " + H + " L" + pad + " " + H +
    ' Z" fill="url(#wxfill)"/>' +
    '<path d="' + d + '" fill="none" stroke="#FF6B2B" stroke-width="2" ' +
    'stroke-linecap="round"/>' + dots + "</svg>" +
    '<span class="weather-labels">' + pts.map((p, i) =>
      '<span style="left:calc(' + (i * 100 / (pts.length - 1)) +
      '% - ' + (i === 0 ? 0 : i === pts.length - 1 ? 34 : 17) + 'px)">' +
      (/^(Now|\d{2}:\d{2})$/.test(String(p[0])) ? p[0] : "") +
      "</span>").join("") + "</span>";
}
async function weatherJson(url) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 15000);
  let res;
  try {
    res = await fetch(url, { headers: { Accept: "application/json" },
      credentials: "omit", referrerPolicy: "no-referrer",
      redirect: "error", signal: ctrl.signal });
  } finally { clearTimeout(timer); }
  if (!res.ok) return null;
  let text = "";
  if (res.body && res.body.getReader) {
    const reader = res.body.getReader();
    const dec = new TextDecoder();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      text += dec.decode(value, { stream: true });
      if (text.length > 256 * 1024) {
        try { await reader.cancel(); } catch {}
        return null;
      }
    }
    text += dec.decode();
  } else {
    text = await res.text();
    if (text.length > 256 * 1024) return null;
  }
  return JSON.parse(text);
}
function parseForecast(j, city) {
  try {
    const cur = j.current, daily = j.daily, hourly = j.hourly;
    const times = hourly.time, temps = hourly.temperature_2m;
    let start = times.reduce((acc, t, i) => t <= cur.time ? i : acc, -1);
    if (start < 0) start = 0;
    const points = [];
    for (let i = 0; i < 5 && start + i < times.length; i++)
      points.push([i === 0 ? "Now" : times[start + i].slice(11, 16),
        Number(temps[start + i])]);
    const isDay = Number(cur.is_day) === 1;
    const code = Number(cur.weather_code);
    return { tempC: Number(cur.temperature_2m),
      condition: conditionLabel(code, isDay), code,
      highC: Number(daily.temperature_2m_max[0]),
      lowC: Number(daily.temperature_2m_min[0]),
      isNight: !isDay, hourly: points, city };
  } catch { return null; }
}
async function fetchWeather(city, lat, lon) {
  lat = Number(lat); lon = Number(lon);
  if (!Number.isFinite(lat) || lat < -90 || lat > 90 ||
      !Number.isFinite(lon) || lon < -180 || lon > 180) return null;
  const j = await weatherJson("https://api.open-meteo.com/v1/forecast" +
    "?latitude=" + lat + "&longitude=" + lon +
    "&current=temperature_2m,weather_code,is_day&hourly=temperature_2m" +
    "&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=2");
  return j && parseForecast(j, city);
}
async function loadWeather() {
  const r = await store.get(["oxideWeatherCity", "oxideWeatherCache",
    "oxideWeatherFetchedAt", "oxideWeatherLat", "oxideWeatherLon"]);
  weatherCity = r.oxideWeatherCity || "";
  if (!r.oxideWeatherCity) { weather = null; renderWeather(); return; }
  weather = r.oxideWeatherCache || null;
  renderWeather();
  if (Date.now() - (r.oxideWeatherFetchedAt || 0) > 3600000 &&
      r.oxideWeatherLat != null) {
    if (window.OxideState && OxideState.isOffline()) {
      OxideState.announce("You appear to be offline, so the " +
        "last saved weather is shown. Nothing was sent.");
      return;
    }
    const fresh = await (window.OxideState
      ? OxideState.busy($("weather-card"),
          fetchWeather(r.oxideWeatherCity,
            r.oxideWeatherLat, r.oxideWeatherLon),
          "Updating weather…")
      : fetchWeather(r.oxideWeatherCity,
          r.oxideWeatherLat, r.oxideWeatherLon)).catch(() => null);
    if (fresh) {
      weather = fresh;
      await store.set({ oxideWeatherCache: fresh,
        oxideWeatherFetchedAt: Date.now() });
      renderWeather();
    }
  }
}
function showWeatherDialog() {
  openSheet("Home weather",
    "Type a city and Oxide fetches its weather from Open-Meteo. " +
    "No location is read, and nothing is sent until you search. " +
    "Weather is fetched directly, outside Tor.",
    (body) => {
      const input = document.createElement("input");
      input.type = "text";
      input.placeholder = "City name";
      input.setAttribute("aria-label", "City name");
      input.value = weather ? weather.city : weatherCity;
      const error = document.createElement("div");
      error.className = "sheet-error";
      error.setAttribute("role", "alert");
      const list = document.createElement("div");
      list.className = "city-list";
      const actions = document.createElement("div");
      actions.className = "sheet-actions";
      const saveCity = async (c) => {
        error.textContent = "";
        if (window.OxideState && OxideState.isOffline()) {
          error.textContent = "You appear to be offline — weather " +
            "needs a connection, so nothing was sent.";
          OxideState.announce(error.textContent, true);
          return;
        }
        const data = await (window.OxideState
          ? OxideState.busy(body,
              fetchWeather(c.name, c.latitude, c.longitude),
              "Fetching weather…")
          : fetchWeather(c.name, c.latitude, c.longitude))
          .catch(() => null);
        if (!data) {
          error.textContent = "Weather service did not answer. Try again.";
          if (window.OxideState)
            OxideState.announce(error.textContent, true);
          return;
        }
        await store.set({ oxideWeatherCity: c.name,
          oxideWeatherLat: c.latitude, oxideWeatherLon: c.longitude,
          oxideWeatherCache: data, oxideWeatherFetchedAt: Date.now() });
        weather = data;
        weatherCity = c.name;
        renderWeather();
        closeSheet();
      };
      const search = async () => {
        const name = input.value.trim();
        if (name.length < 2) {
          error.textContent = "Type a city name first.";
          return;
        }
        error.textContent = "";
        list.textContent = "";
        if (window.OxideState && OxideState.isOffline()) {
          error.textContent = "You appear to be offline — weather " +
            "search needs a connection, so nothing was sent.";
          OxideState.announce(error.textContent, true);
          return;
        }
        let matches = null;
        try {
          const geo = await (window.OxideState
            ? OxideState.busy(body, weatherJson(
            "https://geocoding-api.open-meteo.com/v1/search?name=" +
            encodeURIComponent(name) + "&count=5&language=en&format=json"),
              "Searching for that city…") : weatherJson(
            "https://geocoding-api.open-meteo.com/v1/search?name=" +
            encodeURIComponent(name) + "&count=5&language=en&format=json"));
          if (geo) matches = (geo.results || []).slice(0, 5)
            .filter((c) => c.name && c.latitude != null && c.longitude != null)
            .map((c) => ({ name: c.name, latitude: c.latitude,
              longitude: c.longitude,
              label: [c.name, c.admin1 !== c.name ? c.admin1 : "",
                c.country].filter(Boolean).join(", ") }));
        } catch { matches = null; }
        if (matches === null) {
          error.textContent = "Weather service did not answer. Try again.";
          if (window.OxideState)
            OxideState.announce(error.textContent, true);
          return;
        }
        if (!matches.length) {
          error.textContent = "Could not find “" + name +
            "”. Check the spelling.";
          return;
        }
        for (const c of matches) {
          const b = document.createElement("button");
          b.type = "button";
          b.textContent = c.label;
          b.addEventListener("click", () => saveCity(c));
          list.appendChild(b);
        }
      };
      input.addEventListener("keydown", (e) => {
        if (e.key === "Enter") { e.preventDefault(); search(); }
      });
      actions.appendChild(sheetButton("Search", "primary", search));
      if (weather || weatherCity) actions.appendChild(sheetButton("Turn off weather",
        "danger", async () => {
          await store.remove(["oxideWeatherCity", "oxideWeatherLat",
            "oxideWeatherLon", "oxideWeatherCache", "oxideWeatherFetchedAt"]);
          weather = null;
          weatherCity = "";
          renderWeather();
          closeSheet();
        }));
      actions.appendChild(sheetButton("Cancel", "", closeSheet));
      body.append(input, error, list, actions);
      input.focus();
    });
}
$("weather-card").addEventListener("click", showWeatherDialog);
$("weather-pill").addEventListener("click", showWeatherDialog);

/* ---------- focus: local timer (Android) ---------- */
const focusToday = () => {
  const d = new Date();
  return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") +
    "-" + String(d.getDate()).padStart(2, "0");
};
let focus = { running: false, todaySeconds: 0, goalMinutes: 180 };
async function loadFocus() {
  const r = await store.get(["oxideFocusDay", "oxideFocusSeconds",
    "oxideFocusRunningSince", "oxideFocusGoal"]);
  const goal = [60, 120, 180, 240, 300].includes(r.oxideFocusGoal)
    ? r.oxideFocusGoal : 180;
  if (r.oxideFocusDay !== focusToday()) {
    /* A session running across midnight keeps running; only the
       part after midnight counts toward today (yesterday's total
       is closed, not silently extended or the timer stopped). */
    const midnight = new Date(); midnight.setHours(0, 0, 0, 0);
    const running = r.oxideFocusRunningSince &&
      r.oxideFocusRunningSince < Date.now();
    const secs = running
      ? Math.max(0, Math.floor((Date.now() -
          Math.max(r.oxideFocusRunningSince, midnight.getTime())) / 1000))
      : 0;
    await store.set({ oxideFocusDay: focusToday(),
      oxideFocusSeconds: 0,
      ...(running ? { oxideFocusRunningSince:
        Math.max(r.oxideFocusRunningSince, midnight.getTime()) } : {}) });
    if (!running) await store.remove(["oxideFocusRunningSince"]);
    focus = { running: !!running, todaySeconds: secs, goalMinutes: goal };
  } else {
    let secs = r.oxideFocusSeconds || 0;
    if (r.oxideFocusRunningSince)
      secs += Math.floor((Date.now() - r.oxideFocusRunningSince) / 1000);
    focus = { running: !!r.oxideFocusRunningSince,
      todaySeconds: secs, goalMinutes: goal };
  }
  renderFocus();
}
function renderFocus() {
  const frac = focus.goalMinutes > 0
    ? Math.min(1, focus.todaySeconds / (focus.goalMinutes * 60)) : 0;
  $("focus-percent").textContent = Math.round(frac * 100) + "%";
  $("focus-state").textContent = focus.running ? "Deep work session"
    : focus.todaySeconds > 0 ? "Focus session paused"
    : "Start a focus session";
  const m = Math.floor(focus.todaySeconds / 60);
  $("focus-today").textContent = m < 60 ? m + "m today"
    : Math.floor(m / 60) + "h " + (m % 60) + "m today";
  $("focus-progress-fill").style.width = (frac * 100) + "%";
}
$("focus-card").addEventListener("click", async () => {
  await loadFocus();
  if (focus.running) {
    await store.set({ oxideFocusSeconds: focus.todaySeconds });
    await store.remove(["oxideFocusRunningSince"]);
  } else {
    await store.set({ oxideFocusDay: focusToday(),
      oxideFocusRunningSince: Date.now() });
  }
  loadFocus();
});
$("focus-card").addEventListener("contextmenu", (e) => {
  e.preventDefault();
  openSheet("Daily focus goal", "Stored only on this device.", (body) => {
    const list = document.createElement("div");
    list.className = "goal-list";
    for (const mins of [60, 120, 180, 240, 300]) {
      const b = document.createElement("button");
      b.type = "button";
      b.textContent = (mins / 60) + "h";
      if (focus.goalMinutes === mins) b.className = "on";
      b.addEventListener("click", async () => {
        await store.set({ oxideFocusGoal: mins });
        await loadFocus();
        closeSheet();
      });
      list.appendChild(b);
    }
    const actions = document.createElement("div");
    actions.className = "sheet-actions";
    actions.appendChild(sheetButton("Cancel", "", closeSheet));
    body.append(list, actions);
  });
});
setInterval(() => { if (focus.running &&
    homePrefs.showFocus !== false) loadFocus(); }, 30000);

/* ---------- now playing (native real-media feed) ---------- */
const fmtTime = (s) => {
  if (!isFinite(s) || s < 0) return "--:--";
  s = Math.floor(s);
  const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60),
    sec = String(s % 60).padStart(2, "0");
  return h > 0 ? h + ":" + String(m).padStart(2, "0") + ":" + sec
    : m + ":" + sec;
};
let npSeekDrag = false;
function renderNowPlaying(playing, queue) {
  const title = $("np-title"), sub = $("np-host"), art = $("np-art");
  title.textContent = playing ? (playing.title || "Playing")
    : "Nothing playing";
  const bits = playing
    ? [playing.artist, playing.host !== playing.artist ? playing.host : "",
       playing.muted ? "muted" : ""].filter(Boolean)
    : [];
  sub.textContent = playing
    ? (bits.join(" · ") || "Now playing")
    : "Media from your tabs appears here";
  const toggle = $("np-toggle");
  toggle.disabled = !playing;
  toggle.setAttribute("aria-label",
    playing && !playing.paused ? "Pause" : "Play");
  $("np-toggle-icon").setAttribute("d",
    playing && !playing.paused ? "M7 5h4v14H7zM13 5h4v14h-4z"
      : "M8 5v14l11-7z");
  const canPrev = playing &&
    (playing.canPrev ?? playing.canPrevNext);
  const canNext = playing &&
    (playing.canNext ?? playing.canPrevNext);
  for (const [id, can] of [["np-prev", canPrev], ["np-next", canNext]]) {
    const b = $(id);
    b.disabled = !can;
    b.title = can ? ""
      : "Previous/next is not available for this tab";
  }
  art.disabled = !playing;
  const artUrl = playing &&
    /^(https?:|data:image\/)/i.test(playing.artwork || "")
    ? playing.artwork : "";
  if (artUrl && art.dataset.src !== artUrl) {
    const img = document.createElement("img");
    img.src = artUrl;
    img.alt = "";
    img.addEventListener("error", () => { art.dataset.src = ""; });
    art.replaceChildren(img);
    art.dataset.src = artUrl;
  } else if (!artUrl && art.dataset.src !== "") {
    art.innerHTML = '<svg viewBox="0 0 24 24" fill="none" ' +
      'stroke="currentColor" stroke-width="2" stroke-linecap="round" ' +
      'stroke-linejoin="round" aria-hidden="true"><path d="M21 15V6"/>' +
      '<path d="M18.5 18a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z"/>' +
      '<path d="M12 12H3"/><path d="M16 6H3"/><path d="M12 18H3"/></svg>';
    art.dataset.src = "";
  }
  const canSeek = !!(playing && playing.duration > 0);
  $("np-seek-row").hidden = !canSeek;
  $("np-progress").hidden = canSeek;
  if (canSeek) {
    $("np-seek").disabled = false;
    if (!npSeekDrag)
      $("np-seek").value = String(Math.round(
        Math.min(1, (playing.position || 0) / playing.duration) * 1000));
    $("np-pos").textContent = fmtTime(playing.position || 0);
    $("np-dur").textContent = fmtTime(playing.duration);
  } else if (playing) {
    /* Unknown duration is not Live: show real position and
       Live only for a truly infinite stream. */
    $("np-seek-row").hidden = false;
    $("np-seek").disabled = true;
    $("np-pos").textContent = fmtTime(playing.position || 0);
    $("np-dur").textContent = playing.isLive ? "Live" : "--:--";
    $("np-progress-fill").style.width = "0";
  } else {
    $("np-progress-fill").style.width = playing && playing.duration > 0
      ? Math.min(100, (playing.position || 0) / playing.duration * 100) + "%"
      : "0";
  }
  /* Queue: every tab native reports as playing/muted media. */
  const q = $("np-queue");
  const rows = Array.isArray(queue) ? queue : [];
  const queueKey = JSON.stringify(rows);
  if (q.dataset.key === queueKey) return;
  q.dataset.key = queueKey;
  q.textContent = "";
  const head = document.createElement("div");
  head.className = "q-head";
  head.textContent = "MEDIA QUEUE";
  q.appendChild(head);
  if (!rows.length) {
    const empty = document.createElement("div");
    empty.className = "q-empty";
    empty.textContent = "Nothing playing in your tabs.";
    q.appendChild(empty);
  }
  for (const item of rows) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "q-row";
    const t = document.createElement("span");
    t.className = "q-title";
    t.textContent = item.title || item.host || "Playing";
    const h = document.createElement("span");
    h.className = "q-host";
    h.textContent = [item.artist, item.host].filter(Boolean).join(" · ");
    b.append(t, h);
    b.addEventListener("click", () => {
      q.hidden = true;
      homeAction("media-tab:" + item.url);
    });
    q.appendChild(b);
  }
}
$("np-toggle").addEventListener("click", () => homeAction("np-toggle"));
$("np-prev").addEventListener("click", () => homeAction("np-prev"));
$("np-next").addEventListener("click", () => homeAction("np-next"));
$("np-art").addEventListener("click", () => homeAction("np-open"));
$("np-queue-btn").addEventListener("click", () => {
  $("np-queue").hidden = !$("np-queue").hidden;
});
$("np-seek").addEventListener("input", () => { npSeekDrag = true; });
$("np-seek").addEventListener("change", (e) => {
  npSeekDrag = false;
  homeAction("np-seek:" + (Number(e.target.value) / 1000));
});

/* ---------- shield stats (real cumulative counts) ---------- */
async function loadShieldStats() {
  if (homePrefs.showShieldStats === false) return;
  let stats = homePrefs.shieldStats || null;
  if (!stats && hasBrowser && browser.runtime?.sendMessage) {
    try {
      stats = await browser.runtime.sendMessage("shield@oxide.orin",
        { type: "oxide-shield-totals" });
    } catch { stats = null; }
  }
  const n = (v) => (Number.isFinite(Number(v)) && Number(v) > 0
    ? Math.floor(Number(v)) : 0).toLocaleString();
  $("shield-blocked").textContent = n(stats && stats.blocked);
  $("shield-upgraded").textContent = n(stats && stats.upgraded);
  $("shield-cookies").textContent = n(stats && stats.cookies);
  const on = homePrefs.shieldOn !== false;
  const badge = $("shield-active");
  badge.classList.toggle("off", !on);
  badge.lastChild.textContent = on ? "Active" : "Off";
  $("shield-note").textContent = stats
    ? "Counted on this device since Shield counting started. " +
      "Tap for Shield settings."
    : "Shield counts are not available yet. Tap for Shield settings.";
}
$("shield-card").addEventListener("click", openShieldFromHome);

/* ---------- jump back in (other open tabs) ---------- */
async function loadJump() {
  const section = document.querySelector('[data-section="jump"]');
  /* Native-fed only: browser.tabs.query cannot tell a Tor tab in a
     normal window from a normal tab, so an extension-only fallback
     could list Tor tabs here (and its clicks could not reach tabs
     in other windows). Without the native payload the section
     stays hidden -- honest, never a Tor leak. An empty native
     list is authoritative too. */
  let tabs = Array.isArray(homePrefs.jumpTabs) ? homePrefs.jumpTabs : [];
  tabs = tabs.filter((t) => /^https?:/i.test(t.url || "")).slice(0, 3);
  const list = $("jump-list");
  list.textContent = "";
  for (const t of tabs) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "jump-row";
    const icon = document.createElement("span");
    icon.className = "j-icon";
    icon.appendChild(tileIcon(t.title || t.host, t.url, null, t.favicon));
    const text = document.createElement("span");
    text.className = "j-text";
    const title = document.createElement("span");
    title.className = "j-title";
    title.textContent = t.title || t.host;
    const host = document.createElement("span");
    host.className = "j-host";
    host.textContent = t.host || "";
    text.append(title, host);
    b.title = (t.title || t.host || "") +
      (t.host && t.title ? " — " + t.host : "");
    b.append(icon, text);
    b.addEventListener("click", () => homeAction("jump-tab:" + t.url));
    list.appendChild(b);
  }
  if (!tabs.length) {
    const empty = document.createElement("div");
    empty.className = "home-empty";
    empty.textContent = "No other tabs yet. Tabs you open will " +
      "appear here so you can jump back in.";
    list.appendChild(empty);
  }
  section.hidden = homePrefs.showJumpBackIn === false;
}

/* ---------- top sites (browser's own list) ---------- */
async function loadTopSites() {
  const section = document.querySelector('[data-section="topSites"]');
  if (homePrefs.showTopSites === false) { section.hidden = true; return; }
  /* Always re-fetch: native prefs never carry topSites, so a list
     merged into homePrefs once froze Top Sites for the session. */
  let sites = null;
  if (hasBrowser && browser.topSites?.get) {
    try {
      const dialHosts = new Set(currentSites.map((s) => {
        try { return new URL(s[1]).hostname.replace(/^www\./, ""); }
        catch { return ""; }
      }));
      const all = await browser.topSites.get({ includeFavicon: true });
      sites = [];
      const seen = new Set();
      for (const s of all || []) {
        if (!/^https?:/i.test(s.url || "")) continue;
        const host = new URL(s.url).hostname.replace(/^www\./, "");
        if (host.toLowerCase().endsWith(".onion")) continue;
        if (dialHosts.has(host) || seen.has(host)) continue;
        seen.add(host);
        sites.push({ title: s.title || host, url: s.url, host,
          favicon: s.favicon || "" });
        if (sites.length >= 8) break;
      }
    } catch { sites = []; }
  }
  if ((!sites || !sites.length) && hasBrowser && browser.history?.search) {
    /* Android ranks Top Sites from history; same here when the
       browser top-sites list is empty. */
    try {
      const dialHosts = new Set(currentSites.map((s) => {
        try { return new URL(s[1]).hostname.replace(/^www\./, ""); }
        catch { return ""; }
      }));
      const items = await browser.history.search(
        { text: "", maxResults: 200, startTime: 0 });
      const byHost = new Map();
      for (const it of items || []) {
        if (!/^https?:/i.test(it.url || "")) continue;
        const host = new URL(it.url).hostname.replace(/^www\./, "");
        if (host.toLowerCase().endsWith(".onion")) continue;
        if (dialHosts.has(host)) continue;
        const prev = byHost.get(host);
        if (!prev || (it.visitCount || 0) > prev.visitCount)
          byHost.set(host, { title: it.title || host, url: it.url, host,
            visitCount: it.visitCount || 0 });
      }
      sites = [...byHost.values()]
        .sort((a, b) => b.visitCount - a.visitCount).slice(0, 8);
    } catch { sites = sites || []; }
  }
  sites = (sites || []).slice(0, 8);
  const tiles = $("top-tiles");
  tiles.textContent = "";
  for (const s of sites) {
    if (!/^https?:\/\//i.test(s.url || "")) continue;
    const a = document.createElement("a");
    a.className = "tile";
    a.href = s.url;
    a.title = s.title || s.host || s.url;
    a.appendChild(tileIcon(s.title, s.url, null, s.favicon));
    const label = document.createElement("span");
    label.className = "label";
    label.textContent = s.title || s.host;
    a.appendChild(label);
    tiles.appendChild(a);
  }
  if (!sites.length) {
    const empty = document.createElement("div");
    empty.className = "home-empty";
    empty.textContent = "No top sites yet. The sites you visit " +
      "most will appear here; the shortcut tiles are your defaults.";
    tiles.appendChild(empty);
  }
  section.hidden = homePrefs.showTopSites === false;
}

/* ---------- section order + drag rearrange ---------- */
const SECTION_DEFAULTS = ["shortcuts", "weather", "nowPlaying", "focus",
  "shield", "jump", "topSites"];
function healOrder(raw) {
  const out = [];
  for (const id of Array.isArray(raw) ? raw : [])
    if (SECTION_DEFAULTS.includes(id) && !out.includes(id)) out.push(id);
  for (const id of SECTION_DEFAULTS) if (!out.includes(id)) out.push(id);
  return out;
}
let sectionOrder = SECTION_DEFAULTS.slice();
function applySectionOrder() {
  const wrap = $("sections");
  for (const id of sectionOrder) {
    const el = wrap.querySelector('[data-section="' + id + '"]');
    if (el) wrap.appendChild(el);
  }
}
function saveSectionOrder() {
  store.set({ oxideHomeSectionOrder: sectionOrder }).catch(() => {});
  homeAction("section-order:" + JSON.stringify(sectionOrder));
}
function renderGrips(on) {
  /* Lets CSS shift section headings clear of the grip pill
     (verify D2: pill sat on "JUMP BACK IN"/"TOP SITES"). */
  document.body.classList.toggle("grips-on", !!on);
  document.querySelectorAll(".home-section").forEach((section) => {
    let grip = section.querySelector(".grip");
    if (!on) { if (grip) grip.remove(); section.draggable = false; return; }
    if (grip) return;
    grip = document.createElement("button");
    grip.type = "button";
    grip.className = "grip";
    grip.setAttribute("aria-label",
      "Drag to rearrange " + section.dataset.section + " section");
    grip.innerHTML = '<svg viewBox="0 0 24 24" fill="currentColor" ' +
      'aria-hidden="true"><circle cx="9" cy="6" r="1.6"/><circle cx="15" cy="6" r="1.6"/>' +
      '<circle cx="9" cy="12" r="1.6"/><circle cx="15" cy="12" r="1.6"/>' +
      '<circle cx="9" cy="18" r="1.6"/><circle cx="15" cy="18" r="1.6"/></svg>';
    section.appendChild(grip);
    grip.addEventListener("mousedown", () => { section.draggable = true; });
    grip.addEventListener("keydown", (e) => {
      const id = section.dataset.section;
      const i = sectionOrder.indexOf(id);
      if (e.key === "ArrowUp" && i > 0) {
        [sectionOrder[i - 1], sectionOrder[i]] =
          [sectionOrder[i], sectionOrder[i - 1]];
      } else if (e.key === "ArrowDown" && i < sectionOrder.length - 1) {
        [sectionOrder[i + 1], sectionOrder[i]] =
          [sectionOrder[i], sectionOrder[i + 1]];
      } else return;
      e.preventDefault();
      applySectionOrder();
      saveSectionOrder();
      section.querySelector(".grip").focus();
    });
    if (section.dataset.gripWired) return;
    section.dataset.gripWired = "1";
    section.addEventListener("dragstart", (e) => {
      section.classList.add("dragging");
      e.dataTransfer.setData("text/plain", section.dataset.section);
      e.dataTransfer.effectAllowed = "move";
    });
    section.addEventListener("dragend", () => {
      section.classList.remove("dragging");
      section.draggable = false;
      document.querySelectorAll(".drop-before,.drop-after")
        .forEach((el) => el.classList.remove("drop-before", "drop-after"));
    });
    section.addEventListener("dragover", (e) => {
      e.preventDefault();
      const r = section.getBoundingClientRect();
      const after = e.clientY > r.top + r.height / 2;
      section.classList.toggle("drop-after", after);
      section.classList.toggle("drop-before", !after);
    });
    section.addEventListener("dragleave", () =>
      section.classList.remove("drop-before", "drop-after"));
    section.addEventListener("drop", (e) => {
      e.preventDefault();
      const after = section.classList.contains("drop-after");
      section.classList.remove("drop-before", "drop-after");
      const dragged = e.dataTransfer.getData("text/plain");
      if (!dragged || dragged === section.dataset.section ||
          !SECTION_DEFAULTS.includes(dragged)) return;
      sectionOrder = sectionOrder.filter((id) => id !== dragged);
      sectionOrder.splice(
        sectionOrder.indexOf(section.dataset.section) + (after ? 1 : 0),
        0, dragged);
      applySectionOrder();
      saveSectionOrder();
    });
  });
}

/* ---------- prefs (native chrome is the source) ---------- */
const BANGS = {
  w: "https://en.wikipedia.org/w/index.php?search=%s",
  yt: "https://www.youtube.com/results?search_query=%s",
  gh: "https://github.com/search?q=%s",
  ddg: "https://duckduckgo.com/?q=%s",
  g: "https://www.google.com/search?q=%s",
  maps: "https://www.openstreetmap.org/search?query=%s",
  so: "https://stackoverflow.com/search?q=%s",
  mdn: "https://developer.mozilla.org/en-US/search?q=%s",
  npm: "https://www.npmjs.com/search?q=%s",
  r: "https://www.reddit.com/search/?q=%s",
};
function sectionVisible(id, on) {
  const el = document.querySelector('[data-section="' + id + '"]');
  if (el) el.hidden = !on;
}
/* Wallpaper vignette by app theme (audit batch 3): Dark keeps the
   Android dim; Light washes the same wallpaper light so dark
   text/light glass stay readable; Obsidian dims harder toward
   pitch black. The wallpaper choice itself never changes. */
function wallpaperVignette() {
  if (homePrefs.theme === "light")
    return "linear-gradient(to bottom, rgba(244,244,246,.68), " +
      "rgba(244,244,246,.40) 42%, rgba(244,244,246,.74))";
  if (homePrefs.theme === "obsidian")
    return "linear-gradient(to bottom, rgba(0,0,0,.55), " +
      "rgba(0,0,0,.18) 42%, rgba(0,0,0,.65))";
  return "linear-gradient(to bottom, rgba(0,0,0,.34), " +
    "rgba(0,0,0,0) 42%, rgba(0,0,0,.42))";
}
async function applyWallpaperPhoto() {
  const r = await store.get(["oxideWallpaperPhoto"]).catch(() => ({}));
  if (homePrefs.wallpaper !== "photo" ||
      typeof r.oxideWallpaperPhoto !== "string" ||
      r.oxideWallpaperPhoto.length > 8 * 1024 * 1024 ||
      !/^data:image\/(jpeg|png|webp);base64,[a-z0-9+/=]+$/i
        .test(r.oxideWallpaperPhoto)) return;
  document.body.style.backgroundImage =
    wallpaperVignette() + ', url("' + r.oxideWallpaperPhoto + '")';
  document.body.style.backgroundSize = "cover";
  document.body.style.backgroundPosition = "center 35%";
}
let lastPrefsKey = "", weatherLoaded = false, focusLoaded = false;
let lastTopSitesAt = 0, prevShowWeather = null, prevShowFocus = null;
function applyHomePrefs(prefs) {
  const key = JSON.stringify(prefs || {});
  if (key === lastPrefsKey) {
    tick(); loadShieldStats();
    /* Native frame script resets body background to "none" for
       photo wallpapers on its periodic apply; put the photo back. */
    if (homePrefs.wallpaper === "photo") applyWallpaperPhoto();
    if (Date.now() - lastTopSitesAt > 60000) {
      lastTopSitesAt = Date.now(); loadTopSites();
    }
    return;
  }
  lastPrefsKey = key;
  /* Merge, never replace: native Settings prefs and the Home
     Customize panel are two writers for one wallpaper/accent/
     toggle set; replacing dropped panel-only fields and made
     Settings changes look lost. Native fields win when present. */
  homePrefs = { ...homePrefs, ...(prefs || {}) };
  for (const [k, p] of Object.entries(pendingLocalPrefs)) {
      if (Date.now() < p.until) homePrefs[k] = p.v;
      else delete pendingLocalPrefs[k];
    }
  /* Data feeds are not prefs: never let a merged copy go stale. */
  if (!(prefs && "topSites" in prefs)) delete homePrefs.topSites;
  if (!(prefs && "shieldStats" in prefs)) delete homePrefs.shieldStats;
  if (prefs && "sectionOrder" in prefs && !prefs.sectionOrder)
    delete homePrefs.sectionOrder;
  if (homePrefs.accentHex)
    document.documentElement.style.setProperty("--accent", homePrefs.accentHex);
  if (/brave|perplexity|chatgpt|copilot|gemini/i.test(homePrefs.engine || ""))
    homePrefs.engine = "DuckDuckGo";
  if (typeof renderEngineBtn === "function") renderEngineBtn();
  if (typeof homePrefs.shieldOn === "boolean")
    $("shield-chip-text").textContent =
      homePrefs.shieldOn ? "Shield on" : "Shield off";
  if (homePrefs.language) {
    document.documentElement.lang = homePrefs.language;
    document.documentElement.dir =
      ["ar", "ur"].includes(homePrefs.language) ? "rtl" : "ltr";
  }
  const sites = validSites(homePrefs.shortcuts);
  if (sites) renderTiles(sites);
  if (typeof homePrefs.showClock === "boolean") {
    $("clock").hidden = !homePrefs.showClock;
    $("date").hidden = !homePrefs.showClock;
  }
  const WALLPAPERS = { ember: "ember_wallpaper.jpg",
    misty_lake: "wallpaper_misty_lake.jpg",
    ocean_twilight: "wallpaper_ocean_twilight.jpg",
    lavender_valley: "wallpaper_lavender_valley.jpg",
    desert_stars: "wallpaper_desert_stars.jpg",
    forest_dawn: "wallpaper_forest_dawn.jpg",
    aurora_lake: "wallpaper_aurora_lake.jpg",
    bamboo_rain: "wallpaper_bamboo_rain.jpg",
    rose_clouds: "wallpaper_rose_clouds.jpg" };
  if (homePrefs.wallpaper === "obsidian") homePrefs.wallpaper = "none";
  if (homePrefs.wallpaper === "calm") homePrefs.wallpaper = "misty_lake";
  if (homePrefs.wallpaper) {
    const custom = /^#[0-9a-f]{6}$/i.test(homePrefs.customColor || "")
      ? homePrefs.customColor : "#1C1C1F";
    const file = WALLPAPERS[homePrefs.wallpaper] || WALLPAPERS.ember;
    document.body.style.backgroundImage =
      ["custom", "none", "photo"].includes(homePrefs.wallpaper)
        ? "none"
        : wallpaperVignette() + ", url(wallpapers/" + file + ")";
    document.body.style.backgroundSize = "cover";
    document.body.style.backgroundPosition = "center 35%";
    /* Audit batch 3: base colour follows the app theme (Light
       #F4F4F6, Obsidian pitch black); a custom colour the user
       picked still wins in every theme. */
    document.body.style.backgroundColor =
      homePrefs.wallpaper === "custom" ? custom
      : homePrefs.theme === "light" ? "#F4F4F6"
      : homePrefs.theme === "obsidian" ? "#000000" : "#121214";
    if (homePrefs.wallpaper === "photo") applyWallpaperPhoto();
  }
  if (typeof homePrefs.showShortcuts === "boolean")
    sectionVisible("shortcuts", homePrefs.showShortcuts);
  if (typeof homePrefs.showSearch === "boolean")
    $("search").hidden = !homePrefs.showSearch;
  if (["light", "dark", "obsidian"].includes(homePrefs.theme))
    document.documentElement.dataset.theme = homePrefs.theme;
  if (["small", "medium", "large"].includes(homePrefs.fontSize))
    document.documentElement.style.fontSize =
      { small: "14px", medium: "16px", large: "18px" }[homePrefs.fontSize];
  const rootEl = document.documentElement;
  if (homePrefs.accent) {
    rootEl.style.setProperty("--accent", homePrefs.accent);
    rootEl.style.setProperty("--accent-text", homePrefs.accent);
    rootEl.style.setProperty("--ox-accent", homePrefs.accent);
  }
  if (typeof renderCustomizePanel === "function" &&
      typeof customizePanel !== "undefined" && customizePanel &&
      !customizePanel.hidden) renderCustomizePanel();
  if (typeof homePrefs.showGreeting === "boolean")
    $("greeting").hidden = !homePrefs.showGreeting;
  if (homePrefs.layout) rootEl.dataset.layout = homePrefs.layout;
  if (homePrefs.shortcutSize) rootEl.dataset.tileSize = homePrefs.shortcutSize;
  if (homePrefs.shortcutRows) {
    tileRows = Math.min(4, Math.max(1, homePrefs.shortcutRows));
    rootEl.style.setProperty("--tile-rows", String(tileRows));
    renderTiles(validSites(homePrefs.shortcuts) || currentSites, true);
  }
  if (typeof homePrefs.wallpaperDim === "number")
    rootEl.style.setProperty("--wp-dim", String(homePrefs.wallpaperDim / 100));
  if (typeof homePrefs.wallpaperBlur === "number")
    rootEl.style.setProperty("--wp-blur", homePrefs.wallpaperBlur + "px");
  if (homePrefs.clockFormat) {
    rootEl.dataset.clockFormat = homePrefs.clockFormat;
    tick(); // format change shows straight away, not next minute
  }
  if (typeof homePrefs.animations === "boolean")
    rootEl.dataset.animations = homePrefs.animations ? "on" : "off";
  if (typeof homePrefs.showShield === "boolean")
    $("shield-chip").hidden = !homePrefs.showShield;
  /* Widget toggles (Customize). Weather off until a city is typed:
     the card/pill are the opt-in, never invented weather. */
  const showWeather = homePrefs.showWeather !== false;
  sectionVisible("weather", showWeather);
  $("weather-card").hidden = !showWeather;
  $("weather-pill").hidden = !showWeather;
  sectionVisible("nowPlaying", homePrefs.showNowPlaying !== false);
  sectionVisible("focus", homePrefs.showFocus !== false);
  sectionVisible("shield", homePrefs.showShieldStats !== false);
  if (Array.isArray(homePrefs.sectionOrder) &&
      homePrefs.sectionOrder.length) {
    sectionOrder = healOrder(homePrefs.sectionOrder);
    applySectionOrder();
  }
  renderGrips(homePrefs.dragRearrange === true ||
    !!(typeof customizePanel !== "undefined" && customizePanel &&
       !customizePanel.hidden));
  renderNowPlaying(homePrefs.showNowPlaying === false ? null
    : homePrefs.nowPlaying || null,
    homePrefs.showNowPlaying === false ? [] : homePrefs.mediaQueue);
  tick(); // greeting name may have arrived
  /* Widget data loads only for widgets that are on: weather must
     not fetch (network) while its Customize toggle is off, and
     Top Sites must not read history while off. */
  if (showWeather && (!weatherLoaded || prevShowWeather === false)) {
    weatherLoaded = true;
    loadWeather().catch(() => {});
  }
  prevShowWeather = showWeather;
  const showFocus = homePrefs.showFocus !== false;
  if (showFocus && (!focusLoaded || prevShowFocus === false)) {
    focusLoaded = true;
    loadFocus().catch(() => {});
  }
  prevShowFocus = showFocus;
  loadShieldStats();
  loadJump();
  lastTopSitesAt = Date.now();
  loadTopSites();
  if (typeof renderCustomizePanel === "function")
    renderCustomizePanel();
}
document.addEventListener("oxide-home-prefs", (e) => {
  try { applyHomePrefs(JSON.parse(e.detail)); }
  catch { /* keep current Home */ }
});

/* ---------- clock / greeting (name from Customize) ---------- */
function tick() {
  const d = new Date();
  const fmt24 = document.documentElement.dataset.clockFormat !== "12";
  $("clock").textContent = fmt24
    ? String(d.getHours()).padStart(2, "0") + ":" +
      String(d.getMinutes()).padStart(2, "0")
    : d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit",
        hour12: true }).replace(/\s?[AP]M/i, "");
  const g = d.getHours() < 12 ? "Good morning"
    : d.getHours() < 18 ? "Good afternoon" : "Good evening";
  const name = (homePrefs.name || "").trim();
  $("greeting").textContent = name ? g + ", " + name : g;
  $("date").textContent = d.toLocaleDateString([],
    { weekday: "short", day: "numeric", month: "short" });
}

/* ---------- search engine selector (Brave pattern) ---------- */
const ENGINES = {
  DuckDuckGo: ["https://duckduckgo.com/?q=%s", "engine-logos/duckduckgo.png"],
  Startpage: ["https://www.startpage.com/sp/search?query=%s", "engine-logos/startpage.png"],
  Qwant: ["https://www.qwant.com/?q=%s", "engine-logos/qwant.png"],
  Mojeek: ["https://www.mojeek.com/search?q=%s", "engine-logos/mojeek.jpg"],
  Ecosia: ["https://www.ecosia.org/search?q=%s", "engine-logos/ecosia.png"],
  Google: ["https://www.google.com/search?q=%s", "engine-logos/google.png"],
  Kagi: ["https://kagi.com/search?q=%s", "engine-logos/kagi.png"],
  SearXNG: ["https://priv.au/search?q=%s", "engine-logos/searxng.png"],
  Wikipedia: ["https://en.wikipedia.org/w/index.php?search=%s", "engine-logos/wikipedia.png"],
};
function currentEngine() {
  return ENGINES[homePrefs.engine] ? homePrefs.engine : "DuckDuckGo";
}
function renderEngineBtn() {
  const name = currentEngine();
  $("engine-icon").src = ENGINES[name][1];
  $("engine-btn").title = "Search engine: " + name;
  $("engine-btn").setAttribute("aria-label",
    "Search engine " + name + ". Change search engine");
  $("q").placeholder = "Search " + name + " or enter address";
}
function chooseEngine(name) {
  if (!ENGINES[name]) return;
  saveHomePrefsChange({ engine: name, searchTemplate: ENGINES[name][0] });
  renderEngineBtn();
  $("q").focus();
}
$("engine-btn").addEventListener("click", (e) => {
  e.stopPropagation();
  const menu = $("tile-menu"), r = $("engine-btn").getBoundingClientRect();
  const open = !menu.hidden && menu.dataset.kind === "engine";
  menu.textContent = ""; menu.dataset.kind = "engine";
  if (open) { menu.hidden = true;
    $("engine-btn").setAttribute("aria-expanded", "false"); return; }
  for (const name of Object.keys(ENGINES)) {
    const b = document.createElement("button");
    b.type = "button"; b.setAttribute("role", "menuitemradio");
    b.setAttribute("aria-checked", name === currentEngine() ? "true" : "false");
    b.className = "engine-row" + (name === currentEngine() ? " on" : "");
    const img = document.createElement("img");
    img.src = ENGINES[name][1]; img.alt = "";
    const label = document.createElement("span"); label.textContent = name;
    const check = document.createElement("span");
    check.className = "engine-check";
    check.textContent = name === currentEngine() ? "\u2713" : "";
    b.append(img, label, check);
    b.addEventListener("click", () => { menu.hidden = true;
      $("engine-btn").setAttribute("aria-expanded", "false");
      chooseEngine(name); });
    menu.appendChild(b);
  }
  menu.hidden = false;
  $("engine-btn").setAttribute("aria-expanded", "true");
  menu.style.left = Math.max(8, Math.min(r.left, innerWidth - 236)) + "px";
  menu.style.top = (r.bottom + 6) + "px";
});

/* ---------- search ---------- */
/* Submit is grey-but-present until there is a query (Chrome
   disabled grammar, finding 5): never a dead-looking button that
   silently does nothing on an empty box. */
const syncSearchSubmit = () => {
  $("search-submit").disabled = !$("q").value.trim();
};
$("q").addEventListener("input", syncSearchSubmit);
syncSearchSubmit();
$("search").addEventListener("submit", async (e) => {
  e.preventDefault();
  const q = $("q").value.trim();
  if (!q) return;
  const bang = homePrefs.bangs === false ? null
    : q.match(/^!([a-z0-9]+)\s+(\S.*)$/i);
  if (bang && BANGS[bang[1].toLowerCase()]) {
    const url = BANGS[bang[1].toLowerCase()]
      .replace("%s", encodeURIComponent(bang[2].trim()));
    if (homePrefs.searchNewTab) window.open(url, "_blank");
    else location.href = url;
    return;
  }
  const isUrl = /^https?:\/\//i.test(q) ||
    (!q.includes(" ") &&
      (/^[^\s]+\.[a-z]{2,}(:\d+)?(\/\S*)?$/i.test(q) ||
       /^localhost(:\d+)?(\/\S*)?$/i.test(q) ||
       /^\d{1,3}(\.\d{1,3}){3}(:\d+)?(\/\S*)?$/i.test(q)));
  if (isUrl) {
    location.href = /^https?:\/\//i.test(q) ? q
      : (/^(localhost|\d{1,3}(\.\d{1,3}){3})(:|\/|$)/i.test(q)
        ? "http://" : "https://") + q;
    return;
  }
  const safeTpl = (t) =>
    (typeof t === "string" && /^https:\/\/[^\s]+%s/.test(t) &&
     t.length <= 2048) ? t : "https://duckduckgo.com/?q=%s";
  if (homePrefs.searchNewTab) {
    const tpl0 = safeTpl(homePrefs.searchTemplate);
    window.open(tpl0.replace("%s", encodeURIComponent(q)), "_blank");
    return;
  }
  if (homePrefs.engine && ENGINES[homePrefs.engine]) {
    location.href = ENGINES[homePrefs.engine][0]
      .replace("%s", encodeURIComponent(q));
    return;
  }
  if (hasBrowser && browser.search?.search) {
    try {
      const opts = { query: q };
      await browser.search.search(opts);
      return;
    } catch { /* engine not installed: try default below */ }
    try { await browser.search.search({ query: q }); return; }
    catch { /* DDG */ }
  }
  const tpl = safeTpl((typeof window !== "undefined" &&
      window.__oxideSearch && window.__oxideSearch.template) ||
    homePrefs.searchTemplate);
  const searchUrl = tpl.replace("%s", encodeURIComponent(q));
  if (homePrefs.searchNewTab) window.open(searchUrl, "_blank");
  else location.href = searchUrl;
});

/* ---------- widget menus (hover ⋮ / right-click, two-way) ----
   Hiding a widget here flips its Customize drawer toggle because
   both write through saveHomePrefsChange + renderCustomizePanel. */
const WIDGET_PREFS = { shortcuts: "showShortcuts", weather: "showWeather",
  nowPlaying: "showNowPlaying", focus: "showFocus",
  shield: "showShieldStats", jump: "showJumpBackIn",
  topSites: "showTopSites" };
const WIDGET_LABELS = { shortcuts: "Shortcuts", weather: "Weather",
  nowPlaying: "Now Playing", focus: "Focus", shield: "Privacy Shield",
  jump: "Jump back in", topSites: "Top Sites" };
function showWidgetMenu(x, y, id) {
  const menu = $("tile-menu");
  menu.textContent = ""; menu.dataset.kind = "widget";
  const items = [];
  if (id === "focus") items.push(["Daily focus goal\u2026", () =>
    $("focus-card").dispatchEvent(new MouseEvent("contextmenu",
      { bubbles: false, cancelable: true }))]);
  if (id === "weather") items.push(["Weather city\u2026", showWeatherDialog]);
  if (id === "shield") items.push(["Shield settings", openShieldFromHome]);
  items.push(["Hide " + WIDGET_LABELS[id], () =>
    saveHomePrefsChange({ [WIDGET_PREFS[id]]: false })]);
  items.push(["Customize Home\u2026", () => toggleCustomizePanel()]);
  for (const [label, fn] of items) {
    const b = document.createElement("button");
    b.type = "button"; b.setAttribute("role", "menuitem");
    b.textContent = label;
    b.addEventListener("click", () => { menu.hidden = true; fn(); });
    menu.appendChild(b);
  }
  menu.hidden = false;
  menu.style.left = Math.max(8, Math.min(x, innerWidth - 236)) + "px";
  menu.style.top = Math.max(8,
    Math.min(y, innerHeight - menu.offsetHeight - 12)) + "px";
}
function wireWidgetMenus() {
  document.querySelectorAll(".home-section").forEach((section) => {
    if (section.querySelector(".widget-menu-btn")) return;
    const id = section.dataset.section;
    const b = document.createElement("button");
    b.type = "button"; b.className = "widget-menu-btn";
    b.setAttribute("aria-label", WIDGET_LABELS[id] + " widget menu");
    b.innerHTML = '<svg viewBox="0 0 24 24" fill="currentColor" ' +
      'aria-hidden="true"><circle cx="12" cy="5" r="1.8"/>' +
      '<circle cx="12" cy="12" r="1.8"/><circle cx="12" cy="19" r="1.8"/></svg>';
    b.addEventListener("click", (e) => {
      e.preventDefault(); e.stopPropagation();
      const r = b.getBoundingClientRect();
      showWidgetMenu(r.right - 220, r.bottom + 4, id);
    });
    section.appendChild(b);
    section.addEventListener("contextmenu", (e) => {
      if (e.target.closest("input,textarea,.tile,#focus-card")) return;
      e.preventDefault(); e.stopPropagation();
      showWidgetMenu(e.clientX, e.clientY, id);
    });
  });
}

/* ---------- Customize panel (tune button, in-page) ----------
   The tune button used to only emit "customize-home" for native
   chrome to open Settings > Home; when that storage-poll/native
   path was dead (first run, slice/native mismatch) the button did
   literally nothing. The panel now lives on Home itself: widget
   on/off, drag-to-reorder (rows + section grips while open), and
   wallpaper. Every change applies instantly, persists to Home
   storage, and is sent to native chrome as "home-prefs:{...}" so
   the oxide.home.* prefs (the source native re-applies from) stay
   in sync and cannot revert the panel on the next apply. */
const CUSTOMIZE_WIDGETS = [
  ["shortcuts", "Shortcuts", "showShortcuts"],
  ["weather", "Weather", "showWeather"],
  ["nowPlaying", "Now Playing", "showNowPlaying"],
  ["focus", "Focus", "showFocus"],
  ["shield", "Privacy Shield stats", "showShieldStats"],
  ["jump", "Jump back in", "showJumpBackIn"],
  ["topSites", "Top Sites", "showTopSites"],
];
const CUSTOMIZE_WALLPAPERS = [
  ["ember", "Ember Hills", "ember_wallpaper.jpg"],
  ["misty_lake", "Misty Lake", "wallpaper_misty_lake.jpg"],
  ["ocean_twilight", "Ocean Twilight", "wallpaper_ocean_twilight.jpg"],
  ["lavender_valley", "Lavender Valley", "wallpaper_lavender_valley.jpg"],
  ["desert_stars", "Desert Stars", "wallpaper_desert_stars.jpg"],
  ["forest_dawn", "Forest Dawn", "wallpaper_forest_dawn.jpg"],
  ["aurora_lake", "Aurora Lake", "wallpaper_aurora_lake.jpg"],
  ["bamboo_rain", "Bamboo Rain", "wallpaper_bamboo_rain.jpg"],
  ["rose_clouds", "Rose Clouds", "wallpaper_rose_clouds.jpg"],
];
let customizePanel = null;
function saveHomePrefsChange(changes) {
  /* Remember panel choices briefly: a native apply already in
     flight carries the OLD wallpaper/toggles and used to revert
     the panel a second later (item 12). Native confirms via
     home-prefs: and then agrees, so 5s is plenty. */
  for (const [k, v] of Object.entries(changes))
    pendingLocalPrefs[k] = { v, until: Date.now() + 5000 };
  homePrefs = { ...homePrefs, ...changes };
  lastPrefsKey = ""; // force apply even if a field repeats
  applyHomePrefs(homePrefs);
  const persisted = { ...homePrefs };
  for (const k of ["nowPlaying", "mediaQueue", "jumpTabs",
      "topSites", "shieldStats"]) delete persisted[k];
  store.set({ oxideHomePrefs: persisted }).catch(() => {});
  homeAction("home-prefs:" + JSON.stringify(changes));
  renderCustomizePanel();
}
function moveSection(id, dir) {
  const i = sectionOrder.indexOf(id), j = i + dir;
  if (i < 0 || j < 0 || j >= sectionOrder.length) return;
  [sectionOrder[i], sectionOrder[j]] = [sectionOrder[j], sectionOrder[i]];
  applySectionOrder();
  saveSectionOrder();
  renderCustomizePanel();
}
function buildCustomizePanel() {
  const panel = document.createElement("aside");
  panel.id = "customize-panel";
  panel.className = "customize-panel";
  panel.hidden = true;
  panel.setAttribute("role", "dialog");
  panel.setAttribute("aria-label", "Customize Home");
  const head = document.createElement("div");
  head.className = "cp-head";
  const title = document.createElement("span");
  title.textContent = "Customize Home";
  const done = document.createElement("button");
  done.type = "button"; done.className = "cp-done";
  done.textContent = "Done";
  done.addEventListener("click", closeCustomizePanel);
  head.append(title, done);
  const hint = document.createElement("p");
  hint.className = "cp-hint";
  hint.textContent = "Drag rows (or the handles on Home) to " +
    "reorder widgets. Changes apply straight away.";
  const widgetsHead = document.createElement("div");
  widgetsHead.className = "cp-subhead"; widgetsHead.textContent = "Widgets";
  const list = document.createElement("div");
  list.id = "cp-widgets"; list.className = "cp-widgets";
  const extras = document.createElement("div");
  extras.id = "cp-extras"; extras.className = "cp-extras";
  const wpHead = document.createElement("div");
  wpHead.className = "cp-subhead"; wpHead.textContent = "Background";
  const wpGrid = document.createElement("div");
  wpGrid.id = "cp-wallpapers"; wpGrid.className = "cp-wallpapers";
  const wpRow = document.createElement("div");
  wpRow.className = "cp-wprow";
  const colour = document.createElement("input");
  colour.type = "color"; colour.id = "cp-colour";
  colour.setAttribute("aria-label", "Custom wallpaper colour");
  colour.addEventListener("input", () => saveHomePrefsChange(
    { wallpaper: "custom", customColor: colour.value.toUpperCase() }));
  const colourLabel = document.createElement("span");
  colourLabel.textContent = "Custom colour";
  const photoLabel = document.createElement("label");
  photoLabel.className = "cp-photo";
  photoLabel.textContent = "Your photo";
  const photo = document.createElement("input");
  photo.type = "file"; photo.accept = "image/*";
  photo.setAttribute("aria-label", "Choose a wallpaper photo");
  const status = document.createElement("p");
  status.className = "cp-status"; status.setAttribute("role", "status");
  photo.addEventListener("change", () => {
    const f = photo.files && photo.files[0];
    if (!f) return;
    if (!/^image\//.test(f.type || "") ||
        f.size > 16 * 1024 * 1024) {
      status.textContent = "Pick an image under 16 MB.";
      return;
    }
    status.textContent = "Preparing photo\u2026";
    const url = URL.createObjectURL(f);
    const img = new Image();
    img.onload = () => {
      try {
        if (img.width > 12000 || img.height > 12000 ||
            img.width * img.height > 60000000)
          throw new Error("image too large");
        const scale = Math.min(1, 1920 / Math.max(img.width, img.height));
        const cv = document.createElement("canvas");
        cv.width = Math.max(1, Math.round(img.width * scale));
        cv.height = Math.max(1, Math.round(img.height * scale));
        cv.getContext("2d").drawImage(img, 0, 0, cv.width, cv.height);
        const data = cv.toDataURL("image/jpeg", 0.85);
        URL.revokeObjectURL(url);
        store.set({ oxideWallpaperPhoto: data })
          .then(() => {
            status.textContent = "Photo wallpaper on.";
            saveHomePrefsChange({ wallpaper: "photo" });
          })
          .catch(() => {
            status.textContent =
              "Could not save that photo \u2014 it may be too large.";
          });
      } catch {
        URL.revokeObjectURL(url);
        status.textContent = "Could not read that photo.";
      }
    };
    img.onerror = () => {
      URL.revokeObjectURL(url);
      status.textContent = "Could not read that photo.";
    };
    img.src = url;
  });
  photoLabel.appendChild(photo);
  wpRow.append(colour, colourLabel, photoLabel);
  const nameRow = document.createElement("div");
  nameRow.className = "cp-row cp-namerow";
  const nameLabel = document.createElement("label");
  nameLabel.className = "cp-name"; nameLabel.textContent = "Your name";
  nameLabel.htmlFor = "cp-name-input";
  const nameInput = document.createElement("input");
  nameInput.type = "text"; nameInput.id = "cp-name-input";
  nameInput.className = "cp-name-input"; nameInput.maxLength = 40;
  nameInput.placeholder = "For the greeting";
  nameInput.setAttribute("aria-label", "Your name for the greeting");
  let nameTimer = 0;
  nameInput.addEventListener("input", () => {
    clearTimeout(nameTimer);
    nameTimer = setTimeout(() =>
      saveHomePrefsChange({ name: nameInput.value.trim() }), 350);
  });
  nameRow.append(nameLabel, nameInput);
  panel.append(head, hint, widgetsHead, list, extras, nameRow, wpHead,
    wpGrid, wpRow, status);
  panel._widgets = list; panel._extras = extras;
  panel._wallpapers = wpGrid; panel._colour = colour;
  panel._photoLabel = photoLabel; panel._nameInput = nameInput;
  panel.addEventListener("click", (e) => e.stopPropagation());
  document.body.appendChild(panel);
  return panel;
}
function renderCustomizePanel() {
  if (!customizePanel) return; // render even hidden: two-way toggle sync
  const byId = {};
  for (const [id, label, pref] of CUSTOMIZE_WIDGETS)
    byId[id] = [label, pref];
  const list = customizePanel._widgets;
  if (!list) return;
  list.textContent = "";
  for (const id of sectionOrder) {
    if (!byId[id]) continue;
    const [label, pref] = byId[id];
    const row = document.createElement("div");
    row.className = "cp-row"; row.draggable = true;
    row.dataset.section = id;
    const grip = document.createElement("span");
    grip.className = "cp-grip"; grip.textContent = "⠿";
    grip.setAttribute("aria-hidden", "true");
    const name = document.createElement("span");
    name.className = "cp-name"; name.textContent = label;
    const up = document.createElement("button");
    up.type = "button"; up.className = "cp-move";
    up.textContent = "↑";
    up.setAttribute("aria-label", "Move " + label + " up");
    up.disabled = sectionOrder.indexOf(id) === 0;
    up.addEventListener("click", () => moveSection(id, -1));
    const down = document.createElement("button");
    down.type = "button"; down.className = "cp-move";
    down.textContent = "↓";
    down.setAttribute("aria-label", "Move " + label + " down");
    down.disabled =
      sectionOrder.indexOf(id) === sectionOrder.length - 1;
    down.addEventListener("click", () => moveSection(id, 1));
    const sw = document.createElement("input");
    sw.type = "checkbox"; sw.className = "cp-switch";
    sw.checked = homePrefs[pref] !== false;
    sw.setAttribute("aria-label", "Show " + label);
    sw.addEventListener("change", () =>
      saveHomePrefsChange({ [pref]: !!sw.checked }));
    row.append(grip, name, up, down, sw);
    row.addEventListener("dragstart", (e) => {
      row.classList.add("dragging");
      if (e.dataTransfer) {
        e.dataTransfer.setData("text/plain", id);
        e.dataTransfer.effectAllowed = "move";
      }
    });
    row.addEventListener("dragend", () =>
      row.classList.remove("dragging"));
    row.addEventListener("dragover", (e) => e.preventDefault());
    row.addEventListener("drop", (e) => {
      e.preventDefault();
      const dragged = e.dataTransfer &&
        e.dataTransfer.getData("text/plain");
      if (!dragged || dragged === id ||
          !SECTION_DEFAULTS.includes(dragged)) return;
      const r = row.getBoundingClientRect();
      const after = e.clientY > r.top + r.height / 2;
      sectionOrder = sectionOrder.filter((x) => x !== dragged);
      sectionOrder.splice(
        sectionOrder.indexOf(id) + (after ? 1 : 0), 0, dragged);
      applySectionOrder();
      saveSectionOrder();
      renderCustomizePanel();
    });
    list.appendChild(row);
  }
  const extras = customizePanel._extras;
  if (extras) {
    extras.textContent = "";
    const clockRow = document.createElement("div");
    clockRow.className = "cp-row";
    const clockName = document.createElement("span");
    clockName.className = "cp-name"; clockName.textContent = "Clock format";
    clockRow.appendChild(clockName);
    for (const fmt of ["24", "12"]) {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "cp-seg" +
        ((homePrefs.clockFormat || "24") === fmt ? " on" : "");
      b.textContent = fmt + "h";
      b.setAttribute("aria-pressed",
        (homePrefs.clockFormat || "24") === fmt ? "true" : "false");
      b.addEventListener("click", () =>
        saveHomePrefsChange({ clockFormat: fmt }));
      clockRow.appendChild(b);
    }
    extras.appendChild(clockRow);
    const engRow = document.createElement("div");
    engRow.className = "cp-row";
    const engName = document.createElement("span");
    engName.className = "cp-name"; engName.textContent = "Search engine";
    const engSel = document.createElement("select");
    engSel.className = "cp-select";
    engSel.setAttribute("aria-label", "Search engine");
    for (const name of Object.keys(ENGINES)) {
      const o = document.createElement("option");
      o.value = name; o.textContent = name;
      o.selected = name === currentEngine();
      engSel.appendChild(o);
    }
    engSel.addEventListener("change", () => chooseEngine(engSel.value));
    engRow.append(engName, engSel);
    extras.appendChild(engRow);
    for (const [label, pref] of [["Clock & date", "showClock"],
        ["Greeting", "showGreeting"], ["Search box", "showSearch"],
        ["Shield status", "showShield"]]) {
      const row = document.createElement("div");
      row.className = "cp-row";
      const name = document.createElement("span");
      name.className = "cp-name"; name.textContent = label;
      const sw = document.createElement("input");
      sw.type = "checkbox"; sw.className = "cp-switch";
      sw.checked = homePrefs[pref] !== false;
      sw.setAttribute("aria-label", "Show " + label);
      sw.addEventListener("change", () =>
        saveHomePrefsChange({ [pref]: !!sw.checked }));
      row.append(name, sw);
      extras.appendChild(row);
    }
  }
  const grid = customizePanel._wallpapers;
  if (grid) {
    grid.textContent = "";
    const cur = homePrefs.wallpaper || "ember";
    for (const [id, label, file] of CUSTOMIZE_WALLPAPERS) {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "cp-wp" + (cur === id ? " on" : "");
      b.title = label;
      b.setAttribute("aria-label", "Wallpaper " + label);
      b.setAttribute("aria-pressed", cur === id ? "true" : "false");
      b.style.backgroundImage = "url(wallpapers/" + file + ")";
      const cap = document.createElement("span");
      cap.textContent = label;
      b.appendChild(cap);
      b.addEventListener("click", () =>
        saveHomePrefsChange({ wallpaper: id }));
      grid.appendChild(b);
    }
    const none = document.createElement("button");
    none.type = "button";
    none.className = "cp-wp cp-wp-none" + (cur === "none" ? " on" : "");
    none.setAttribute("aria-label", "Wallpaper none, plain obsidian");
    none.setAttribute("aria-pressed", cur === "none" ? "true" : "false");
    const cap = document.createElement("span");
    cap.textContent = "None";
    none.appendChild(cap);
    none.addEventListener("click", () =>
      saveHomePrefsChange({ wallpaper: "none" }));
    grid.appendChild(none);
  }
  const colour = customizePanel._colour;
  if (colour && /^#[0-9a-f]{6}$/i.test(homePrefs.customColor || ""))
    colour.value = homePrefs.customColor;
  if (customizePanel._photoLabel)
    customizePanel._photoLabel.classList.toggle(
      "on", homePrefs.wallpaper === "photo");
  const nameInput = customizePanel._nameInput;
  if (nameInput && document.activeElement !== nameInput)
    nameInput.value = homePrefs.name || "";
}
function toggleCustomizePanel() {
  if (!customizePanel) customizePanel = buildCustomizePanel();
  if (customizePanel.hidden) {
    customizePanel.hidden = false;
    /* Reflow Home left of the panel instead of overlaying it
       (verify D2: Focus widget clipped behind the panel). */
    document.body.classList.add("customize-open");
    renderCustomizePanel();
    renderGrips(true); // drag sections on Home while panel is open
  } else closeCustomizePanel();
}
document.addEventListener("click", (e) => {
  if (!customizePanel || customizePanel.hidden) return;
  if (customizePanel.contains(e.target) ||
      e.target.closest("#customize")) return;
  closeCustomizePanel();
});
function closeCustomizePanel() {
  if (!customizePanel || customizePanel.hidden) return;
  customizePanel.hidden = true;
  document.body.classList.remove("customize-open");
  renderGrips(homePrefs.dragRearrange === true);
}

/* ---------- boot ---------- */
const bootStep = (fn) => { try { fn(); } catch { /* widget only */ } };
bootStep(tick);
if (!clockStarted) setInterval(tick, 10000);
bootStep(() => renderTiles(DEFAULT_SITES));
bootStep(renderWeather);
bootStep(() => renderNowPlaying(null, []));
bootStep(wireWidgetMenus);
bootStep(renderEngineBtn);
if (typeof addEventListener === "function")
  addEventListener("resize", () =>
    bootStep(() => renderTiles(currentSites)));
/* Weather/Focus load from applyHomePrefs once toggles are known. */
store.get(["oxideHomeSectionOrder"]).then((r) => {
  if (r.oxideHomeSectionOrder && !homePrefs.sectionOrder) {
    sectionOrder = healOrder(r.oxideHomeSectionOrder);
    applySectionOrder();
  }
}).catch(() => {});
if (hasBrowser) {
  const bootLoad = browser.storage.local.get(
    ["oxideShortcuts", "oxideHomePrefs"]);
  if (window.OxideState)
    OxideState.busy(document.querySelector("main"), bootLoad,
      "Loading Home…");
  bootLoad
    .then((r) => {
      const s = validSites(r.oxideShortcuts);
      if (s) renderTiles(s);
      applyHomePrefs(r.oxideHomePrefs);
    }).catch(() => applyHomePrefs({}));
  browser.storage.onChanged.addListener((changes) => {
    if (changes.oxideHomePrefs)
      applyHomePrefs(changes.oxideHomePrefs.newValue);
    if (changes.oxideShortcuts) {
      const s = validSites(changes.oxideShortcuts.newValue);
      if (s) renderTiles(s);
    }
    if (changes.oxideWallpaperPhoto) applyWallpaperPhoto();
  });
}
if (!hasBrowser) applyHomePrefs({});
