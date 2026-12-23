/*
 * Oxide AMO brand. Changes the install-button wording on addons.mozilla.org
 * and shows the installed state Firefox shows: an add-on that is already
 * installed reads "Remove from Oxide" (or "Installed in Oxide" when Oxide
 * will not remove it, e.g. bundled uBlock) instead of "Add to Oxide".
 *
 * How the state is known: the slug comes from the page address, and the
 * background script resolves it to the add-on ID (guid) through AMO's own
 * API and asks the app whether that one ID is installed (a content script
 * cannot hold a native port on GeckoView, and its fetch is subject to the
 * page's CSP and to Shield/uBlock page rules; the background's fetch runs
 * with the extension's AMO host permission and neither applies). Only that one ID is asked about;
 * no installed list ever enters the page. Removing asks first, naming the
 * add-on the app says is installed, and the button flips back only when the
 * app confirms the add-on is gone. State is re-checked after an install
 * click, on focus, and periodically while the page is visible, so installs
 * and removals done elsewhere are reflected without a reload.
 *
 * only install/compatibility elements are candidates (review and
 * description links are never touched), label attributes are only rewritten
 * when the whole label is (or starts with) a known phrase, button text split
 * across child spans is handled, a few non-English AMO locales are covered,
 * and mutations rescan only the changed subtrees instead of the whole body.
 * Nothing sets innerHTML or removes attributes. The attributes written are
 * aria-label, title, aria-disabled and data-oxide-amo-state.
 */
