"use strict";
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
if (typeof browser !== "undefined" && browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab =>
    openSettingsPanel(tab, "privacy/identity", "identity.html"));
}

/* Cross-extension wiring: the Settings Identity panel and Shield's
   fingerprint toggle live in other extensions whose storage this slice
   cannot read. They send {type:"oxide-apply", scope:"identity", values}
   to identity@oxide.orin; sender id is whitelisted, values are mapped
   onto the exact storage keys content.js reads. */
const OXIDE_SENDERS = new Set(["settings@oxide.orin", "shield@oxide.orin",
  "onboarding@oxide.orin"]);
const GPU_MAP = {
  "Intel UHD (common)": ["ANGLE (Intel, Intel(R) UHD Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)", "Google Inc. (Intel)"],
  "Intel Iris Xe": ["ANGLE (Intel, Intel(R) Iris(R) Xe Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)", "Google Inc. (Intel)"],
  "NVIDIA RTX 4060": ["ANGLE (NVIDIA, NVIDIA GeForce RTX 4060 Direct3D11 vs_5_0 ps_5_0, D3D11)", "Google Inc. (NVIDIA)"],
  "AMD Radeon": ["ANGLE (AMD, AMD Radeon(TM) Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)", "Google Inc. (AMD)"],
  "Apple M1": ["ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)", "Google Inc. (Apple)"],
};
// Full profile: platform, screen, scaling, memory, cores, touch,
// fonts, devices, voices, battery and graphics move together.
const PC_MAP = {
  "Common Windows laptop": { platform: "Win32", screen: "1536x864",
    dpr: 1.25, ram: 8, cpu: 4, touchPoints: 0, fontSet: "windows",
    mediaProfile: "laptop", voiceSet: "windows", batteryLevel: "87",
    uaStyle: "firefox",
    gpu: "ANGLE (Intel, Intel(R) UHD Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (Intel)" },
  "Windows desktop": { platform: "Win32", screen: "2560x1440",
    dpr: 1, ram: 16, cpu: 8, touchPoints: 0, fontSet: "windows",
    mediaProfile: "usb", voiceSet: "windows", batteryLevel: "hidden",
    uaStyle: "firefox",
    gpu: "ANGLE (NVIDIA, NVIDIA GeForce RTX 4060 Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (NVIDIA)" },
  "Linux desktop": { platform: "Linux x86_64", screen: "1920x1080",
    dpr: 1, ram: 16, cpu: 8, touchPoints: 0, fontSet: "linux",
    mediaProfile: "usb", voiceSet: "english", batteryLevel: "hidden",
    uaStyle: "firefox", gpu: "Mesa Intel(R) UHD Graphics 620 (KBL GT2)",
    gpuVendor: "Google Inc. (Intel)" },
  "Mac": { platform: "MacIntel", screen: "1512x982", dpr: 2,
    ram: 16, cpu: 8, touchPoints: 0, fontSet: "mac",
    mediaProfile: "laptop", voiceSet: "mac", batteryLevel: "87",
    uaStyle: "safari",
    gpu: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)",
    gpuVendor: "Google Inc. (Apple)" },
};
const PROFILE_IDS = {
  laptop: "laptop", desktop: "desktop", gaming: "gaming",
  ultrabook: "ultrabook", linux: "linux", linuxLaptop: "linuxLaptop",
  chromebook: "chromebook", mac: "mac", macPro: "macPro",
  imac: "imac",
  "Common Windows laptop": "laptop", "Windows desktop": "desktop",
  "Windows gaming PC": "gaming", "Windows ultrabook": "ultrabook",
  "Linux desktop": "linux", "Linux laptop": "linuxLaptop",
  "Chromebook": "chromebook", "MacBook Air": "mac",
  "MacBook Pro": "macPro", "iMac": "imac", "Mac": "mac",
};
const PROFILE_VALUES = {
  laptop: PC_MAP["Common Windows laptop"],
  desktop: PC_MAP["Windows desktop"],
  linux: PC_MAP["Linux desktop"],
  mac: PC_MAP["Mac"],
  gaming: { platform: "Win32", screen: "2560x1440", dpr: 1, ram: 32,
    cpu: 16, touchPoints: 0, fontSet: "windows",
    mediaProfile: "studio", voiceSet: "windows",
    batteryLevel: "hidden", uaStyle: "firefox",
    gpu: "ANGLE (NVIDIA, NVIDIA GeForce RTX 4070 Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (NVIDIA)" },
  ultrabook: { platform: "Win32", screen: "1920x1200", dpr: 1.25,
    ram: 16, cpu: 8, touchPoints: 10, fontSet: "windows",
    mediaProfile: "laptop", voiceSet: "windows",
    batteryLevel: "64", uaStyle: "firefox",
    gpu: "ANGLE (Intel, Intel(R) Iris(R) Xe Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (Intel)" },
  linuxLaptop: { platform: "Linux x86_64", screen: "1366x768", dpr: 1,
    ram: 8, cpu: 4, touchPoints: 0, fontSet: "linux",
    mediaProfile: "laptop", voiceSet: "english",
    batteryLevel: "64", uaStyle: "firefox",
    gpu: "Mesa Intel(R) UHD Graphics 620 (KBL GT2)",
    gpuVendor: "Google Inc. (Intel)" },
  chromebook: { platform: "Linux x86_64", screen: "1366x768", dpr: 1,
    ram: 4, cpu: 4, touchPoints: 10, fontSet: "common",
    mediaProfile: "laptop", voiceSet: "english",
    batteryLevel: "87", uaStyle: "chrome",
    gpu: "ANGLE (Intel, Intel(R) UHD Graphics 620 Direct3D11 vs_5_0 ps_5_0, D3D11)",
    gpuVendor: "Google Inc. (Intel)" },
  macPro: { platform: "MacIntel", screen: "1728x1117", dpr: 2,
    ram: 32, cpu: 12, touchPoints: 0, fontSet: "mac",
    mediaProfile: "laptop", voiceSet: "mac", batteryLevel: "64",
    uaStyle: "safari",
    gpu: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
    gpuVendor: "Google Inc. (Apple)" },
  imac: { platform: "MacIntel", screen: "2560x1440", dpr: 2,
    ram: 16, cpu: 8, touchPoints: 0, fontSet: "mac",
    mediaProfile: "usb", voiceSet: "mac", batteryLevel: "hidden",
    uaStyle: "safari",
    gpu: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)",
    gpuVendor: "Google Inc. (Apple)" },
};
// Every customizable value, validated. Settings/native may send the
// display label ("8 GB", "1920 × 1080") or the raw value; both land.
// Choosing a value turns its surface on and switches to Custom
// (unless a preset was sent in the same message), so a dropdown
// can never look changed while the page mock ignores it.
const CUSTOM_ENUMS = {
  noise: ["off", "low", "medium", "high"],
  uaStyle: ["firefox", "chrome", "edge", "safari"],
  fontSet: ["common", "windows", "mac", "linux", "minimal"],
  mediaProfile: ["none", "laptop", "usb", "studio"],
  voiceSet: ["none", "english", "multilingual", "windows", "mac"],
  platform: ["Win32", "MacIntel", "Linux x86_64"],
};
const VALUE_SURFACES = {
  profile: ["device", "screen", "hardware"], pc: ["device", "screen", "hardware"],
  ram: ["hardware"], cpu: ["hardware"], screen: ["screen"],
  dpr: ["screen"], gpu: ["webgl"], timezone: ["timezone"],
  tz: ["timezone"], language: ["language"], noise: ["canvas", "audio"],
  uaStyle: ["device"], fontSet: ["fonts"],
  mediaProfile: ["mediaDevices"], voiceSet: ["speechVoices"],
  batteryLevel: ["battery"], touchPoints: ["navigator", "hardware"],
  platform: ["hardware", "device"],
};
async function applyIdentityValues(values) {
  if (!values || typeof values !== "object") return;
  // Accept a nested custom bag too (native identityCustomValues shape).
  const v = { ...values, ...(values.custom && typeof values.custom === "object"
    ? values.custom : {}) };
  const cur = await browser.storage.local.get(
    ["oxideIdentity-toggles", "oxideIdentity-custom",
     "oxideIdentity-level"]);
  const toggles = { ...(cur["oxideIdentity-toggles"] || {}) };
  const custom = { ...(cur["oxideIdentity-custom"] || {}) };
  const patch = {};
  const SURFACES = ["canvas","webgl","audio","fonts","screen","hardware","timezone","language","device","navigator","mediaDevices","speechVoices","hideExtensions","location","motionSensors","battery","letterbox"];
  let togglesChanged = false, customChanged = false;
  const enableFor = (key) => {
    for (const s of VALUE_SURFACES[key] || [])
      if (toggles[s] !== true) { toggles[s] = true; togglesChanged = true; }
  };
  for (const k of SURFACES)
    if (typeof v[k] === "boolean") { toggles[k] = v[k]; togglesChanged = true; }
  // Shield fingerprint toggle: off -> Off; on -> restore Balanced
  // only from Off, never downgrade Maximum/Custom to Balanced.
  if (typeof v.fingerprint === "boolean") {
    if (!v.fingerprint) patch["oxideIdentity-level"] = "off";
    else if ((cur["oxideIdentity-level"] || "balanced") === "off")
      patch["oxideIdentity-level"] = "balanced";
  }
  if (["balanced","maximum","custom","off"].includes(v.preset))
    patch["oxideIdentity-level"] = v.preset;
  const profileId = PROFILE_IDS[v.profile] || PROFILE_IDS[v.pc];
  if (profileId && PROFILE_VALUES[profileId]) {
    Object.assign(custom, PROFILE_VALUES[profileId]);
    custom.profile = profileId; customChanged = true;
    enableFor("profile");
  }
  const ram = parseInt(v.ram, 10);
  if (ram >= 1 && ram <= 64) { custom.ram = ram; customChanged = true; enableFor("ram"); }
  const cpu = parseInt(v.cpu, 10);
  if (cpu >= 1 && cpu <= 32) { custom.cpu = cpu; customChanged = true; enableFor("cpu"); }
  const screenM = String(v.screen || "").replace(/\s/g, "")
    .replace("×", "x").match(/^(\d{3,5})x(\d{3,5})$/);
  if (screenM) {
    custom.screen = screenM[1] + "x" + screenM[2];
    customChanged = true; enableFor("screen");
  }
  const dpr = parseFloat(String(v.dpr ?? "").replace("×", ""));
  if (dpr >= 0.5 && dpr <= 4) { custom.dpr = dpr; customChanged = true; enableFor("dpr"); }
  if (GPU_MAP[v.gpu]) {
    [custom.gpu, custom.gpuVendor] = GPU_MAP[v.gpu];
    customChanged = true; enableFor("gpu");
  } else if (typeof v.gpu === "string" && v.gpu.length > 8 &&
      v.gpu.length < 200 && !/[<>"']/.test(v.gpu)) {
    custom.gpu = v.gpu;
    custom.gpuVendor = typeof v.gpuVendor === "string" &&
      v.gpuVendor.length < 80 ? v.gpuVendor
      : v.gpu.includes("NVIDIA") ? "Google Inc. (NVIDIA)"
      : v.gpu.includes("AMD") ? "Google Inc. (AMD)"
      : v.gpu.includes("Apple") ? "Google Inc. (Apple)"
      : "Google Inc. (Intel)";
    customChanged = true; enableFor("gpu");
  }
  const tz = v.timezone || v.tz;
  if (typeof tz === "string" &&
      /^[A-Za-z_]+(\/[A-Za-z_+-]+)+$|^UTC$/.test(tz)) {
    custom.timezone = tz; customChanged = true; enableFor("timezone");
  }
  if (typeof v.language === "string" &&
      /^[a-z]{2,3}(-[A-Za-z]{2,4})?$/.test(v.language)) {
    custom.language = v.language; customChanged = true;
    enableFor("language");
  }
  for (const [key, allowed] of Object.entries(CUSTOM_ENUMS))
    if (allowed.includes(v[key])) {
      custom[key] = v[key]; customChanged = true; enableFor(key);
    }
  if (v.batteryLevel !== undefined) {
    const b = String(v.batteryLevel).replace(/%.*$/, "").trim();
    if (b === "hidden" || (/^\d{1,3}$/.test(b) && +b <= 100)) {
      custom.batteryLevel = b; customChanged = true;
      enableFor("batteryLevel");
    }
  }
  const touch = parseInt(v.touchPoints, 10);
  if (touch >= 0 && touch <= 10) {
    custom.touchPoints = touch; customChanged = true;
    enableFor("touchPoints");
  }
  const geoRanges = { mockLat: [-90, 90], mockLon: [-180, 180],
    mockJitterKm: [0, 100] };
  for (const key of Object.keys(geoRanges))
    if (Number.isFinite(Number(v[key])) && v[key] !== undefined &&
        v[key] !== "") {
      const [lo, hi] = geoRanges[key];
      custom[key] = Math.min(hi, Math.max(lo, Number(v[key])));
      customChanged = true;
    }
  if (customChanged) {
    patch["oxideIdentity-custom"] = custom;
    // A chosen value must actually apply: Custom preset, unless the
    // same message explicitly chose a preset.
    if (!["balanced","maximum","custom","off"].includes(v.preset) &&
        typeof v.fingerprint !== "boolean")
      patch["oxideIdentity-level"] = "custom";
  }
  if (togglesChanged) patch["oxideIdentity-toggles"] = toggles;
  if (Object.keys(patch).length) await browser.storage.local.set(patch);
  return patch;
}
if (typeof browser !== "undefined" && browser.runtime?.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener((msg, sender) => {
    if (!OXIDE_SENDERS.has(sender?.id)) return;
    if (msg?.type === "oxide-apply" && msg.scope === "identity")
      return applyIdentityValues(msg.values).then(() => true);
  });
}
