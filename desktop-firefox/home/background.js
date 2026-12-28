"use strict";
// Toolbar Home button: go Home in the SAME tab/window, like Chrome/Brave.
if (typeof browser !== "undefined" && browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab => {
    // Private windows never get normal Home (history/top sites);
    // native chrome intercepts first, this is the fallback.
    if (tab && tab.incognito) {
      browser.tabs.update(tab.id, { url: "about:privatebrowsing" });
      return;
    }
    browser.tabs.update(tab.id,
      { url: browser.runtime.getURL("home.html") });
  });
}

/* Cross-extension wiring: onboarding (engine/accent/language/Shield) and
   the Settings Shield panel live in other extensions. They send
   {type:"oxide-apply", scope:"home", values} here; sender whitelisted,
   values stored for home.js. This is what makes onboarding choices
   actually change Home. */
if (typeof browser !== "undefined" && browser.runtime?.onMessageExternal) {
  const SENDERS = new Set(["onboarding@oxide.orin", "settings@oxide.orin",
    "shield@oxide.orin"]);
  browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
    if (!SENDERS.has(sender?.id)) return;
    if (msg?.type !== "oxide-apply" || msg.scope !== "home") return;
    const v = msg.values || {};
    const { oxideHomePrefs = {} } = await browser.storage.local.get("oxideHomePrefs");
    const next = { ...oxideHomePrefs };
    if (typeof v.engine === "string" && v.engine.length <= 64 &&
        /^[a-z0-9._-]+$/i.test(v.engine)) next.engine = v.engine;
    if (typeof v.accentHex === "string" && /^#[0-9a-f]{6}$/i.test(v.accentHex))
      next.accentHex = v.accentHex;
    if (typeof v.language === "string" &&
        /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(v.language))
      next.language = v.language;
    if (typeof v.shield === "boolean") next.shieldOn = v.shield;
    if (typeof v.master === "boolean") next.shieldOn = v.master;
    if (Array.isArray(v.shortcuts))
      next.shortcuts = v.shortcuts
        .filter((t) => Array.isArray(t) && /^https?:\/\//i.test(t[1] || ""))
        .map((t) => {
          try {
            const u = new URL(t[1]);
            u.username = ""; u.password = "";
            return [String(t[0] || u.hostname).slice(0, 80),
              u.href.slice(0, 4096)];
          } catch { return null; }
        })
        .filter(Boolean).slice(0, 16);
    if (typeof v.searchTemplate === "string" &&
        /^https:\/\/[^\s]+%s/.test(v.searchTemplate))
      next.searchTemplate = v.searchTemplate;
    if (typeof v.name === "string") next.name = v.name.slice(0, 40);
    for (const k of ["showGreeting", "showWeather", "showNowPlaying",
        "showFocus", "showShieldStats", "showJumpBackIn",
        "showTopSites", "dragRearrange", "showShield", "bangs",
        "searchNewTab"])
      if (typeof v[k] === "boolean") next[k] = v[k];
    if (Array.isArray(v.sectionOrder))
      next.sectionOrder = v.sectionOrder.filter((x) =>
        ["shortcuts", "weather", "nowPlaying", "focus", "shield",
         "jump", "topSites"].includes(x));
    if (typeof v.showClock === "boolean") next.showClock = v.showClock;
    if (["small", "medium", "large"].includes(v.fontSize))
      next.fontSize = v.fontSize;
    if (typeof v.showShortcuts === "boolean") next.showShortcuts = v.showShortcuts;
    if (typeof v.showSearch === "boolean") next.showSearch = v.showSearch;
    if (["ember", "misty_lake", "ocean_twilight", "lavender_valley",
        "desert_stars", "forest_dawn", "aurora_lake", "bamboo_rain",
        "rose_clouds", "photo", "image", "custom", "none"]
        .includes(v.wallpaper))
      next.wallpaper = v.wallpaper;
    if (typeof v.customColor === "string" && /^#[0-9a-f]{6}$/i.test(v.customColor))
      next.customColor = v.customColor;
    await browser.storage.local.set({ oxideHomePrefs: next });
    return true;
  });
}
