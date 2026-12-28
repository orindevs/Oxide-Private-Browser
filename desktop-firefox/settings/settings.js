// Oxide Settings slice 11 — Settings: 16 languages + accent picker.
// Same 16 languages and accent presets as Oxide Android/Desktop.
// Stored on-device only (browser.storage.local in the extension,
// localStorage when opened as a plain page). No account, no telemetry.
"use strict";

// [code, native name, rtl] — order matches Desktop i18n.js
const LANGUAGES = [
  ["en", "English"], ["es", "Español"], ["ar", "العربية", 1], ["fr", "Français"],
  ["de", "Deutsch"], ["hi", "हिन्दी"], ["pt", "Português"], ["it", "Italiano"],
  ["ja", "日本語"], ["ko", "한국어"], ["zh", "中文（简体）"], ["ru", "Русский"],
  ["tr", "Türkçe"], ["id", "Bahasa Indonesia"], ["ur", "اردو", 1], ["bn", "বাংলা"],
];

// UI strings for this page, keyed by language. English is the fallback.
const STRINGS = {
  en: { settings: "Settings", appearance: "Appearance", language: "Language",
    languageSub: "Home text direction changes now; Arabic and Urdu are right-to-left.",
    langHonest: "Menus change after a restart, if that language is installed. Oxide pages stay in English for now.",
    accent: "Accent colour", accentSub: "{name} — same accents as Oxide on Android. Applies straight away.",
    customAccent: "Custom accent", previewToggle: "Preview", newTab: "New tab", search: "Search",
    saved: "Saved on this device.", sideNote: "Settings are stored on this device only. No account, no telemetry." },
  es: { settings: "Ajustes", appearance: "Apariencia", language: "Idioma",
    languageSub: "Idioma de la app. Se aplica al instante; el árabe y el urdu van de derecha a izquierda.",
    langHonest: "Se aplica ahora a las páginas de Oxide. Los menús siguen el paquete de idioma instalado.",
    accent: "Color de acento", accentSub: "{name} — los mismos acentos que Oxide en Android. Se aplica al instante.",
    customAccent: "Acento personalizado", previewToggle: "Vista previa", newTab: "Nueva pestaña", search: "Buscar",
    saved: "Guardado en este dispositivo.", sideNote: "El idioma y el acento se guardan solo en este dispositivo. Sin cuenta, sin telemetría." },
  ar: { settings: "الإعدادات", appearance: "المظهر", language: "اللغة",
    languageSub: "لغة التطبيق. تُطبَّق فورًا؛ العربية والأردية من اليمين إلى اليسار.",
    langHonest: "تُطبَّق الآن على صفحات Oxide. قوائم المتصفح تتبع حزمة اللغة المثبتة.",
    accent: "لون التمييز", accentSub: "{name} — نفس ألوان Oxide على أندرويد. يُطبَّق فورًا.",
    customAccent: "لون مخصص", previewToggle: "معاينة", newTab: "علامة تبويب جديدة", search: "بحث",
    saved: "تم الحفظ على هذا الجهاز.", sideNote: "تُحفظ اللغة ولون التمييز على هذا الجهاز فقط. بدون حساب وبدون تتبع." },
  fr: { settings: "Paramètres", appearance: "Apparence", language: "Langue",
    languageSub: "Langue de l'app. Appliquée aussitôt ; l'arabe et l'ourdou sont de droite à gauche.",
    langHonest: "Appliquée dès maintenant aux pages Oxide. Les menus suivent le pack de langue installé.",
    accent: "Couleur d'accent", accentSub: "{name} — mêmes accents qu'Oxide sur Android. Appliquée aussitôt.",
    customAccent: "Accent personnalisé", previewToggle: "Aperçu", newTab: "Nouvel onglet", search: "Rechercher",
    saved: "Enregistré sur cet appareil.", sideNote: "La langue et l'accent restent sur cet appareil. Sans compte, sans télémétrie." },
  de: { settings: "Einstellungen", appearance: "Erscheinungsbild", language: "Sprache",
    languageSub: "App-Sprache. Gilt sofort; Arabisch und Urdu laufen von rechts nach links.",
    langHonest: "Gilt jetzt für Oxide-Seiten. Browsermenüs folgen dem installierten Sprachpaket.",
    accent: "Akzentfarbe", accentSub: "{name} — dieselben Akzente wie Oxide auf Android. Gilt sofort.",
    customAccent: "Eigener Akzent", previewToggle: "Vorschau", newTab: "Neuer Tab", search: "Suchen",
    saved: "Auf diesem Gerät gespeichert.", sideNote: "Sprache und Akzent bleiben nur auf diesem Gerät. Kein Konto, keine Telemetrie." },
  hi: { settings: "सेटिंग्स", appearance: "रूप-रंग", language: "भाषा",
    languageSub: "ऐप की भाषा। तुरंत लागू होती है; अरबी और उर्दू दाएँ से बाएँ हैं।",
    langHonest: "अभी Oxide पेजों पर लागू होती है। ब्राउज़र मेनू इंस्टॉल किए गए भाषा पैक के अनुसार चलते हैं।",
    accent: "एक्सेंट रंग", accentSub: "{name} — Android पर Oxide जैसे ही एक्सेंट। तुरंत लागू होता है।",
    customAccent: "कस्टम एक्सेंट", previewToggle: "झलक", newTab: "नया टैब", search: "खोजें",
    saved: "इस डिवाइस पर सहेजा गया।", sideNote: "भाषा और एक्सेंट सिर्फ़ इस डिवाइस पर रहते हैं। कोई खाता नहीं, कोई टेलीमेट्री नहीं।" },
  pt: { settings: "Configurações", appearance: "Aparência", language: "Idioma",
    languageSub: "Idioma do app. Aplica na hora; árabe e urdu são da direita para a esquerda.",
    langHonest: "Aplica agora às páginas do Oxide. Os menus seguem o pacote de idioma instalado.",
    accent: "Cor de destaque", accentSub: "{name} — mesmos destaques do Oxide no Android. Aplica na hora.",
    customAccent: "Destaque personalizado", previewToggle: "Prévia", newTab: "Nova guia", search: "Pesquisar",
    saved: "Salvo neste dispositivo.", sideNote: "Idioma e destaque ficam só neste dispositivo. Sem conta, sem telemetria." },
  it: { settings: "Impostazioni", appearance: "Aspetto", language: "Lingua",
    languageSub: "Lingua dell'app. Si applica subito; arabo e urdu vanno da destra a sinistra.",
    langHonest: "Si applica ora alle pagine Oxide. I menu seguono il pacchetto lingua installato.",
    accent: "Colore accento", accentSub: "{name} — stessi accenti di Oxide su Android. Si applica subito.",
    customAccent: "Accento personalizzato", previewToggle: "Anteprima", newTab: "Nuova scheda", search: "Cerca",
    saved: "Salvato su questo dispositivo.", sideNote: "Lingua e accento restano solo su questo dispositivo. Nessun account, nessuna telemetria." },
  ja: { settings: "設定", appearance: "外観", language: "言語",
    languageSub: "アプリの言語。すぐに適用されます。アラビア語とウルドゥー語は右から左です。",
    langHonest: "今すぐ Oxide ページに適用されます。ブラウザのメニューはインストール済み言語パックに従います。",
    accent: "アクセントカラー", accentSub: "{name} — Android 版 Oxide と同じアクセント。すぐに適用されます。",
    customAccent: "カスタムアクセント", previewToggle: "プレビュー", newTab: "新しいタブ", search: "検索",
    saved: "このデバイスに保存しました。", sideNote: "言語とアクセントはこのデバイスにのみ保存されます。アカウントもテレメトリもありません。" },
  ko: { settings: "설정", appearance: "모양", language: "언어",
    languageSub: "앱 언어입니다. 바로 적용되며, 아랍어와 우르두어는 오른쪽에서 왼쪽으로 표시됩니다.",
    langHonest: "지금 Oxide 페이지에 적용됩니다. 브라우저 메뉴는 설치된 언어 팩을 따릅니다.",
    accent: "강조 색상", accentSub: "{name} — Android용 Oxide와 같은 강조 색상. 바로 적용됩니다.",
    customAccent: "사용자 지정 강조", previewToggle: "미리보기", newTab: "새 탭", search: "검색",
    saved: "이 기기에 저장했습니다.", sideNote: "언어와 강조 색상은 이 기기에만 저장됩니다. 계정도, 텔레메트리도 없습니다." },
  zh: { settings: "设置", appearance: "外观", language: "语言",
    languageSub: "应用语言，立即生效；阿拉伯语和乌尔都语为从右到左。",
    langHonest: "现在应用于 Oxide 页面。浏览器菜单跟随已安装的语言包。",
    accent: "强调色", accentSub: "{name} — 与 Android 版 Oxide 相同的强调色，立即生效。",
    customAccent: "自定义强调色", previewToggle: "预览", newTab: "新标签页", search: "搜索",
    saved: "已保存在此设备上。", sideNote: "语言和强调色仅保存在此设备上。无账户，无遥测。" },
  ru: { settings: "Настройки", appearance: "Внешний вид", language: "Язык",
    languageSub: "Язык приложения. Применяется сразу; арабский и урду — справа налево.",
    langHonest: "Применяется сейчас к страницам Oxide. Меню браузера следуют установленному языковому пакету.",
    accent: "Акцентный цвет", accentSub: "{name} — те же акценты, что в Oxide на Android. Применяется сразу.",
    customAccent: "Свой акцент", previewToggle: "Предпросмотр", newTab: "Новая вкладка", search: "Поиск",
    saved: "Сохранено на этом устройстве.", sideNote: "Язык и акцент хранятся только на этом устройстве. Без аккаунта и телеметрии." },
  tr: { settings: "Ayarlar", appearance: "Görünüm", language: "Dil",
    languageSub: "Uygulama dili. Hemen uygulanır; Arapça ve Urduca sağdan sola yazılır.",
    langHonest: "Şimdi Oxide sayfalarına uygulanır. Tarayıcı menüleri kurulu dil paketini izler.",
    accent: "Vurgu rengi", accentSub: "{name} — Android'deki Oxide ile aynı vurgular. Hemen uygulanır.",
    customAccent: "Özel vurgu", previewToggle: "Önizleme", newTab: "Yeni sekme", search: "Ara",
    saved: "Bu cihazda kaydedildi.", sideNote: "Dil ve vurgu yalnızca bu cihazda saklanır. Hesap yok, telemetri yok." },
  id: { settings: "Pengaturan", appearance: "Tampilan", language: "Bahasa",
    languageSub: "Bahasa aplikasi. Langsung diterapkan; Arab dan Urdu dari kanan ke kiri.",
    langHonest: "Diterapkan sekarang ke halaman Oxide. Menu browser mengikuti paket bahasa terpasang.",
    accent: "Warna aksen", accentSub: "{name} — aksen yang sama seperti Oxide di Android. Langsung diterapkan.",
    customAccent: "Aksen khusus", previewToggle: "Pratinjau", newTab: "Tab baru", search: "Cari",
    saved: "Disimpan di perangkat ini.", sideNote: "Bahasa dan aksen hanya disimpan di perangkat ini. Tanpa akun, tanpa telemetri." },
  ur: { settings: "ترتیبات", appearance: "ظاہری شکل", language: "زبان",
    languageSub: "ایپ کی زبان۔ فوراً لاگو ہوتی ہے؛ عربی اور اردو دائیں سے بائیں ہیں۔",
    langHonest: "ابھی Oxide صفحات پر لاگو ہوتی ہے۔ براؤزر مینو انسٹال شدہ زبان پیک کے مطابق چلتے ہیں۔",
    accent: "نمایاں رنگ", accentSub: "{name} — Android پر Oxide جیسے ہی رنگ۔ فوراً لاگو ہوتا ہے۔",
    customAccent: "اپنا رنگ", previewToggle: "جھلک", newTab: "نیا ٹیب", search: "تلاش",
    saved: "اس ڈیوائس پر محفوظ ہو گیا۔", sideNote: "زبان اور رنگ صرف اس ڈیوائس پر رہتے ہیں۔ کوئی اکاؤنٹ نہیں، کوئی ٹیلی میٹری نہیں۔" },
  bn: { settings: "সেটিংস", appearance: "চেহারা", language: "ভাষা",
    languageSub: "অ্যাপের ভাষা। সঙ্গে সঙ্গে প্রযোজ্য; আরবি ও উর্দু ডান থেকে বামে।",
    langHonest: "এখনই Oxide পেজে প্রযোজ্য। ব্রাউজার মেনু ইনস্টল করা ভাষা প্যাক অনুসরণ করে।",
    accent: "অ্যাকসেন্ট রঙ", accentSub: "{name} — Android-এ Oxide-এর মতোই অ্যাকসেন্ট। সঙ্গে সঙ্গে প্রযোজ্য।",
    customAccent: "কাস্টম অ্যাকসেন্ট", previewToggle: "প্রিভিউ", newTab: "নতুন ট্যাব", search: "খুঁজুন",
    saved: "এই ডিভাইসে সংরক্ষিত।", sideNote: "ভাষা ও অ্যাকসেন্ট শুধু এই ডিভাইসেই থাকে। কোনো অ্যাকাউন্ট নেই, টেলিমেট্রি নেই।" },
};

