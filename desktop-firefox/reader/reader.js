// Oxide Reader. Article text is extracted from the real tab by
// background.js and held in memory only. No sample article: with nothing
// extracted this page shows an honest empty state. Appearance prefs
// persist in storage.local (Settings Reader panel writes the same keys
// via external message). Translate: on-device = built-in translator
// (about:translations, text copied); Google only after explicit opt-in
// and never for a Private/Tor source article.
(function () {
  "use strict";
  var article = document.getElementById("article");
  var root = document.documentElement;
  var ext = (typeof browser !== "undefined" && browser.storage) ? browser : null;
  var current = null;

  var bar = document.getElementById("progress");
  var barTick = false;
  addEventListener("scroll", function () {
    if (barTick) return; barTick = true;
    requestAnimationFrame(function () {
      barTick = false;
      var h = document.documentElement;
      var max = h.scrollHeight - h.clientHeight;
      bar.style.transform = "scaleX(" + (max > 0 ? h.scrollTop / max : 0) + ")";
    });
  }, { passive: true });
  /* PC-fix27 item 16: back/forward/close were rendered but unwired. */
  document.getElementById("btn-back").addEventListener("click", function () { history.back(); });
  document.getElementById("btn-forward").addEventListener("click", function () { history.forward(); });
  document.getElementById("btn-close-reader").addEventListener("click", async function () {
    if (current && current.url && ext && ext.tabs) {
      var me = await ext.tabs.getCurrent().catch(function () { return null; });
      if (me) { ext.tabs.update(me.id, { url: current.url }); return; }
    }
    if (history.length > 1) history.back(); else window.close();
  });

  document.getElementById("gated-dismiss").addEventListener("click", function () {
    document.getElementById("gated-note").hidden = true;
  });

  /* ---- article rendering (textContent only: page text is never HTML) ---- */
  function renderArticle(a) {
    current = a;
    var empty = document.getElementById("reader-empty");
    var body = document.getElementById("reader-body");
    if (!a || !a.blocks || !a.blocks.length) {
      empty.hidden = false; body.hidden = true;
      document.getElementById("addr-source").textContent = "no article loaded yet";
      return;
    }
    empty.hidden = true; body.hidden = false;
    document.getElementById("art-host").textContent = a.host || "";
    document.getElementById("art-title").textContent = a.title || a.host || "Article";
    var sf = document.getElementById("art-standfirst");
    sf.hidden = !a.standfirst; sf.textContent = a.standfirst || "";
    document.getElementById("art-byline").textContent = a.byline || a.host || "";
    var words = a.blocks.reduce(function (n, b) {
      return n + b.text.split(/\s+/).length; }, 0);
    document.getElementById("art-meta").textContent =
      Math.max(1, Math.round(words / 200)) + " min read · from " + (a.host || "this page") +
      (a.incognito ? " · Private" : "");
    document.getElementById("addr-source").textContent = a.host || "";
    document.getElementById("gated-note").hidden = !a.gated;
    article.lang = a.lang || "en";
    var wrap = document.getElementById("art-blocks");
    wrap.textContent = "";
    a.blocks.forEach(function (b) {
      var tag = ["h2", "h3", "blockquote", "pre"].includes(b.tag) ? b.tag : "p";
      var el = document.createElement(tag);
      el.textContent = b.text;
      wrap.appendChild(el);
    });
    document.title = (a.title || "Reader") + " — Oxide Reader";
  }
  function articleText() {
    if (!current) return "";
    return (current.title + "\n\n" +
      current.blocks.map(function (b) { return b.text; }).join("\n\n"));
  }
  /* Finding 9 (Chrome study): copy must paste faithfully elsewhere.
     The article DOM is text-only blocks, so a plain copy lost all
     structure. Put BOTH flavours on the clipboard: text/plain is the
     exact selection; text/html keeps each selected block's tag
     (h2/h3/blockquote/pre/p), trimmed to the selected range, so
     pasting into a document keeps headings and quotes as such.
     Selections outside the article keep the browser default. */
  article.addEventListener("copy", function (e) {
    var sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount || !e.clipboardData) return;
    var range = sel.getRangeAt(0);
    if (!article.contains(range.commonAncestorContainer)) return;
    var plain = sel.toString();
    if (!plain) return;
    var blocks = document.getElementById("art-blocks");
    var html = "";
    if (blocks && blocks.contains(range.commonAncestorContainer)) {
      Array.prototype.forEach.call(blocks.children, function (block) {
        if (!range.intersectsNode(block)) return;
        var clone = block.cloneNode(true);
        var origTexts = [], cloneTexts = [], walker, node;
        walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
        while ((node = walker.nextNode())) origTexts.push(node);
        walker = document.createTreeWalker(clone, NodeFilter.SHOW_TEXT);
        while ((node = walker.nextNode())) cloneTexts.push(node);
        origTexts.forEach(function (t, i) {
          var c = cloneTexts[i];
          if (!c) return;
          if (t === range.startContainer && t === range.endContainer)
            c.textContent = t.textContent.slice(range.startOffset, range.endOffset);
          else if (t === range.startContainer)
            c.textContent = t.textContent.slice(range.startOffset);
          else if (t === range.endContainer)
            c.textContent = t.textContent.slice(0, range.endOffset);
          else if (range.comparePoint(t, 0) !== 0)
            c.textContent = "";
        });
        if (clone.textContent) html += clone.outerHTML;
      });
    }
    if (!html) {
      var holder = document.createElement("div");
      holder.appendChild(range.cloneContents());
      html = holder.innerHTML;
    }
    e.clipboardData.setData("text/plain", plain);
    e.clipboardData.setData("text/html", html);
    e.preventDefault();
  });
  document.getElementById("btn-extract").addEventListener("click", async function () {
    var status = document.getElementById("extract-status");
    if (!ext || !ext.runtime) {
      status.textContent = "Reader extraction runs inside Oxide Browser.";
      return;
    }
    status.textContent = "Reading the current page…";
    try {
      renderArticle(await ext.runtime.sendMessage(
        { type: "oxide-reader-extract-current" }));
      status.textContent = "";
    } catch (e) {
      status.textContent = (e && e.message) || "Could not read that page.";
    }
  });
  if (ext && ext.runtime) {
    ext.runtime.sendMessage({ type: "oxide-reader-get" })
      .then(renderArticle).catch(function () { renderArticle(null); });
  }

  /* ---- appearance (persisted; Settings panel writes same keys) ---- */
  var store = {
    get: function (k, d) { try { return localStorage.getItem("oxide-reader-" + k) || d; } catch (e) { return d; } },
    set: function (k, v) {
      try { localStorage.setItem("oxide-reader-" + k, v); } catch (e) {}
      if (ext) { var o = {}; o["oxideReader-" + k] = v; ext.storage.local.set(o).catch(function () {}); }
    }
  };
  function setTheme(name, persist) {
    document.body.dataset.theme = name;
    document.querySelectorAll("[data-set-theme]").forEach(function (b) {
      b.classList.toggle("selected", b.dataset.setTheme === name);
    });
    if (persist !== false) { readerThemeStored = true; store.set("theme", name); }
  }
  /* Audit batch 3: with no stored Reader theme, the article
     follows the app theme (native forces prefers-color-scheme
     for explicit Light/Dark/Obsidian). The default is not
     persisted, so it keeps following until the user picks a
     Reader theme themselves; a stored choice always wins.
     Audit batch 4: native mirrors the resolved theme into slice
     storage ({oxideTheme} -> html[data-theme]), so Obsidian is
     distinct from Dark: pitch-black chrome (reader.css) and a
     Black article default. */
  var readerThemeStored = false;
  function applyAppTheme(t) {
    if (t !== "light" && t !== "dark" && t !== "obsidian") return;
    root.dataset.theme = t;
    if (!readerThemeStored) setTheme(defaultTheme(), false);
  }
  function defaultTheme() {
    if (root.dataset.theme === "obsidian") return "black";
    if (root.dataset.theme === "light") return "light";
    try {
      return window.matchMedia("(prefers-color-scheme: light)").matches
        ? "light" : "dark";
    } catch (e) { return "dark"; }
  }
  document.querySelectorAll("[data-set-theme]").forEach(function (b) {
    b.addEventListener("click", function () { setTheme(b.dataset.setTheme); });
  });
  var fontSize = 19;
  function applyFontSize() {
    fontSize = Math.min(28, Math.max(14, fontSize));
    root.style.setProperty("--font-size", fontSize + "px");
    document.getElementById("font-size-label").textContent = fontSize;
    store.set("font-size", String(fontSize));
  }
  document.getElementById("font-up").addEventListener("click", function () { fontSize++; applyFontSize(); });
  document.getElementById("font-down").addEventListener("click", function () { fontSize--; applyFontSize(); });
  function setFont(name) {
    document.querySelectorAll("#font-seg button").forEach(function (x) {
      x.classList.toggle("selected", x.dataset.font === name);
    });
    article.classList.toggle("sans", name === "sans");
    store.set("font", name);
  }
  document.querySelectorAll("#font-seg button").forEach(function (b) {
    b.addEventListener("click", function () { setFont(b.dataset.font); });
  });
  var width = document.getElementById("width-range");
  width.addEventListener("input", function () {
    root.style.setProperty("--col", width.value + "px");
    store.set("width", width.value);
  });
  var leading = document.getElementById("leading-range");
  leading.addEventListener("input", function () {
    root.style.setProperty("--leading", leading.value / 100);
    store.set("leading", leading.value);
  });
  function applyStored(prefs) {
    readerThemeStored = !!prefs.theme;
    setTheme(prefs.theme || defaultTheme(), !!prefs.theme);
    fontSize = Math.min(32, Math.max(12,
      parseInt(prefs["font-size"] || "19", 10) || 19));
    applyFontSize();
    setFont(prefs.font === "sans" ? "sans" : "serif");
    width.value = String(Math.min(1100, Math.max(420,
      parseInt(prefs.width || "680", 10) || 680)));
    root.style.setProperty("--col", width.value + "px");
    leading.value = String(Math.min(240, Math.max(120,
      parseInt(prefs.leading || "170", 10) || 170)));
    root.style.setProperty("--leading", leading.value / 100);
    var listenCard = document.querySelector(".listen-card");
    if (listenCard) listenCard.hidden = prefs.listen === "";
    // Google default ON in normal windows (stored choice wins).
    var want = prefs.engine === "offline" ? "offline" : "google";
    var g = document.querySelector('input[name="engine"][value="' + want + '"]');
    if (g && !g.checked) { g.checked = true; g.dispatchEvent(new Event("change")); }
  }
  // Extension storage is the source of truth (Settings panel writes there).
  if (ext) {
    ext.storage.local.get(null).then(function (all) {
      applyAppTheme(all && all.oxideTheme);
      var prefs = {};
      Object.keys(all || {}).forEach(function (k) {
        if (k.indexOf("oxideReader-") === 0)
          prefs[k.slice("oxideReader-".length)] = String(all[k]);
      });
      applyStored(prefs);
    }).catch(function () { applyStored({}); });
    ext.storage.onChanged.addListener(function (changes) {
      if (changes.oxideTheme)
        applyAppTheme(changes.oxideTheme.newValue);
      var prefs = {};
      var any = false;
      Object.keys(changes).forEach(function (k) {
        if (k.indexOf("oxideReader-") === 0) {
          prefs[k.slice("oxideReader-".length)] =
            String(changes[k].newValue ?? "");
          any = true;
        }
      });
      if (any) {
        // Merge over current control values so one key does not reset rest.
        applyStored(Object.assign({
          theme: readerThemeStored ? document.body.dataset.theme : "",
          "font-size": String(fontSize),
          font: article.classList.contains("sans") ? "sans" : "serif",
          width: width.value, leading: leading.value,
        }, prefs));
      }
    });
  } else {
    applyStored({ theme: store.get("theme", ""),
      "font-size": store.get("font-size", "19"), font: store.get("font", "serif"),
      width: store.get("width", "680"), leading: store.get("leading", "170"),
      engine: store.get("engine", "google") });
  }

  /* ---- translate (real routes, no demo dictionary) ---- */
  var btnTranslate = document.getElementById("btn-do-translate");
  var langTo = document.getElementById("lang-to");
  var langFrom = document.getElementById("lang-from");
  document.querySelectorAll('input[name="engine"]').forEach(function (radio) {
    radio.addEventListener("change", function () {
      document.getElementById("engine-offline").classList.toggle("selected", radio.value === "offline");
      document.getElementById("engine-google").classList.toggle("selected", radio.value === "google");
      var badge = document.querySelector(".badge");
      if (radio.value === "google") {
        badge.textContent = "Online";
        badge.style.background = "rgba(255,107,43,.14)";
        badge.style.color = "#FF6B2B";
        badge.style.borderColor = "rgba(255,107,43,.4)";
      } else {
        badge.textContent = "On-device";
        badge.style.background = ""; badge.style.color = ""; badge.style.borderColor = "";
      }
      store.set("engine", radio.value);
    });
  });
  document.getElementById("lang-swap").addEventListener("click", function () {
    if (langFrom.value !== "auto") {
      var t = langFrom.value; langFrom.value = langTo.value; langTo.value = t;
    }
  });
  btnTranslate.addEventListener("click", async function () {
    var status = document.getElementById("translate-status");
    var text = articleText();
    if (!text) { status.textContent = "Load an article first, then translate it."; return; }
    var engine = document.querySelector('input[name="engine"]:checked')?.value || "google";
    if (current && (current.incognito || current.tor)) {
      status.textContent = "Translation is off in Private and Tor windows.";
      return;
    }
    if (!ext || !ext.tabs) { status.textContent = "Translation runs inside Oxide Browser."; return; }
    try {
      var me = await ext.tabs.getCurrent();
      if (engine === "google") {
        var url = "https://translate.google.com/?sl=" + encodeURIComponent(langFrom.value) +
          "&tl=" + encodeURIComponent(langTo.value) +
          "&text=" + encodeURIComponent(text.slice(0, 4500)) + "&op=translate";
        if (me) await ext.tabs.update(me.id, { url: url });
        return;
      }
      // On-device: built-in Bergamot translator; article text copied for paste.
      try { await navigator.clipboard.writeText(text.slice(0, 20000)); } catch (e) {}
      if (me) await ext.tabs.update(me.id, { url: "about:translations" });
    } catch (e) {
      status.textContent = "Could not open the translator in this build.";
    }
  });
  var btnOriginal = document.getElementById("btn-original");
  if (btnOriginal) btnOriginal.hidden = true;

  /* Panel toggles from the address bar. Chrome menu grammar: one
     panel at final size instantly; Esc / outside click closes;
     opening via either trigger replaces, never stacks. */
  var panel = document.getElementById("panel");
  var panelBtns = [document.getElementById("btn-translate"),
    document.getElementById("btn-aa")];
  function setPanel(open) {
    panel.style.display = open ? "" : "none";
    panelBtns.forEach(function (b) {
      if (b) b.classList.toggle("active", open);
    });
  }
  panelBtns.forEach(function (b) {
    if (!b) return;
    b.addEventListener("click", function (e) {
      e.stopPropagation();
      setPanel(panel.style.display === "none");
    });
  });
  document.addEventListener("click", function (e) {
    if (panel.style.display === "none") return;
    if (!panel.contains(e.target)) setPanel(false);
  });
  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && panel.style.display !== "none")
      setPanel(false);
  });
  var btnReader = document.getElementById("btn-reader");
  if (btnReader) btnReader.addEventListener("click", async function () {
    // Back to the original page, same tab.
    if (current && current.url && ext && ext.tabs) {
      var me = await ext.tabs.getCurrent().catch(function () { return null; });
      if (me) ext.tabs.update(me.id, { url: current.url });
    }
  });

  /* ---- listen (on-device speech synthesis; stops on leave) ---- */
  var speaking = false;
  var listenLabel = document.getElementById("listen-label");
  function stopListen() {
    if ("speechSynthesis" in window) speechSynthesis.cancel();
    speaking = false;
    listenLabel.textContent = "Listen to this article";
  }
  function toggleListen() {
    if (speaking) { stopListen(); return; }
    if (!current) { listenLabel.textContent = "Load an article first"; return; }
    if (!("speechSynthesis" in window)) {
      listenLabel.textContent = "Listening isn't available on this device";
      return;
    }
    var utter = new SpeechSynthesisUtterance(articleText().slice(0, 8000));
    utter.lang = article.lang || "en";
    utter.rate = parseFloat(document.getElementById("listen-speed").value) || 1;
    utter.onend = stopListen;
    utter.onerror = stopListen;
    speechSynthesis.speak(utter);
    speaking = true;
    listenLabel.textContent = "Stop listening";
  }
  document.getElementById("btn-listen").addEventListener("click", toggleListen);
  document.getElementById("btn-listen-top").addEventListener("click", toggleListen);
  addEventListener("pagehide", stopListen);
})();
