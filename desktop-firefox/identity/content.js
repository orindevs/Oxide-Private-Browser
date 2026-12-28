"use strict";
/* Oxide Identity Shield — fingerprint mocking (Qasim approved 2026-12-26).
   Mocks: canvas, WebGL, audio, fonts, screen, CPU/RAM, timezone/language,
   battery/sensors, plugins. NEVER mocks IP, cookies, network or mouse.
   Presets: balanced (light, less breakage) / maximum (all surfaces,
   uniform values) / custom (per-surface toggles + chosen PC/RAM/CPU/
   screen/GPU/timezone/language values from Identity Shield page).
   Runs at document_start; settings read from storage.local, so a page
   that fingerprints in its very first script may race the storage read —
   the shipped fork will also set Firefox FPP/RFP prefs at chrome level
   (profile/user.js) which have no such race. */
(async () => {
  let cfg = { preset: "balanced", toggles: {}, custom: {}, sites: [],
    seed: "" };
  try {
    const r = await browser.storage.local.get(
      ["oxideIdentity-level", "oxideIdentity-toggles", "oxideIdentity-custom", "oxideIdentity-sites", "oxideIdentity-seed"]);
    const lvl = r["oxideIdentity-level"];
    cfg.preset = { standard: "balanced", strict: "maximum", off: "off" }[lvl] ||
      (["balanced", "maximum", "custom", "off"].includes(lvl)
        ? lvl : "balanced");
    cfg.toggles = r["oxideIdentity-toggles"] || {};
    cfg.custom = r["oxideIdentity-custom"] || {};
    cfg.sites = (Array.isArray(r["oxideIdentity-sites"])
      ? r["oxideIdentity-sites"] : []).filter((s) => {
        const h = String(s?.host || "").toLowerCase();
        return h.includes(".") &&
          !["com","net","org","io","co.uk","org.uk","com.au","co.nz",
            "github.io","pages.dev","workers.dev","vercel.app",
            "netlify.app","herokuapp.com","appspot.com","web.app",
            "blogspot.com","wordpress.com"].includes(h) &&
          /^[a-z0-9.-]+$/.test(h);
      }).slice(0, 500);
    cfg.seed = String(r["oxideIdentity-seed"] || "");
  } catch (e) { /* defaults */ }
  const host = location.hostname;
  const site = cfg.sites.find(s => host === s.host || host.endsWith("." + s.host));
  // A per-site rule never silently overrides a global Off.
  if (site && cfg.preset !== "off") {
    const mode = { standard: "balanced", strict: "maximum", off: "off" }[site.mode] ||
      site.mode;
    if (["balanced", "maximum", "custom"].includes(mode))
      cfg.preset = mode;
  }
  if (cfg.preset === "off") return;

  const ALL = ["canvas","webgl","audio","fonts","screen","hardware","timezone","language","device","navigator","mediaDevices","speechVoices","hideExtensions","location","motionSensors","battery","letterbox"];
  const on = id => cfg.preset === "off" ? false
    : cfg.preset === "maximum" ? (id === "location" ? !!cfg.toggles[id] : true)
    : cfg.preset === "custom" ? (id === "location" ? !!cfg.toggles[id] : cfg.toggles[id] !== false)
    : !["screen","timezone","language","location","letterbox","device"].includes(id) && cfg.toggles[id] !== false; // balanced
  const c = Object.assign({
    ram: 8, cpu: 4, screen: "1920x1080", dpr: 1,
    gpu: "ANGLE (Intel, Intel(R) UHD Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (Intel)", timezone: "UTC", language: "en-US",
    platform: "Win32", noise: "low", uaStyle: "firefox",
    mockLat: 47.3769, mockLon: 8.5417, mockJitterKm: 0,
    fontSet: "common", mediaProfile: "none", voiceSet: "none",
    batteryLevel: "hidden", touchPoints: 0
  }, cfg.custom);
  // Clamp stored custom values before they reach page world.
  const clampNum = (v, lo, hi, dflt) => Number.isFinite(Number(v))
    ? Math.min(hi, Math.max(lo, Number(v))) : dflt;
  c.ram = clampNum(c.ram, 1, 64, 8);
  c.cpu = clampNum(c.cpu, 1, 32, 4);
  c.dpr = clampNum(c.dpr, 0.5, 4, 1);
  c.touchPoints = Math.round(clampNum(c.touchPoints, 0, 10, 0));
  c.mockLat = clampNum(c.mockLat, -90, 90, 47.3769);
  c.mockLon = clampNum(c.mockLon, -180, 180, 8.5417);
  c.mockJitterKm = clampNum(c.mockJitterKm, 0, 100, 0);
  if (!/^\d{3,5}x\d{3,5}$/.test(String(c.screen))) c.screen = "1920x1080";
  for (const k of ["gpu", "gpuVendor", "timezone", "language", "platform"])
    c[k] = String(c[k] || "").slice(0, 200);
  if (!/^[a-z]{2,3}(-[A-Za-z]{2,4})?$/.test(c.language)) c.language = "en-US";
  if (!/^[A-Za-z_]+(\/[A-Za-z_+-]+)+$|^UTC$/.test(c.timezone)) c.timezone = "UTC";
  const active = Object.fromEntries(ALL.map(id => [id, on(id)]));

  // Inject into page world. JSON config is data only.
  // Only a hash of the seed enters page world, never the raw seed:
  // the page must not learn the persistent value itself.
  let seedHash = 0;
  for (const ch of String(cfg.seed || ""))
    seedHash = ((seedHash * 31) + ch.charCodeAt(0)) >>> 0;
  const code = `(${pageMock.toString()})(${JSON.stringify({ active, c, seedHash })})`;
  try {
    const s = document.createElement("script");
    s.textContent = code;
    (document.documentElement || document.head).appendChild(s);
    s.remove();
  } catch (e) { /* CSP may block inline on some pages; FPP prefs still apply */ }

  function pageMock(cfg) {
    const { active, c } = cfg;
    // Burn identity rotates this seed; canvas/audio noise is derived
    // from it, so burning really changes the fingerprint. No seed =
    // the uniform default pattern every Oxide user shares.
    const seedHash = Number(cfg.seedHash) >>> 0;
    const def = (obj, prop, value) => {
      try { Object.defineProperty(obj, prop, { get: () => value, configurable: true, enumerable: true }); } catch (e) {}
    };
    // Deterministic tiny noise (uniform across Oxide users, per-origin salt
    // would re-identify; uniform = blend in, like resistFingerprinting).
    const ampBase = { off: 0, low: 1, medium: 2, high: 3 }[c.noise] ?? 1;
    const amp = ampBase === 0 ? 0
      : ampBase + (seedHash % 3); // seed shifts the noise pattern
    if (active.canvas) {
      const origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      const origGetImageData = CanvasRenderingContext2D.prototype.getImageData;
      const jitter = (canvas) => {
        try {
          const x = canvas.getContext("2d"); if (!x || !canvas.width) return;
          const img = origGetImageData.call(x, 0, 0, Math.min(canvas.width, 16), Math.min(canvas.height, 16));
          for (let i = 0; i < img.data.length; i += 4)
            img.data[i] = (img.data[i] + amp + ((i >> 2) + seedHash) % 2) & 255;
          x.putImageData(img, 0, 0);
        } catch (e) {}
      };
      HTMLCanvasElement.prototype.toDataURL = function (...a) { jitter(this); return origToDataURL.apply(this, a); };
      CanvasRenderingContext2D.prototype.getImageData = function (...a) {
        const img = origGetImageData.apply(this, a);
        for (let i = 0; i < img.data.length; i += 16) img.data[i] = (img.data[i] + amp) & 255;
        return img;
      };
    }
    if (active.webgl) {
      for (const proto of [window.WebGLRenderingContext, window.WebGL2RenderingContext].filter(Boolean)) {
        const orig = proto.prototype.getParameter;
        proto.prototype.getParameter = function (p) {
          if (p === 37445) return c.gpuVendor;   // UNMASKED_VENDOR_WEBGL
          if (p === 37446) return c.gpu;          // UNMASKED_RENDERER_WEBGL
          if (p === this.VENDOR) return "WebKit";
          if (p === this.RENDERER) return "WebKit WebGL";
          return orig.call(this, p);
        };
        const origExt = proto.prototype.getSupportedExtensions;
        proto.prototype.getSupportedExtensions = function () {
          return (origExt.call(this) || []).filter(e => e !== "WEBGL_debug_renderer_info");
        };
      }
    }
    if (active.audio && window.AnalyserNode) {
      const origF = AnalyserNode.prototype.getFloatFrequencyData;
      AnalyserNode.prototype.getFloatFrequencyData = function (arr) {
        origF.call(this, arr);
        for (let i = 0; i < arr.length; i += 8) arr[i] += amp * 0.0001;
      };
      const origB = AnalyserNode.prototype.getByteFrequencyData;
      AnalyserNode.prototype.getByteFrequencyData = function (arr) {
        origB.call(this, arr);
        for (let i = 0; i < arr.length; i += 8) arr[i] = Math.min(255, arr[i] + amp);
      };
    }
    if (active.fonts && document.fonts) {
      const SETS = {
        common: ["arial","helvetica","times new roman","times","courier new","courier","verdana","georgia","tahoma","trebuchet ms","impact","comic sans ms","segoe ui","roboto","noto sans","dejavu sans","liberation sans"],
        windows: ["arial","calibri","cambria","consolas","courier new","georgia","segoe ui","tahoma","times new roman","trebuchet ms","verdana","comic sans ms","impact","palatino linotype","lucida console"],
        mac: ["helvetica","helvetica neue","arial","times","courier","georgia","verdana","menlo","monaco","sf pro text","avenir","futura","gill sans"],
        linux: ["dejavu sans","dejavu serif","dejavu sans mono","liberation sans","liberation serif","noto sans","noto serif","ubuntu","cantarell","fira sans"],
        minimal: [] };
      const COMMON = (SETS[c.fontSet] || SETS.common)
        .concat(["sans-serif","serif","monospace"]);
      const origCheck = document.fonts.check.bind(document.fonts);
      document.fonts.check = (font, text) => {
        const fam = String(font).replace(/.*?(?:\d+(?:\.\d+)?(?:px|pt|em|rem)\s+)/, "")
          .replace(/["']/g, "").split(",")[0].trim().toLowerCase();
        return COMMON.includes(fam) ? origCheck(font, text) : false;
      };
    }
    if (active.screen) {
      const [w, h] = String(c.screen).split("x").map(Number);
      def(screen, "width", w); def(screen, "height", h);
      def(screen, "availWidth", w); def(screen, "availHeight", h);
      def(screen, "colorDepth", 24); def(screen, "pixelDepth", 24);
      def(window, "devicePixelRatio", Number(c.dpr) || 1);
    }
    if (active.letterbox) {
      // Engine letterboxing draws the real grey margins (Maximum /
      // Private, native pref); this rounds the reported viewport to
      // the same 200x100 bucket so scripts see the common size too.
      const bw = Math.max(200, Math.floor(window.innerWidth / 200) * 200);
      const bh = Math.max(100, Math.floor(window.innerHeight / 100) * 100);
      def(window, "innerWidth", bw); def(window, "innerHeight", bh);
      def(window, "outerWidth", bw); def(window, "outerHeight", bh);
    }
    if (active.hardware) {
      def(navigator, "hardwareConcurrency", Number(c.cpu) || 4);
      def(navigator, "deviceMemory", Number(c.ram) || 8);
      def(navigator, "maxTouchPoints", Number(c.touchPoints) || 0);
      def(navigator, "platform", c.platform);
    }
    if (active.language) {
      def(navigator, "language", c.language);
      def(navigator, "languages", Object.freeze([c.language, c.language.split("-")[0]]));
    }
    if (active.timezone) {
      const OrigDTF = Intl.DateTimeFormat;
      Intl.DateTimeFormat = function (locales, options) {
        return new OrigDTF(locales || c.language,
          Object.assign({}, options, { timeZone: (options && options.timeZone) || c.timezone }));
      };
      Intl.DateTimeFormat.prototype = OrigDTF.prototype;
      Intl.DateTimeFormat.supportedLocalesOf = OrigDTF.supportedLocalesOf;
    }
    if (active.device) {
      const osPart = c.platform === "MacIntel"
        ? "Macintosh; Intel Mac OS X 10_15_7"
        : c.platform === "Linux x86_64" ? "X11; Linux x86_64"
        : "Windows NT 10.0; Win64; x64";
      // Keep these current with each ESR bump: an old Chrome/Safari
      // version (or Chromium client hints beside a Firefox UA) makes
      // Google and friends serve the old basic layout. Balanced never
      // reaches here (device surface off): it keeps the real modern
      // engine UA + header, which is both less breakage and less
      // fingerprintable than an inconsistent spoof.
      const CHROME = "143";
      const ua = c.uaStyle === "chrome"
        ? "Mozilla/5.0 (" + osPart + ") AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" + CHROME + ".0.0.0 Safari/537.36"
        : c.uaStyle === "edge"
        ? "Mozilla/5.0 (" + osPart + ") AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" + CHROME + ".0.0.0 Safari/537.36 Edg/" + CHROME + ".0.0.0"
        : c.uaStyle === "safari"
        ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Safari/605.1.15"
        : "Mozilla/5.0 (" + osPart + "; rv:153.0) Gecko/20100101 Firefox/153.0";
      def(navigator, "userAgent", ua);
      def(navigator, "appVersion", ua.replace(/^Mozilla\//, ""));
      if (c.uaStyle === "chrome" || c.uaStyle === "edge") {
        const plat = c.platform === "MacIntel" ? "macOS"
          : c.platform === "Linux x86_64" ? "Linux" : "Windows";
        const brandName = c.uaStyle === "edge" ? "Microsoft Edge" : "Google Chrome";
        const brands = Object.freeze([
          Object.freeze({ brand: "Not?A_Brand", version: "24" }),
          Object.freeze({ brand: "Chromium", version: CHROME }),
          Object.freeze({ brand: brandName, version: CHROME })]);
        const full = Object.freeze(brands.map(b => Object.freeze(
          { brand: b.brand, version: b.version + ".0.0.0" })));
        const low = { brands, mobile: false, platform: plat };
        try { def(navigator, "userAgentData", Object.freeze({
          brands, mobile: false, platform: plat,
          getHighEntropyValues: async (hints) => {
            const all = Object.assign({}, low, {
              platformVersion: plat === "Windows" ? "15.0.0"
                : plat === "macOS" ? "15.2.0" : "6.8.0",
              architecture: plat === "macOS" ? "arm" : "x86",
              bitness: "64", model: "", uaFullVersion: CHROME + ".0.0.0",
              fullVersionList: full, wow64: false, formFactors: ["Desktop"] });
            if (!Array.isArray(hints) || !hints.length) return all;
            const out = Object.assign({}, low);
            for (const h of hints) if (h in all) out[h] = all[h];
            return out;
          },
          toJSON: () => ({ brands, mobile: false, platform: plat }) })); } catch (e) {}
      } else {
        // Firefox/Safari expose no UA client hints; defining Chromium
        // hints beside their UA is the inconsistency that broke sites.
        try { def(navigator, "userAgentData", undefined); } catch (e) {}
      }
    }
    if (active.navigator) {
      def(navigator, "vendor", ["chrome","edge"].includes(c.uaStyle) ? "Google Inc." : c.uaStyle === "safari" ? "Apple Computer, Inc." : "");
      def(navigator, "product", "Gecko");
      def(navigator, "maxTouchPoints", Number(c.touchPoints) || 0);
      def(navigator, "doNotTrack", "1");
      def(navigator, "cookieEnabled", true); // cookies themselves never mocked
      def(navigator, "onLine", true);
    }
    if (active.mediaDevices && navigator.mediaDevices) {
      const DEV = {
        none: [],
        laptop: [["videoinput","Integrated Camera"],["audioinput","Microphone Array"],["audiooutput","Speakers"]],
        usb: [["videoinput","USB Webcam"],["audioinput","USB Headset Microphone"],["audiooutput","USB Headset"]],
        studio: [["videoinput","Studio Camera"],["audioinput","Studio Microphone"],["audiooutput","Studio Monitors"]] };
      const list = (DEV[c.mediaProfile] || []).map(([kind, label], i) =>
        Object.freeze({ kind, label, deviceId: "", groupId: "oxide" + i,
          toJSON() { return { kind, label, deviceId: "", groupId: "oxide" + i }; } }));
      try { navigator.mediaDevices.enumerateDevices = async () => list.slice(); } catch (e) {}
    }
    if (active.speechVoices && window.speechSynthesis) {
      const V = {
        none: [],
        english: [["Microsoft David","en-US"],["Microsoft Zira","en-US"],["Google US English","en-US"]],
        multilingual: [["Microsoft David","en-US"],["Microsoft Zira","en-US"],["Google US English","en-US"],["Google Deutsch","de-DE"],["Google español","es-ES"],["Google français","fr-FR"],["Google हिन्दी","hi-IN"],["Google 日本語","ja-JP"]],
        windows: [["Microsoft David","en-US"],["Microsoft Zira","en-US"],["Microsoft Mark","en-US"]],
        mac: [["Samantha","en-US"],["Alex","en-US"],["Daniel","en-GB"]] };
      const voices = (V[c.voiceSet] || []).map(([name, lang], i) =>
        Object.freeze({ name, lang, voiceURI: name, localService: true,
          default: i === 0 }));
      try { speechSynthesis.getVoices = () => voices.slice(); } catch (e) {}
    }
    if (active.hideExtensions) {
      // Remove extension-probe globals pages use to detect add-ons.
      try { delete window.chrome; } catch (e) {}
      try { def(navigator, "plugins", Object.freeze([]));
        def(navigator, "mimeTypes", Object.freeze([])); } catch (e) {}
    }
    if (active.location && navigator.geolocation) {
      const jitter = Number(c.mockJitterKm) || 0;
      const dLat = jitter ? (Math.random() - 0.5) * 2 * jitter / 111 : 0;
      const dLon = jitter ? (Math.random() - 0.5) * 2 * jitter / 85 : 0;
      const pos = { coords: { latitude: Number(c.mockLat) + dLat,
          longitude: Number(c.mockLon) + dLon, accuracy: 100,
          altitude: null, altitudeAccuracy: null, heading: null, speed: null },
        timestamp: Date.now() };
      navigator.geolocation.getCurrentPosition = (ok) => { if (ok) ok(pos); };
      navigator.geolocation.watchPosition = (ok) => { if (ok) ok(pos); return 1; };
      navigator.geolocation.clearWatch = () => {};
    }
    if (active.motionSensors) {
      for (const ev of ["devicemotion", "deviceorientation",
          "deviceorientationabsolute"]) {
        const orig = window.addEventListener;
        window.addEventListener = function (type, ...rest) {
          if (type === ev) return;
          return orig.call(this, type, ...rest);
        };
      }
    }
    if (active.battery) {
      if (c.batteryLevel && c.batteryLevel !== "hidden") {
        const lvl = Math.min(100, Math.max(0, Number(c.batteryLevel) || 0)) / 100;
        const charging = lvl >= 1 || Number(c.batteryLevel) === 25;
        try { def(navigator, "getBattery", async () => Object.freeze({
          charging, chargingTime: charging ? 3600 : Infinity,
          dischargingTime: charging ? Infinity : 14400, level: lvl,
          addEventListener() {}, removeEventListener() {} })); } catch (e) {}
      } else {
        try { delete Navigator.prototype.getBattery; } catch (e) {}
      }
      def(navigator, "plugins", Object.freeze([]));
      def(navigator, "mimeTypes", Object.freeze([]));
    }
  }
})();