// Accent presets match Android AccentColorSetting / Desktop ACCENTS exactly.
const ACCENTS = {
  oxideEmber: { label: "Oxide Ember", primary: "#ff6b2b", text: "#ff8533", deep: "#e04f16" },
  torViolet: { label: "Tor Violet", primary: "#a855f7", text: "#A855F7", deep: "#7e22ce" },
  cobaltBlue: { label: "Cobalt Blue", primary: "#3b82f6", text: "#60a5fa", deep: "#1d4ed8" },
  emerald: { label: "Emerald", primary: "#22c55e", text: "#4ade80", deep: "#15803d" },
  monochrome: { label: "Monochrome", primary: "#d4d4d8", text: "#e4e4e7", deep: "#a1a1aa" },
  white: { label: "White", primary: "#ffffff", text: "#ffffff", deep: "#d4d4d8" },
};

const store = {
  async get() {
    try {
      if (globalThis.browser?.storage?.local)
        return (await browser.storage.local.get("oxideSettings")).oxideSettings || {};
    } catch { /* plain page */ }
    try { return JSON.parse(localStorage.getItem("oxideSettings") || "{}"); }
    catch { return {}; }
  },
  async set(v) {
    // Resolve only when a backend actually stored the value. If the
    // extension storage fails, fall back to localStorage; if that
    // fails too, reject — callers must not claim "Saved".
    let firstError = null;
    if (globalThis.browser?.storage?.local) {
      try {
        await browser.storage.local.set({ oxideSettings: v });
        return;
      } catch (err) { firstError = err; }
    }
    try {
      localStorage.setItem("oxideSettings", JSON.stringify(v));
    } catch (err) {
      const msg = e => e && e.message ? e.message : String(e);
      throw new Error(firstError
        ? `Settings storage failed (${msg(firstError)}) and the ` +
          `fallback failed too (${msg(err)}).`
        : `Settings could not be stored on this device: ${msg(err)}`);
    }
  },
};