(function () {
  "use strict";

  var PHRASES = [
    ["Add to Firefox", "Add to Oxide"],
    ["Remove from Firefox", "Remove from Oxide"],
    ["Only with Firefox", "Works in Oxide"],
    // Common AMO locales (exact button strings).
    ["Zu Firefox hinzufügen", "Zu Oxide hinzufügen"],
    ["Aus Firefox entfernen", "Aus Oxide entfernen"],
    ["Ajouter à Firefox", "Ajouter à Oxide"],
    ["Retirer de Firefox", "Retirer de Oxide"],
    ["Añadir a Firefox", "Añadir a Oxide"],
    ["Eliminar de Firefox", "Eliminar de Oxide"],
    ["Aggiungi a Firefox", "Aggiungi a Oxide"],
    ["Rimuovi da Firefox", "Rimuovi da Oxide"],
    ["Adicionar ao Firefox", "Adicionar ao Oxide"],
    ["Remover do Firefox", "Remover do Oxide"],
    ["Toevoegen aan Firefox", "Toevoegen aan Oxide"],
    ["Verwijderen uit Firefox", "Verwijderen uit Oxide"]
  ];

  // Install/compatibility elements only — not every link or button on the page.
  var CANDIDATES = '[class*="InstallButton"], [class*="Compatib"], ' +
    'a[class*="Button--action"], button[class*="Button--action"]';
  var TEXT_NODE = 3;
  var LABEL_ATTRIBUTES = ["aria-label", "title"];

  // Returns the replacement when the whole trimmed value is one phrase, else null.
  function phraseFor(value) {
    if (typeof value !== "string") return null;
    var trimmed = value.trim();
    for (var i = 0; i < PHRASES.length; i++) {
      if (trimmed === PHRASES[i][0]) return PHRASES[i][1];
    }
    return null;
  }

  function brandText(value) {
    var replacement = phraseFor(value);
    if (replacement === null) return null;
    return value.replace(value.trim(), replacement);
  }

  // Labels only: rewrite when the whole label is a phrase, or starts with a
  // phrase followed by a separator (e.g. "Add to Firefox: uBlock Origin").
  // A phrase buried mid-sentence (review links etc.) is left alone.
  function brandLabel(value) {
    if (typeof value !== "string") return value;
    var trimmed = value.trim();
    for (var i = 0; i < PHRASES.length; i++) {
      var from = PHRASES[i][0];
      if (trimmed === from) return value.replace(from, PHRASES[i][1]);
      if (trimmed.indexOf(from) === 0) {
        var rest = trimmed.slice(from.length);
        if (/^[\s:·\-–—(]/.test(rest)) return value.replace(from, PHRASES[i][1]);
      }
    }
    return value;
  }

  function textNodesOf(el) {
    var out = [];
    var stack = [el];
    while (stack.length) {
      var node = stack.pop();
      if (node.nodeType === TEXT_NODE) { out.push(node); continue; }
      var kids = node.childNodes || [];
      for (var k = kids.length - 1; k >= 0; k--) stack.push(kids[k]);
    }
    return out;
  }

  function brandElement(el) {
    var changed = 0;
    var nodes = textNodesOf(el);
    // Whole-element text is one phrase but split across spans: put the
    // replacement in the first non-empty text node and clear the rest.
    var whole = phraseFor(el.textContent || "");
    if (whole !== null && nodes.length > 1) {
      var placed = false;
      for (var n = 0; n < nodes.length; n++) {
        if (!placed && nodes[n].nodeValue.trim()) {
          if (nodes[n].nodeValue !== whole) { nodes[n].nodeValue = whole; changed++; }
          placed = true;
        } else if (nodes[n].nodeValue) {
          nodes[n].nodeValue = "";
          changed++;
        }
      }
    } else {
      for (var i = 0; i < nodes.length; i++) {
        var next = brandText(nodes[i].nodeValue);
        if (next !== null && next !== nodes[i].nodeValue) {
          nodes[i].nodeValue = next;
          changed++;
        }
      }
    }
    for (var a = 0; a < LABEL_ATTRIBUTES.length; a++) {
      var name = LABEL_ATTRIBUTES[a];
      var value = el.getAttribute ? el.getAttribute(name) : null;
      if (value && value.indexOf("Firefox") !== -1) {
        var labelNext = brandLabel(value);
        if (labelNext !== value) {
          el.setAttribute(name, labelNext);
          changed++;
        }
      }
    }
    return changed;
  }

  function scan(root) {
    if (!root) return 0;
    var total = 0;
    if (root.nodeType === 1 && root.matches && root.matches(CANDIDATES)) {
      total += brandElement(root);
    }
    if (!root.querySelectorAll) return total;
    var list = root.querySelectorAll(CANDIDATES);
    for (var i = 0; i < list.length; i++) total += brandElement(list[i]);
    return total;
  }

  // --- Installed state -----------------------------------------------------
  //
  // currentState is the app's answer for this page's add-on:
  //   null                      unknown yet (button keeps its branded label)
  //   {installed:false}         "Add to Oxide", click installs as before
  //   {installed:true, removable:true}   "Remove from Oxide", click removes
  //   {installed:true, removable:false}  "Installed in Oxide", click inert
  //   {removing:true, ...}      "Removing…", click inert
  var currentSlug = null;
  var currentId = null;
  var currentState = null;
  var port = null;
  var nextRequestId = 1;
  var pendingReplies = {};
  var pollTimer = null;
  var pollUntil = 0;
  // Diagnostics stages already reported for this page (once each, so the
  // 10s poll cannot spam the app log) and the bounded fast-retry count
  // after a failed state check.
  var diagSent = {};
  var DIAG_STAGES = ["content-start", "slug-ok", "slug-none",
    "guid-ok", "guid-fail", "state-ok-installed",
    "state-ok-not-installed", "state-fail", "port-disconnect",
    "mozapi-present", "mozapi-absent", "mozapi-hit", "mozapi-miss"];
  var stateFailures = 0;
  var MAX_STATE_RETRIES = 6;
  var wiredButtons = typeof WeakSet !== "undefined" ? new WeakSet() : null;

  // Store page slug from the address, e.g. /en-US/firefox/addon/clearurls/
  // -> "clearurls". AMO also serves the Android storefront at
  // /en-US/android/addon/<slug>/ (the path an Android browser lands on
  // from AMO search/home); the old regex accepted only /firefox/, so on
  // those pages no slug was found, no state was ever requested, and an
  // installed add-on kept reading "Add to Oxide" (v41b). Dart's
  // AddonService.storePageSlug has the same gap for its own callers.
  function slugFromPath(pathname) {
    var m = /^(?:\/[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,4})?)?(?:\/(?:firefox|android))?\/addon\/([A-Za-z0-9._-]+)(?:\/.*)?$/
      .exec(String(pathname || ""));
    return m ? m[1] : null;
  }


  function stateLabel(state) {
    if (!state || !state.installed) return null;
    if (state.removing) return "Removing…";
    return state.removable ? "Remove from Oxide" : "Installed in Oxide";
  }

  // Install buttons only (not compatibility notices): the elements whose
  // click would install this page's add-on.
  var INSTALL_BUTTONS = '[class*="InstallButton"], ' +
    'a[class*="Button--action"], button[class*="Button--action"]';

  function isInstallButton(el) {
    if (!el || el.nodeType !== 1) return false;
    var text = (el.textContent || "").trim();
    // Compatibility notices ("Only with Firefox" / "Works in Oxide") are
    // branded but are not install actions and never carry state.
    if (text === "Only with Firefox" || text === "Works in Oxide") return false;
    // The main action reads Add/Remove (or a state label we set, or a
    // localised phrase). A bare download href is not enough: the version
    // history's "Download file" links point at the same /downloads/file/
    // URLs and must keep installing that older version, never carry state.
    if (/^(Add to|Remove from|Installed in|Removing|Install Theme|Remove Theme)/.test(text)) {
      return true;
    }
    if (phraseFor(text) !== null) return true;
    var href = el.getAttribute ? el.getAttribute("href") : null;
    var isDownload = href && (href.indexOf("/downloads/file/") !== -1 ||
      /\.xpi(?:[?#]|$)/.test(href));
    // Icon-only download action (no label to judge by).
    return !!isDownload && text === "";
  }

  function setButtonText(el, label) {
    var nodes = textNodesOf(el);
    var placed = false;
    var changed = 0;
    for (var i = 0; i < nodes.length; i++) {
      if (!placed && nodes[i].nodeValue.trim()) {
        if (nodes[i].nodeValue !== label) { nodes[i].nodeValue = label; changed++; }
        placed = true;
      } else if (placed && nodes[i].nodeValue) {
        nodes[i].nodeValue = "";
        changed++;
      }
    }
    if (el.setAttribute) {
      if (el.getAttribute("aria-label") !== label) {
        el.setAttribute("aria-label", label);
        changed++;
      }
      if (el.getAttribute("title") !== label) {
        el.setAttribute("title", label);
        changed++;
      }
    }
    return changed;
  }

  // Applies currentState to one install button. Returns true when the
  // button now carries a state label (so branding must not overwrite it).
  function applyStateToElement(el, state) {
    if (!isInstallButton(el)) return false;
    wireButton(el);
    var label = stateLabel(state);
    if (label === null) {
      // Unknown state: leave the branded label alone. Known not-installed:
      // clear any state we set earlier and force "Add to Oxide" over a
      // stale Remove/Installed label (ours, or one AMO rendered itself),
      // so the click installs again. A localised Add label is kept as is.
      if (state && !state.installed) {
        var text = (el.textContent || "").trim();
        if ((el.getAttribute && el.getAttribute("data-oxide-amo-state")) ||
            /^(Remove from|Installed in|Removing)/.test(text)) {
          el.setAttribute("data-oxide-amo-state", "");
          el.setAttribute("aria-disabled", "false");
          setButtonText(el, "Add to Oxide");
        }
      }
      return false;
    }
    var mark = state.removing ? "removing" : (state.removable ? "remove" : "installed");
    if (el.setAttribute) {
      if (el.getAttribute("data-oxide-amo-state") !== mark) {
        el.setAttribute("data-oxide-amo-state", mark);
      }
      var disabled = mark === "remove" ? "false" : "true";
      if (el.getAttribute("aria-disabled") !== disabled) {
        el.setAttribute("aria-disabled", disabled);
      }
    }
    setButtonText(el, label);
    return true;
  }

  function applyState() {
    if (!document.body || !document.body.querySelectorAll) return;
    var list = document.body.querySelectorAll(INSTALL_BUTTONS);
    for (var i = 0; i < list.length; i++) applyStateToElement(list[i], currentState);
  }

  function wireButton(el) {
    if (!el.addEventListener) return;
    if (wiredButtons) {
      if (wiredButtons.has(el)) return;
      wiredButtons.add(el);
    } else if (el.getAttribute && el.getAttribute("data-oxide-amo-wired")) {
      return;
    } else if (el.setAttribute) {
      el.setAttribute("data-oxide-amo-wired", "1");
    }
    el.addEventListener("click", onInstallButtonClick, true);
  }

  // Pure click decision, split out for tools/amo_brand_check.js. Returns
  // "install" (let the click through), "inert", "cancelled" or "remove".
  function handleStateClick(event, state, confirmFn, removeFn) {
    if (!state || !state.installed) return "install";
    // Installed: never follow the install link again.
    event.preventDefault();
    event.stopPropagation();
    if (event.stopImmediatePropagation) event.stopImmediatePropagation();
    if (!state.removable || state.removing) return "inert";
    var name = state.name || "this add-on";
    if (confirmFn && !confirmFn("Remove " + name + " from Oxide?")) {
      return "cancelled";
    }
    removeFn();
    return "remove";
  }

  function onInstallButtonClick(event) {
    var state = currentState;
    var confirmFn = typeof window !== "undefined" && window.confirm
      ? function (msg) { return window.confirm(msg); }
      : null;
    var action = handleStateClick(event, state, confirmFn, function () {
      startRemove(state);
    });
    if (action === "install") {
      // Installing: let the click through, then poll until the app reports
      // the add-on installed so the button flips without a reload.
      pollUntil = Date.now() + 90000;
      schedulePoll(1500);
    }
  }

  function startRemove(state) {
    var name = state.name || "this add-on";
    var slug = currentSlug;
    var id = currentId;
    currentState = {
      installed: true, removable: true, removing: true,
      name: state.name, version: state.version, enabled: state.enabled
    };
    applyState();
    requestFromApp("amoRemove", { id: id, slug: slug }).then(function (reply) {
      // SPA-navigated to another add-on meanwhile: its state is not ours
      // to flip; the next refresh answers for the new page.
      if (currentSlug !== slug || currentId !== id) return;
      if (reply && reply.ok && reply.id === id && !reply.installed) {
        currentState = { installed: false, removable: false };
      } else {
        if (typeof window !== "undefined" && window.alert) {
          window.alert("Could not remove " + name + ". Remove it from Extensions.");
        }
        currentState = state;
        refreshState();
      }
      applyState();
      schedule([document.body]);
    });
  }

  function connectPort() {
    if (port) return port;
    if (typeof browser === "undefined" || !browser.runtime ||
        !browser.runtime.connect) {
      return null;
    }
    var p;
    try {
      p = browser.runtime.connect({ name: "oxide-amo-brand-tab" });
    } catch (e) {
      return null;
    }
    port = p;
    p.onMessage.addListener(function (msg) {
      if (!msg || (msg.type !== "amoState" && msg.type !== "amoRemoved")) return;
      var resolve = pendingReplies[msg.requestId];
      if (!resolve) return;
      delete pendingReplies[msg.requestId];
      resolve(msg);
    });
    if (p.onDisconnect && p.onDisconnect.addListener) {
      p.onDisconnect.addListener(function () {
        if (port === p) port = null;
        // Cannot report this over the port that just died; the next
        // successful connect carries it (see reportDiag queue below).
        diagSent["port-disconnect"] = false;
        pendingDiag.push("port-disconnect");
        var waiting = pendingReplies;
        pendingReplies = {};
        for (var id in waiting) waiting[id](null);
      });
    }
    return p;
  }

  // Stage diagnostics for the app log, relayed by the background. Stage
  // names only: no slug, add-on ID or installed inventory. Each stage is
  // sent at most once per page; stages that occur while the port is down
  // are queued and flushed on the next connect.
  var pendingDiag = [];
  function reportDiag(stage) {
    if (diagSent[stage]) return;
    diagSent[stage] = true;
    var p = connectPort();
    if (!p) { pendingDiag.push(stage); return; }
    var toSend = pendingDiag;
    pendingDiag = [];
    toSend.push(stage);
    for (var i = 0; i < toSend.length; i++) {
      try { p.postMessage({ type: "amoDiag", stage: toSend[i] }); } catch (e) {}
    }
  }

  function requestFromApp(type, fields) {
    return new Promise(function (resolve) {
      var p = connectPort();
      if (!p || !fields || (!fields.id && !fields.slug)) { resolve(null); return; }
      var requestId = nextRequestId++;
      var settled = false;
      pendingReplies[requestId] = function (reply) {
        if (settled) return;
        settled = true;
        resolve(reply);
      };
      setTimeout(function () {
        if (settled) return;
        settled = true;
        delete pendingReplies[requestId];
        resolve(null);
      }, 10000);
      try {
        var msg = { type: type, requestId: requestId };
        if (fields.id) msg.id = fields.id;
        if (fields.slug) msg.slug = fields.slug;
        p.postMessage(msg);
      } catch (e) {
        delete pendingReplies[requestId];
        if (!settled) { settled = true; resolve(null); }
      }
    });
  }

  // Fallback only, when the app relay did not answer but the background
  // did resolve the guid: navigator.mozAddonManager is the API Firefox
  // itself uses on AMO, but in GeckoView AMO's own page does not flip to
  // "Remove" for an installed add-on, so it is absent or inert here and
  // must never be the primary route (and its uninstall() would bypass
  // the app's bundled-uBlock/built-in protections, so it is never used
  // to remove). A positive hit is trusted as installed-but-not-removable;
  // a miss proves nothing and leaves the state unknown.
  function mozAddonFallback(id, slug) {
    var api = null;
    try {
      api = typeof navigator !== "undefined" ? navigator.mozAddonManager : null;
    } catch (e) { api = null; }
    if (!api || typeof api.getAddonByID !== "function" || !id) {
      return Promise.resolve(null);
    }
    return api.getAddonByID(id).then(function (addon) {
      if (currentSlug !== slug) return null;
      if (!addon) { reportDiag("mozapi-miss"); return null; }
      reportDiag("mozapi-hit");
      if (!(currentState && currentState.removing)) {
        currentState = {
          installed: true, removable: false,
          enabled: addon.enabled !== false,
          name: typeof addon.name === "string" ? addon.name : "",
          version: typeof addon.version === "string" ? addon.version : ""
        };
        applyState();
      }
      return currentState;
    }).catch(function () { return null; });
  }

  function refreshState() {
    var slug = slugFromPath(
      typeof location !== "undefined" ? location.pathname : ""
    );
    if (!slug) {
      if (currentSlug !== null) {
        currentSlug = null;
        currentId = null;
        currentState = null;
      }
      reportDiag("slug-none");
      return Promise.resolve(null);
    }
    reportDiag("slug-ok");
    if (currentSlug !== slug) {
      currentSlug = slug;
      currentId = null;
      currentState = null;
    }
    // The background resolves slug -> guid (AMO API, extension fetch) and
    // relays the one-ID installed check to the app; the reply carries the
    // guid back so Remove can name the exact ID the app answered for.
    return requestFromApp("amoState", { slug: slug, id: currentId }).then(function (reply) {
      if (currentSlug !== slug) return null;
      if (reply && typeof reply.id === "string" && reply.id) currentId = reply.id;
      if (!reply || !reply.ok || !currentId || reply.id !== currentId) {
        // Relay/app not answering yet (extension still installing, native
        // port reconnecting, guid lookup failing): retry a few times at
        // 2.5s instead of leaving the button on "Add to Oxide" until the
        // 10s poll, then fall back to that poll. Bounded so a dead relay
        // stays quiet. The mozAddonManager probe runs meanwhile.
        reportDiag("state-fail");
        if (stateFailures < MAX_STATE_RETRIES) {
          stateFailures++;
          setTimeout(function () {
            if (currentSlug === slug) refreshState();
          }, 2500);
        }
        return mozAddonFallback(currentId, slug).then(function () {
          return currentState;
        });
      }
      stateFailures = 0;
      reportDiag(reply.installed === true
        ? "state-ok-installed" : "state-ok-not-installed");
      // Never clobber an in-flight removal with a stale poll answer.
      if (!(currentState && currentState.removing)) {
        currentState = {
          installed: reply.installed === true,
          removable: reply.removable === true,
          enabled: reply.enabled === true,
          name: typeof reply.name === "string" ? reply.name : "",
          version: typeof reply.version === "string" ? reply.version : ""
        };
      }
      applyState();
      return currentState;
    });
  }

  function schedulePoll(delay) {
    if (pollTimer !== null) return;
    pollTimer = setTimeout(function () {
      pollTimer = null;
      refreshState().then(function () {
        if (currentState && currentState.installed) return;
        if (Date.now() < pollUntil) schedulePoll(1500);
      });
    }, delay);
  }

  var pendingRoots = [];
  var timer = null;
  function schedule(roots) {
    if (roots) {
      for (var i = 0; i < roots.length; i++) {
        if (roots[i] && pendingRoots.indexOf(roots[i]) < 0) pendingRoots.push(roots[i]);
      }
    }
    if (timer !== null) return;
    timer = setTimeout(function () {
      timer = null;
      var toScan = pendingRoots.length ? pendingRoots : [document.body];
      pendingRoots = [];
      for (var j = 0; j < toScan.length; j++) {
        if (toScan[j] && toScan[j].isConnected !== false) scan(toScan[j]);
      }
      // React may have restored "Add to Firefox" over a state label; the
      // scan above re-branded it, and this puts the state label back. A SPA
      // navigation to another add-on re-resolves slug, ID and state.
      var slug = slugFromPath(
        typeof location !== "undefined" ? location.pathname : ""
      );
      if (slug !== currentSlug) refreshState();
      else applyState();
    }, 120);
  }

  function start() {
    if (!document.body) return;
    scan(document.body);
    reportDiag("content-start");
    var mozApi = null;
    try {
      mozApi = typeof navigator !== "undefined" ? navigator.mozAddonManager : null;
    } catch (e) { mozApi = null; }
    reportDiag(mozApi && typeof mozApi.getAddonByID === "function"
      ? "mozapi-present" : "mozapi-absent");
    // React re-renders the button text; the observer brands it again, scanning
    // only the mutated subtrees. Our own edits make a further pass, but that
    // pass finds nothing to change, so it stops.
    var observer = new MutationObserver(function (mutations) {
      var roots = [];
      for (var i = 0; i < mutations.length; i++) {
        var m = mutations[i];
        roots.push(m.type === "childList" ? m.target : (m.target.parentElement || m.target));
      }
      schedule(roots);
    });
    observer.observe(document.body, {
      childList: true,
      subtree: true,
      characterData: true,
      attributes: true,
      attributeFilter: LABEL_ATTRIBUTES
    });
    window.addEventListener("popstate", function () {
      schedule([document.body]);
      refreshState();
    });
    window.addEventListener("focus", function () { refreshState(); });
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden) refreshState();
    });
    // Reflect installs/removals done elsewhere (Extensions screen, another
    // tab) without a reload. Only while visible, only on an add-on page.
    setInterval(function () {
      if (!document.hidden && currentSlug) refreshState();
    }, 10000);
    refreshState();
  }

  if (typeof module !== "undefined" && module.exports) {
    // Test hook for tools/amo_brand_check.js. Not present inside the extension.
    module.exports = {
      brandText: brandText, brandLabel: brandLabel, brandElement: brandElement,
      scan: scan, PHRASES: PHRASES, slugFromPath: slugFromPath,
      stateLabel: stateLabel,
      isInstallButton: isInstallButton, applyStateToElement: applyStateToElement,
      handleStateClick: handleStateClick, DIAG_STAGES: DIAG_STAGES
    };
  } else {
    start();
  }
})();