const state = { language: "en", accent: "oxideEmber", customAccentHex: "#FF6B2B",
  sidebarPinned: false };
const $ = (s) => document.querySelector(s);
const t = (k) => (STRINGS[state.language] || STRINGS.en)[k] || STRINGS.en[k] || k;
const errText = (err) => err && err.message ? err.message : String(err);
function statusEl(id) {
  let el = document.querySelector(id);
  if (!el) {
    el = document.createElement("p");
    el.id = id.slice(1);
    (document.querySelector("main") || document.body).appendChild(el);
  }
  return el;
}
/* Chrome grammar: no toast/save line for ordinary settings — the
   control's own state is the feedback. Only consequential results
   with no visible state (cache cleared, key stored, data cleared)
   keep a status line; failures always get their error line. */
function showSaved(msg) {
  const err = document.querySelector("#open-status");
  if (err) err.textContent = "";
  statusEl("#saved").textContent = msg === t("saved") ? "" : msg;
}
function showSaveError(action, err) {
  const saved = document.querySelector("#saved");
  if (saved) saved.textContent = "";
  const el = statusEl("#open-status");
  el.setAttribute("role", "alert");
  el.textContent = `${action} could not be saved on this device: ${errText(err)}`;
}

function hexRgb(hex) {
  const m = /^#?([0-9a-f]{6})$/i.exec(String(hex || "").trim());
  if (!m) return null;
  const n = parseInt(m[1], 16);
  return [n >> 16 & 255, n >> 8 & 255, n & 255];
}
function shadeHex(hex, amt) {
  const rgb = hexRgb(hex); if (!rgb) return hex;
  const to = amt < 0 ? 0 : 255, k = Math.abs(amt);
  return "#" + rgb.map((c) => Math.round(c + (to - c) * k).toString(16).padStart(2, "0")).join("");
}
function accentChoice() {
  if (state.accent === "custom" && hexRgb(state.customAccentHex)) {
    const base = state.customAccentHex;
    return { id: "custom", label: t("customAccent"), primary: base,
      text: shadeHex(base, 0.12), deep: shadeHex(base, -0.18) };
  }
  const id = ACCENTS[state.accent] ? state.accent : "oxideEmber";
  return { id, ...ACCENTS[id] };
}

function render() {
  const lang = LANGUAGES.find(([c]) => c === state.language) || LANGUAGES[0];
  document.documentElement.lang = lang[0];
  document.documentElement.dir = lang[2] ? "rtl" : "ltr";
  document.querySelectorAll("[data-i18n]").forEach((el) => { el.textContent = t(el.dataset.i18n); });
  document.title = t("settings") + " — Oxide";
  $("#lang-current").textContent = lang[1];
  $("#lang-grid").innerHTML = LANGUAGES.map(([code, name]) =>
    `<button type="button" class="lang${code === state.language ? " on" : ""}" role="radio"
      aria-checked="${code === state.language}" data-lang="${code}" lang="${code}">
      <span>${name}</span><small>${code.toUpperCase()}</small></button>`).join("");

  const a = accentChoice(), root = document.documentElement.style;
  root.setProperty("--accent", a.primary);
  root.setProperty("--accent-text", a.text);
  root.setProperty("--accent-deep", a.deep);
  const rgb = hexRgb(a.primary) || [255, 107, 43];
  const lum = (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]) / 255;
  root.setProperty("--on-accent", lum > 0.55 ? "#1C1C1F" : "#ffffff");
  $("#accent-current").textContent = t("accentSub").replace("{name}", a.label);
  const swatches = Object.entries(ACCENTS).map(([id, v]) =>
    `<button type="button" class="swatch${a.id === id ? " on" : ""}" role="radio"
      aria-checked="${a.id === id}" data-accent="${id}" style="--sw:${v.primary}">
      <i></i>${v.label.replace("Oxide ", "").replace("Tor ", "").replace(" Blue", "")}</button>`);
  swatches.push(`<button type="button" class="swatch${a.id === "custom" ? " on" : ""}" role="radio"
    aria-checked="${a.id === "custom"}" data-accent="custom"
    style="--sw:conic-gradient(#f00,#ff0,#0f0,#0ff,#00f,#f0f,#f00)"><i></i>Custom</button>`);
  $("#accent-row").innerHTML = swatches.join("");
  $("#custom-row").hidden = a.id !== "custom";
  if (hexRgb(state.customAccentHex)) {
    $("#custom-color").value = state.customAccentHex;
    $("#custom-hex").textContent = state.customAccentHex.toUpperCase();
  }
}

function dispatchHome(values) {
  try {
    browser.runtime.sendMessage("home@oxide.orin",
      { type: "oxide-apply", scope: "home", values }).catch(() => {});
  } catch { /* plain page preview */ }
}
async function save() {
  // Merge, never clobber prefs/shortcuts/sidebar pin saved elsewhere.
  try {
    const cur = await store.get();
    await store.set({ ...cur, ...state });
    showSaved(t("saved"));
    return true;
  } catch (err) {
    showSaveError("That choice", err);
    return false;
  }
}
$("#lang-grid").addEventListener("click", (e) => {
  const b = e.target.closest("[data-lang]"); if (!b) return;
  state.language = b.dataset.lang; render(); save(); dispatchHome({ language: state.language });
});
$("#accent-row").addEventListener("click", (e) => {
  const b = e.target.closest("[data-accent]"); if (!b) return;
  state.accent = b.dataset.accent; render(); save(); dispatchHome({ accentHex: accentChoice().primary });
});
$("#custom-color").addEventListener("input", (e) => {
  state.accent = "custom";
  state.customAccentHex = e.target.value.toUpperCase();
  render(); save(); dispatchHome({ accentHex: accentChoice().primary });
});
store.get().then((saved) => {
  if (saved && typeof saved === "object") {
    if (LANGUAGES.some(([c]) => c === saved.language)) state.language = saved.language;
    if (ACCENTS[saved.accent] || saved.accent === "custom") state.accent = saved.accent;
    if (hexRgb(saved.customAccentHex)) state.customAccentHex = saved.customAccentHex.toUpperCase();
  }
  // QA/screenshot overrides, e.g. settings.html?lang=ur&accent=cobaltBlue
  const q = new URLSearchParams(location.search);
  if (LANGUAGES.some(([c]) => c === q.get("lang"))) state.language = q.get("lang");
  if (ACCENTS[q.get("accent")] || q.get("accent") === "custom") state.accent = q.get("accent");
  render();
});
render();

$("#preview-toggle").addEventListener("change", (e) => {
  document.querySelector(".preview").hidden = !e.target.checked;
});

/* ---- One Settings shell (2026-12-26): Chrome/Brave/Firefox-style left
   nav + search. Categories that are full feature surfaces (Shield,
   Identity, Vault, Sync...) open their page from here instead of being
   separate "settings" of their own; simple settings live inline below.
   Deep links resolve through browser.management optionsUrl, so no
   moz-extension:// address is ever shown or typed by the user. ---- */
(() => {
  const q = (s) => document.querySelector(s);
  const qa = (s) => [...document.querySelectorAll(s)];
  const esc = (s) => String(s).replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const PANELS = qa("[data-panel]").map((p) => p.dataset.panel);
  // One Settings only (CRIT-03): native Settings (prefs) is the
  // single surface; this extension page is a fallback shell whose
  // inline panels duplicated native controls with divergent
  // storage that native overwrote. Inline duplicate controls are
  // nativeOwned: disabled here, changed in Oxide Settings.
  // Nav, search, pin and slice-owned subpanels (Vault, Shield,
  // Burn, Library...) stay live as the fallback route.
  const nativeOwned = () => {
    qa("[data-panel] input, [data-panel] select, " +
       "[data-panel] textarea, [data-panel] button").forEach((el) => {
      if (el.closest(".nav-row")) return;
      el.disabled = true;
      el.title = "Changed in Oxide Settings";
      el.setAttribute("aria-disabled", "true");
    });
    qa("[data-panel] .card").forEach((card) => {
      if (card.querySelector(".nav-row") ||
          card.querySelector(".native-owned-note")) return;
      const note = document.createElement("p");
      note.className = "honest native-owned-note";
      note.textContent = "Changed in Oxide Settings \u2014 open " +
        "Settings from the menu. This page no longer keeps its " +
        "own copy of these choices.";
      card.appendChild(note);
    });
  };
  // Collapsed side menu shows icons only; the label becomes the tooltip.
  qa("nav a").forEach((a) => {
    const label = a.querySelector("span")?.textContent.trim();
    if (label) { a.title = label; a.setAttribute("aria-label", label); }
  });
  // Tooltips are for the collapsed icon rail only; once the menu has
  // expanded on hover the labels are visible, so drop the tooltip.
  const aside = q("aside");
  aside.addEventListener("mouseenter", () =>
    qa("nav a").forEach((a) => a.removeAttribute("title")));
  aside.addEventListener("mouseleave", () =>
    qa("nav a").forEach((a) => { a.title = a.getAttribute("aria-label") || ""; }));

  // Keep-sidebar-open pin (Qasim 2026-12-26): pinned, the side menu
  // stays fully open inside sub-panels (body.sidebar-pinned overrides
  // the icon-rail collapse in settings.css; heading/search unchanged).
  // Persisted in storage.local (oxideSettings.sidebarPinned) so it
  // survives reload/restart, with a synchronous localStorage mirror
  // applied here — before subpanels.js adds .in-subpanel — so a
  // deep-linked panel does not flash collapsed first. storage.local
  // is the source of truth and corrects the mirror once it resolves.
  const pinBtn = q("#sidebar-pin");
  function applyPin(pinned) {
    document.body.classList.toggle("sidebar-pinned", pinned);
    state.sidebarPinned = pinned;
    if (pinBtn) {
      const label = pinned ? "Unpin sidebar" : "Keep sidebar open";
      pinBtn.setAttribute("aria-pressed", String(pinned));
      pinBtn.title = label;
      pinBtn.setAttribute("aria-label", label);
    }
    try { localStorage.setItem("oxideSidebarPinned", pinned ? "1" : "0"); }
    catch { /* private */ }
  }
  try { applyPin(localStorage.getItem("oxideSidebarPinned") === "1"); }
  catch { applyPin(false); }
  store.get().then((saved) => {
    if (saved && typeof saved.sidebarPinned === "boolean")
      applyPin(saved.sidebarPinned);
  });
  if (pinBtn) pinBtn.addEventListener("click", async (e) => {
    const pinned = !document.body.classList.contains("sidebar-pinned");
    applyPin(pinned);
    // Pointer click: drop focus so :focus-within does not hold the
    // rail expanded after unpinning (keyboard focus is kept).
    if (e.detail) pinBtn.blur();
    try {
      const cur = await store.get();
      cur.sidebarPinned = pinned;
      await store.set(cur);
    } catch (err) {
      applyPin(!pinned); // do not pretend the pin stuck
      showSaveError("Keeping the sidebar open", err);
    }
  });

  function show(panel) {
    if (!PANELS.includes(panel)) panel = "general";
    // Main Settings screen: full side menu, "Settings" heading and
    // Search settings bar. Inside a sub-panel (Shield, History, Burn…)
    // the side menu collapses and heading/search hide — see
    // subpanels.js open() and the .in-subpanel rules in settings.css.
    document.body.classList.remove("in-subpanel");
    const sub = q("#subpanel"); if (sub) sub.hidden = true;
    qa("[data-panel]").forEach((p) => { p.hidden = p.dataset.panel !== panel; });
    qa("[data-nav]").forEach((a) => {
      const on = a.dataset.nav === panel;
      a.classList.toggle("on", on);
      if (on) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
    });
    q("#no-results").hidden = true;
  }
  let lastHash = null;
  function fromHash() {
    if (location.hash === lastHash) return; // no /system<->/appearance jitter
    lastHash = location.hash;
    // Chrome/Brave/Firefox pattern: one Settings window. A hash like
    // #privacy/shield or #tabs/history swaps the content panel inside
    // this same window (left nav stays); it never navigates to a
    // separate HTML page. subpanels.js renders the inner panel.
    const parts = (location.hash || "#general").slice(1).split("/");
    show(parts[0]);
    if (parts[1] && globalThis.OxideSubpanels)
      OxideSubpanels.open(parts[1], parts[0]);
  }
  globalThis.OxideSettingsShow = show;
  window.addEventListener("hashchange", fromHash);
  fromHash();

  // Search settings: show every panel/row that matches, like
  // Chrome — headings and taglines count too (Qasim 2026-12-27),
  // so card text is always searched, not only data-search.
  q("#settings-search").addEventListener("input", (e) => {
    const needle = e.target.value.trim().toLowerCase();
    if (!needle) {
      qa("[data-panel] .row,[data-panel] .panel-title")
        .forEach((el) => { el.style.display = ""; });
      fromHash(); return;
    }
    document.body.classList.remove("in-subpanel");
    const sub = q("#subpanel"); if (sub) sub.hidden = true;
    let any = false;
    qa("[data-panel]").forEach((p) => {
      let panelHit = false;
      p.querySelectorAll(".row,.card,.panel-title").forEach((el) => {
        const hit = ((el.dataset.search || "") + " " +
          el.textContent).toLowerCase().includes(needle);
        if (el.classList.contains("row") ||
            el.classList.contains("panel-title"))
          el.style.display = hit ? "" : "none";
        if (hit) panelHit = true;
      });
      p.hidden = !panelHit;
      if (panelHit) any = true;
    });
    q("#no-results").hidden = any;
  });

  // Feature rows open INSIDE this Settings window: the right-hand
  // panel swaps in place (like Chrome/Brave/Firefox settings
  // sub-pages), the left nav and window stay exactly where they are.
  function openRow(row) {
    if (!row) return;
    const parent = row.dataset.parent || "general";
    const sub = row.dataset.subpanel;
    const target = "#" + parent + "/" + sub;
    if (location.hash === target) {
      if (globalThis.OxideSubpanels) OxideSubpanels.open(sub, parent);
    } else location.hash = target; // hashchange -> fromHash -> panel swap
  }
  document.addEventListener("click", (e) => {
    const row = e.target.closest(".nav-row[data-subpanel]");
    if (row) openRow(row);
  });
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Enter" && e.key !== " ") return;
    const row = e.target.closest && e.target.closest(".nav-row[data-subpanel]");
    if (!row) return;
    e.preventDefault();
    openRow(row);
  });

  // Inline prefs (startup, font size, wallpaper, clock, ask-where).
  const PREFS = ["startup", "font-size", "wallpaper", "theme",
    "font-family", "density", "corner", "sidebar-side", "perf-sleep",
    "perf-anim", "dl-parts", "se-private", "se-tor"];
  const TOGGLES = ["show-clock", "ask-where", "show-greeting",
    "show-shortcuts", "show-top-sites", "show-search", "drag-rearrange",
    "perf-cache", "perf-preload", "perf-hwaccel", "a11y-zoom-full",
    "a11y-zoom-site", "a11y-doc-fonts", "a11y-reduce-motion",
    "a11y-contrast", "sys-notifications", "sys-popups", "sys-bm-newtab",
    "sys-search-newtab", "sys-dblclick-close", "dl-block-tor",
    "dl-strip-exif", "dl-vt"];
  (async () => {
    const saved = await store.get();
    const prefs = (saved && saved.prefs) || {};
    PREFS.forEach((id) => { const n = q("#" + id);
      if (n && prefs[id] != null && [...n.options].some((o) => o.value === String(prefs[id])))
        n.value = prefs[id]; });
    TOGGLES.forEach((id) => { const n = q("#" + id);
      if (n && id in prefs) n.checked = !!prefs[id]; });
    applyAppearance(prefs);
    const persist = async () => {
      const cur = await store.get();
      cur.prefs = {};
      PREFS.forEach((id) => { cur.prefs[id] = q("#" + id).value; });
      TOGGLES.forEach((id) => { cur.prefs[id] = q("#" + id).checked; });
      try {
        await store.set(cur);
      } catch (err) {
        showSaveError("That setting", err);
        return; // no "Saved", no apply/dispatch of an unsaved value
      }
      showSaved(t("saved"));
      applyAppearance(cur.prefs);
      dispatchHome({ wallpaper: cur.prefs.wallpaper,
        showClock: cur.prefs["show-clock"], fontSize: cur.prefs["font-size"],
        showGreeting: cur.prefs["show-greeting"],
        showShortcuts: cur.prefs["show-shortcuts"],
        showTopSites: cur.prefs["show-top-sites"],
        showSearch: cur.prefs["show-search"],
        dragRearrange: cur.prefs["drag-rearrange"],
        theme: cur.prefs.theme, density: cur.prefs.density });
      try {
        browser.runtime.sendMessage("downloads@oxide.orin",
          { type: "oxide-apply", scope: "downloads",
            values: { askWhere: cur.prefs["ask-where"],
              blockTorDownloads: cur.prefs["dl-block-tor"],
              parts: Number(cur.prefs["dl-parts"] || 1),
              stripPhotoLocation: cur.prefs["dl-strip-exif"],
              virusTotal: cur.prefs["dl-vt"] } }).catch(() => {});
        browser.runtime.sendMessage("tabs@oxide.orin",
          { type: "oxide-apply", scope: "tabs",
            values: { sleepAfterMinutes: Number(cur.prefs["perf-sleep"] || 0),
              preload: cur.prefs["perf-preload"] } }).catch(() => {});
      } catch { /* preview */ }
    };
    [...PREFS, ...TOGGLES].forEach((id) =>
      q("#" + id).addEventListener("change", persist));
  })();

  function applyAppearance(prefs) {
    prefs = prefs || {};
    document.body.dataset.theme = prefs.theme || "dark";
    document.body.dataset.density = prefs.density || "compact";
    document.body.dataset.corner = prefs.corner || "medium";
    document.body.dataset.font = prefs["font-family"] || "google-sans-flex";
    document.body.dataset.sidebar = prefs["sidebar-side"] || "start";
    document.body.classList.toggle("reduce-motion", !!prefs["a11y-reduce-motion"]);
    document.body.classList.toggle("high-contrast", !!prefs["a11y-contrast"]);
    document.documentElement.style.fontSize =
      prefs["font-size"] === "small" ? "14px"
      : prefs["font-size"] === "large" ? "17px" : "15px";
  }
  // Real engine settings where WebExtensions exposes them
  // (browserSettings permission); read back so the toggle shows
  // the engine's real value, not a guess.
  qa("[data-browser-setting],[data-browser-setting-invert]").forEach((el) => {
    const key = el.dataset.browserSetting || el.dataset.browserSettingInvert;
    const invert = !!el.dataset.browserSettingInvert;
    const setting = globalThis.browser?.browserSettings?.[key];
    if (!setting) return;
    setting.get({}).then((r) => { el.checked = invert ? !r.value : !!r.value; })
      .catch((err) => {
        statusEl("#open-status").textContent =
          `That setting could not be read: ${errText(err)}`;
      });
    el.addEventListener("change", () => {
      setting.set({ value: invert ? !el.checked : el.checked })
        .then(() => { showSaved(t("saved")); })
        .catch(() => { el.checked = !el.checked;
          statusEl("#open-status").textContent = "That choice is fixed by your computer or workplace."; });
    });
  });
  // Whole row clickable: label/description toggles the switch or
  // opens the dropdown (Qasim: controls felt not clickable).
  document.addEventListener("click", (e) => {
    if (e.target.closest("button,a,input,select,textarea,label")) return;
    const row = e.target.closest(".row"); if (!row) return;
    const sel = row.querySelector("select");
    if (sel) { sel.focus(); try { sel.showPicker(); } catch { sel.click(); } return; }
    const box = row.querySelector('.toggle-wrap input[type="checkbox"]');
    if (box && !box.disabled) { box.checked = !box.checked;
      box.dispatchEvent(new Event("change", { bubbles: true })); }
  });
  q("#perf-clear-cache")?.addEventListener("click", async () => {
    try { await browser.browsingData.remove({ since: 0 }, { cache: true });
      showSaved("Cached files cleared."); }
    catch (err) { statusEl("#open-status").textContent =
      `Cache could not be cleared from this page: ${errText(err)}`; }
  });
  // VirusTotal key: saved on this device only, never reshown.
  (async () => {
    const saved = await store.get();
    const has = !!(saved && saved.virusTotalKey);
    q("#dl-vt-key-state").textContent = has
      ? "Key saved on this device (not shown)." : "No key saved.";
    q("#dl-vt-remove").hidden = !has;
  })();
  q("#dl-vt-save").addEventListener("click", async () => {
    const key = q("#dl-vt-key").value.trim();
    if (!key) { statusEl("#open-status").textContent = "Paste your VirusTotal API key first."; return; }
    const cur = await store.get(); cur.virusTotalKey = key;
    try { await store.set(cur); }
    catch (err) { showSaveError("Your VirusTotal key", err); return; }
    q("#dl-vt-key").value = "";
    q("#dl-vt-key-state").textContent = "Key saved on this device (not shown).";
    q("#dl-vt-remove").hidden = false;
    try { browser.runtime.sendMessage("downloads@oxide.orin",
      { type: "oxide-apply", scope: "downloads",
        values: { virusTotalKey: key } }).catch(() => {}); } catch { /* preview */ }
    showSaved("VirusTotal key saved on this device.");
  });
  q("#dl-vt-remove").addEventListener("click", async () => {
    const cur = await store.get(); delete cur.virusTotalKey;
    try { await store.set(cur); }
    catch (err) { showSaveError("Removing your VirusTotal key", err); return; }
    q("#dl-vt-key-state").textContent = "No key saved.";
    q("#dl-vt-remove").hidden = true;
    try { browser.runtime.sendMessage("downloads@oxide.orin",
      { type: "oxide-apply", scope: "downloads",
        values: { virusTotalKey: "" } }).catch(() => {}); } catch { /* preview */ }
  });
  q("#update-btn").addEventListener("click", () => {
    statusEl("#open-status").textContent =
      "No update channel is connected in this build yet — nothing was sent anywhere.";
  });
  try {
    const v = browser.runtime.getManifest().version;
    q("#kv-version").textContent = "Oxide " + v;
  } catch { q("#kv-version").textContent = "Oxide"; }

  /* Search engines (moved from the old separate Appearance/Search page).
     Honest: WebExtensions cannot change the browser default; DuckDuckGo
     is set by Oxide policy. Brave / AI engines are never listed. */
  const KNOWN = { DuckDuckGo: "Private search that does not track you. The Oxide default.",
    Startpage: "Google results without the tracking.", Qwant: "European search, no tracking.",
    Mojeek: "Independent index, no tracking.", Ecosia: "Search that funds tree planting.",
    Google: "Familiar results.", Kagi: "Paid, ad-free search.",
    SearXNG: "Combines results from other search services, or your own.",
    Wikipedia: "Search the free encyclopedia." };
  const TEMPLATES = { DuckDuckGo: "https://duckduckgo.com/?q=%s",
    Startpage: "https://www.startpage.com/sp/search?query=%s",
    Qwant: "https://www.qwant.com/?q=%s",
    Mojeek: "https://www.mojeek.com/search?q=%s",
    Ecosia: "https://www.ecosia.org/search?q=%s",
    Google: "https://www.google.com/search?q=%s",
    Kagi: "https://kagi.com/search?q=%s",
    SearXNG: "https://priv.au/search?q=%s",
    Wikipedia: "https://en.wikipedia.org/w/index.php?search=%s" };
  const LOGOS = { DuckDuckGo: "engine-logos/duckduckgo.png",
    Startpage: "engine-logos/startpage.png", Qwant: "engine-logos/qwant.png",
    Mojeek: "engine-logos/mojeek.jpg", Ecosia: "engine-logos/ecosia.png",
    Google: "engine-logos/google.png", Kagi: "engine-logos/kagi.png",
    SearXNG: "engine-logos/searxng.png",
    Wikipedia: "engine-logos/wikipedia.png" };
  let chosen = "DuckDuckGo", installed = null;
  function renderEngines() {
    // Dedupe: the engine list can carry the same name twice
    // (policy + built-in), which showed duplicate rows.
    const names = [...new Set(installed || Object.keys(KNOWN))];
    ["#se-private", "#se-tor"].forEach((sel) => {
      const n = q(sel); if (!n || n.options.length) return;
      n.innerHTML = names.map((name) =>
        `<option value="${esc(name)}">${esc(name)}</option>`).join("");
      store.get().then((saved) => {
        const key = sel === "#se-private" ? "se-private" : "se-tor";
        const v = saved?.prefs?.[key];
        if (v && names.includes(v)) n.value = v;
      });
    });
    q("#se-list").innerHTML = names.map((name) => `
      <button type="button" class="pick${name === chosen ? " on" : ""}" role="radio"
        aria-checked="${name === chosen}" data-engine="${esc(name)}">
        <span class="glyph" aria-hidden="true">${LOGOS[name]
          ? `<img src="${LOGOS[name]}" alt="" width="22" height="22">`
          : esc(name.charAt(0))}</span>
        <span><b>${esc(name)}</b><small>${esc(KNOWN[name] || "Installed in this browser.")}</small></span>
        ${name === "DuckDuckGo" ? '<span class="tag">DEFAULT</span>' : ""}</button>`).join("");
    q("#se-honest").textContent =
      "All nine engines are installed in Oxide. Your choice here " +
      "applies to Home search straight away. Private and Tor " +
      "windows have their own choice below.";
  }
  q("#se-list").addEventListener("click", async (e) => {
    const b = e.target.closest("[data-engine]"); if (!b) return;
    const prev = chosen;
    chosen = b.dataset.engine; renderEngines();
    const cur = await store.get(); cur.searchEngine = chosen;
    try { await store.set(cur); }
    catch (err) {
      chosen = prev; renderEngines();
      showSaveError(b.dataset.engine + " for Home search", err);
      return;
    }
    dispatchHome({ engine: chosen, searchTemplate: TEMPLATES[chosen] });
    showSaved(chosen + " saved for Home search.");
  });
  (async () => {
    const saved = await store.get();
    if (saved && typeof saved.searchEngine === "string" &&
        !/brave|perplexity/i.test(saved.searchEngine)) chosen = saved.searchEngine;
    try {
      const engines = await browser.search.get();
      const names = [...new Set(engines.map((en) => en.name)
        .filter((n) => n && Object.prototype.hasOwnProperty.call(KNOWN, n)))];
      if (names.length) {
        installed = names.includes(chosen) ? names : [...names, chosen];
        q("#se-desc").textContent =
          "Engines installed in this browser. DuckDuckGo is the Oxide default.";
      }
    } catch { /* fallback list */ }
    renderEngines();
  })();
  renderEngines();

  /* Home shortcuts (moved from Customize Home). No drag-to-rearrange
     switch — that was the Android Home-sections setting; desktop tiles
     are reordered with the up/down buttons. */
  const DEFAULT_SITES = [["YouTube", "https://www.youtube.com"], ["GitHub", "https://github.com"],
    ["Reddit", "https://www.reddit.com"], ["X", "https://x.com"],
    ["Notion", "https://www.notion.so"], ["Figma", "https://www.figma.com"],
    ["Twitch", "https://www.twitch.tv"], ["Linear", "https://linear.app"]];
  let sites = DEFAULT_SITES.map((s) => [...s]);
  const SC_ICONS = { "youtube.com": "youtube", "github.com": "github",
    "reddit.com": "reddit", "x.com": "x", "notion.so": "notion",
    "figma.com": "figma", "twitch.tv": "twitch", "linear.app": "linear" };
  function faviconHtml(url, name) {
    let host = ""; try { host = new URL(url).hostname.replace(/^www\./, ""); } catch { /* bad url */ }
    if (SC_ICONS[host])
      return `<img src="shortcut-icons/${SC_ICONS[host]}.svg" alt="" width="20" height="20">`;
    if (host && !host.toLowerCase().endsWith(".onion"))
      return `<img src="https://${esc(host)}/favicon.ico" alt="" width="20" height="20"
        data-fallback-letter="${esc((name || "?").trim().charAt(0).toUpperCase())}">`;
    return esc((name || "?").trim().charAt(0).toUpperCase());
  }
  function renderSites() {
    q("#sc-list").innerHTML = sites.map(([name, url], i) => `
      <div class="sc"><span class="mono" aria-hidden="true">${faviconHtml(url, name)}</span>
        <span class="grow"><b>${esc(name)}</b><small>${esc(url)}</small></span>
        <button type="button" class="icon-btn" data-act="up" data-i="${i}" aria-label="Move ${esc(name)} up" ${i === 0 ? "disabled" : ""}>↑</button>
        <button type="button" class="icon-btn" data-act="down" data-i="${i}" aria-label="Move ${esc(name)} down" ${i === sites.length - 1 ? "disabled" : ""}>↓</button>
        <button type="button" class="icon-btn" data-act="remove" data-i="${i}" aria-label="Remove ${esc(name)}">×</button>
      </div>`).join("");
  }
  async function persistSites() {
    const cur = await store.get();
    const stored = cur.shortcuts;
    cur.shortcuts = sites;
    try { await store.set(cur); }
    catch (err) {
      // Roll the list back to what is actually stored.
      if (Array.isArray(stored) && stored.length)
        sites = stored.filter((s) => Array.isArray(s) && s[1]);
      else sites = DEFAULT_SITES.map((s) => [...s]);
      renderSites();
      showSaveError("Home shortcuts", err);
      return false;
    }
    dispatchHome({ shortcuts: sites });
    showSaved(t("saved"));
    return true;
  }
  q("#sc-list").addEventListener("error", (e) => {
    const img = e.target.closest?.("img[data-fallback-letter]");
    if (img) img.replaceWith(document.createTextNode(img.dataset.fallbackLetter));
  }, true);
  ["#se-private", "#se-tor"].forEach((sel) =>
    q(sel)?.addEventListener("change", (e) =>
      dispatchHome(sel === "#se-private"
        ? { privateEngine: e.target.value } : { torEngine: e.target.value })));
  q("#sc-list").addEventListener("click", (e) => {
    const b = e.target.closest("[data-act]"); if (!b || b.disabled) return;
    const i = Number(b.dataset.i);
    if (b.dataset.act === "remove") sites.splice(i, 1);
    if (b.dataset.act === "up" && i > 0) [sites[i - 1], sites[i]] = [sites[i], sites[i - 1]];
    if (b.dataset.act === "down" && i < sites.length - 1) [sites[i + 1], sites[i]] = [sites[i], sites[i + 1]];
    renderSites(); persistSites();
  });
  q("#add-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    let u;
    try {
      u = new URL(q("#add-url").value);
      if (u.protocol !== "https:" && u.protocol !== "http:") throw new Error("scheme");
    } catch {
      statusEl("#open-status").textContent = "Enter a full web address, like https://example.com";
      return;
    }
    sites.push([(q("#add-name").value || u.hostname).slice(0, 40), u.href]);
    renderSites();
    // Keep the typed name/address if the save fails.
    if (await persistSites()) { q("#add-name").value = ""; q("#add-url").value = ""; }
  });
  q("#reset-sc").addEventListener("click", () => {
    sites = DEFAULT_SITES.map((s) => [...s]); renderSites(); persistSites();
  });
  store.get().then((saved) => {
    if (saved && Array.isArray(saved.shortcuts) && saved.shortcuts.length)
      sites = saved.shortcuts.filter((s) => Array.isArray(s) && s[1]);
    renderSites();
  });
  renderSites();

  /* Clear data (moved from its own page into Privacy & security). */
  const ITEMS = [["history", "Browsing history", "Pages you visited and address-bar history.", true],
    ["cookies", "Cookies & site data", "Signs you out of websites.", true],
    ["cache", "Cached files", "Images and files saved to load pages faster.", true],
    ["downloads", "Download history", "The list of downloads — the files themselves stay.", false],
    ["formData", "Form & search history", "Text typed into forms and search boxes.", false],
    ["passwords", "Built-in saved passwords", "Only passwords saved by the built-in manager (Oxide does not use it). Your Oxide vault is not touched.", false]];
  const RANGES = { hour: 3600e3, day: 86400e3, week: 7 * 86400e3, month: 28 * 86400e3, all: 0 };
  let armed = false;
  q("#checks").innerHTML = ITEMS.map(([id, label, desc, on]) => `
    <label class="check"><input type="checkbox" data-item="${id}" ${on ? "checked" : ""}>
      <span><b>${label}</b><small>${desc}</small></span></label>`).join("");
  q("#clear-btn").addEventListener("click", async () => {
    const items = qa("[data-item]:checked").map((el) => el.dataset.item);
    if (!items.length) { statusEl("#open-status").textContent = "Tick at least one item to clear."; return; }
    if (!armed) {
      armed = true;
      q("#confirm-box").innerHTML = `<p class="honest"><b>Clear ${
        q("#range").selectedOptions[0].textContent.toLowerCase()}?</b> This erases: ${
        ITEMS.filter(([id]) => items.includes(id)).map(([, l]) => l).join(", ")}. It cannot be undone.</p>`;
      q("#clear-btn").textContent = "Yes, clear it";
      return;
    }
    const btn = q("#clear-btn"); btn.disabled = true; btn.textContent = "Clearing…";
    const since = RANGES[q("#range").value] ? Date.now() - RANGES[q("#range").value] : 0;
    const data = {}; items.forEach((id) => { data[id] = true; });
    if (data.cookies) {
      // "Cookies & site data" must clear both, not cookies alone.
      data.localStorage = true; data.indexedDB = true;
      data.serviceWorkers = true;
    }
    try {
      await browser.browsingData.remove({ since }, data);
      q("#confirm-box").innerHTML = "";
      showSaved("Cleared: " +
        ITEMS.filter(([id]) => items.includes(id)).map(([, l]) => l).join(", ") + ".");
    } catch (err) {
      statusEl("#open-status").textContent =
        `Could not clear from this page in this build (${errText(err)}) — nothing was erased. Use Burn for a full wipe.`;
    }
    armed = false; btn.disabled = false; btn.textContent = "Clear now";
  });
  q("#checks").addEventListener("change", () => {
    armed = false; q("#confirm-box").innerHTML = ""; q("#clear-btn").textContent = "Clear now";
  });
  nativeOwned();
  // Dynamic rows (engines, shortcuts, language/accent grids)
  // re-render after async store reads; keep them disabled too.
  new MutationObserver(() => nativeOwned())
    .observe(document.querySelector("main") || document.body,
      { childList: true, subtree: true });
})();
