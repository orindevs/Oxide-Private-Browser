// Oxide Logins (built-in content script, engine plan E4 login item).
// Catches a submitted login and sends it to the app, which saves it in the Oxide vault.
// Also reports the playing video for background audio, on standard tabs only.
// Fills a login the app chooses. Talks to the extension background script
// (background.js) over a runtime port; the background owns the native port
// to the app, because a content script's connectNative port never connects
// on GeckoView (the Reader failure). The background stamps this document's
// real tab/URL onto everything forwarded to the app.
// The extension is off in private browsing, so private and onion tabs never run this.
//
// capture requires a visible password field in a form whose
// action is same-origin (or empty), and the field must have been edited by the
// user (trusted input event) or filled by Oxide — a page script cannot poison
// the vault with a hidden/synthetic submit. The submit payload now carries the
// page origin and form-action origin inside the existing json string so the
// app can bind the credential to the submitting document instead of whatever
// URL is current when the message lands. Fill only uses a visible,
// current-password field in a same-origin-action form (with a single-field
// no-form fallback for SPA logins), pairs it with a username field from the
// same form, overwrites a mismatched prefilled username, refuses cleartext
// http fill except .onion/localhost, and reports fill success back.
(function () {
  if (typeof browser === "undefined" || !browser.runtime || !browser.runtime.connect) return;
  if (location.protocol.indexOf("http") !== 0) return;
  if (window.__oxideLogins) return;
  window.__oxideLogins = true;

  // Port to the background script, reconnected with backoff if the
  // background page restarts (its native port and tab map are rebuilt, and
  // this document must re-register or capture/fill silently stop).
  var port = null;
  var reconnectDelayMs = 1000;
  function post(msg) {
    try { if (port) port.postMessage(msg); } catch (e) {}
  }
  function connect() {
    var p;
    try {
      p = browser.runtime.connect({ name: "oxide-logins-tab" });
    } catch (e) {
      scheduleReconnect();
      return;
    }
    port = p;
    reconnectDelayMs = 1000;
    p.onMessage.addListener(handleMessage);
    if (p.onDisconnect && p.onDisconnect.addListener) {
      p.onDisconnect.addListener(function () {
        if (port === p) port = null;
        scheduleReconnect();
      });
    }
  }
  function scheduleReconnect() {
    var delay = reconnectDelayMs;
    reconnectDelayMs = Math.min(reconnectDelayMs * 2, 30000);
    setTimeout(connect, delay);
  }

  // Fields the user actually typed into, and fields Oxide filled. WeakSets so
  // removed DOM nodes are not retained.
  var edited = typeof WeakSet !== "undefined" ? new WeakSet() : null;
  var filledByOxide = typeof WeakSet !== "undefined" ? new WeakSet() : null;
  // Value snapshots at the last trusted edit / Oxide fill (audit
  // F-bab8364b86): capture is refused if script swapped the credential
  // after the user typed it, even if the submit itself looks trusted.
  var trustedValues = typeof WeakMap !== "undefined" ? new WeakMap() : null;
  // Last user name typed on this document, for multi-step sign-ins that
  // ask for the user name first and swap in the password step without a
  // navigation (the user-name field is gone by submit time). In memory
  // only, this document only; never stored or sent anywhere else.
  var lastUsername = "";
  document.addEventListener("input", function (ev) {
    if (ev.isTrusted && edited && ev.target && ev.target.tagName === "INPUT") {
      edited.add(ev.target);
      if (trustedValues) trustedValues.set(ev.target, ev.target.value);
      var ac = (ev.target.getAttribute("autocomplete") || "").toLowerCase();
      var type = (ev.target.getAttribute("type") || "").toLowerCase();
      if ((ac === "username" || ac === "email" || type === "email") &&
          ev.target.value) {
        lastUsername = ev.target.value;
      }
    }
  }, true);

  function textLike(el) {
    var t = (el.getAttribute("type") || "text").toLowerCase();
    return t === "text" || t === "email" || t === "tel";
  }

  function autocompleteOf(el) {
    return (el.getAttribute("autocomplete") || "").toLowerCase().trim();
  }

  // Real visibility: laid out, not display:none / visibility:hidden /
  // opacity:0, and with a non-trivial box. offsetParent alone let 1x1,
  // off-screen and transparent trap fields pass.
  function shown(el) {
    if (!el || el.disabled || el.readOnly) return false;
    if (el.offsetParent === null && el.getClientRects().length === 0) return false;
    var rect = el.getBoundingClientRect();
    if (rect.width < 8 || rect.height < 8) return false;
    try {
      var style = window.getComputedStyle(el);
      if (style.display === "none" || style.visibility === "hidden" ||
          style.visibility === "collapse" || Number(style.opacity) === 0) {
        return false;
      }
    } catch (e) {}
    return true;
  }

  // The form's action origin, or "" for no/empty action (submits to the page).
  function formActionOrigin(form) {
    if (!form) return "";
    var action = form.getAttribute("action");
    if (!action) return "";
    try {
      return new URL(action, location.href).origin;
    } catch (e) {
      return "invalid";
    }
  }

  function sameOriginForm(form) {
    var origin = formActionOrigin(form);
    return origin === "" || origin === location.origin;
  }

  function setVal(el, v) {
    var desc = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), "value");
    if (desc && desc.set) desc.set.call(el, v); else el.value = v;
    if (filledByOxide) filledByOxide.add(el);
    if (trustedValues) trustedValues.set(el, el.value);
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function fillAllowedHere() {
    if (location.protocol === "https:") return true;
    var host = (location.hostname || "").toLowerCase().replace(/\.$/, "");
    // http over Tor (.onion) and loopback development are not cleartext leaks.
    return /\.onion$/.test(host) || host === "localhost" || host === "127.0.0.1" || host === "[::1]";
  }

  function usernameIn(scope, pw) {
    var inputs = scope.querySelectorAll("input");
    var best = null;
    var bestScore = -1;
    for (var j = 0; j < inputs.length; j++) {
      var el = inputs[j];
      if (el === pw || !textLike(el) || !shown(el)) continue;
      var ac = autocompleteOf(el);
      if (ac === "one-time-code") continue;
      var score = 0;
      if (ac === "username" || ac === "email") score += 4;
      // Prefer a field before the password field in document order.
      if (pw.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_PRECEDING) score += 2;
      if ((el.getAttribute("type") || "").toLowerCase() === "email") score += 1;
      if (score > bestScore) { bestScore = score; best = el; }
    }
    return best;
  }

  function fill(u, p) {
    if (!fillAllowedHere()) return false;
    var pws = document.querySelectorAll("input[type=password]");
    var candidates = [];
    for (var i = 0; i < pws.length; i++) {
      var pw = pws[i];
      if (!shown(pw)) continue;
      var ac = autocompleteOf(pw);
      // Never fill a saved password into a new-password or one-time-code field.
      if (ac === "new-password" || ac === "one-time-code") continue;
      candidates.push(pw);
    }
    if (!candidates.length) return false;

    // Prefer a candidate inside a same-origin-action form, current-password first.
    var chosen = null;
    var chosenUser = null;
    var bestScore = -1;
    for (var c = 0; c < candidates.length; c++) {
      var cand = candidates[c];
      if (!cand.form || !sameOriginForm(cand.form)) continue;
      var score = autocompleteOf(cand) === "current-password" ? 2 : 0;
      var user = usernameIn(cand.form, cand);
      if (user) score += 1;
      if (score > bestScore) { bestScore = score; chosen = cand; chosenUser = user; }
    }
    if (!chosen) {
      // SPA login with no <form>: only when there is exactly one eligible
      // password field in the whole document, so there is no ambiguity about
      // where the password lands.
      if (candidates.length !== 1 || candidates[0].form) return false;
      chosen = candidates[0];
      chosenUser = usernameIn(document, chosen);
    }
    if (chosenUser && u) {
      // Overwrite a mismatched prefilled username instead of pairing this
      // account's password with another account's username.
      if (!chosenUser.value || chosenUser.value.trim().toLowerCase() !== u.trim().toLowerCase()) {
        setVal(chosenUser, u);
      }
    }
    setVal(chosen, p);
    return true;
  }


  // Field token for profile fill: the standard autocomplete token when
  // the page declares one, else a conservative guess from name/id/label
  // text (many checkout forms declare nothing). Guessed fields are only
  // filled while empty, so a wrong guess never overwrites typed text.
  function inferToken(el) {
    var hay = ((el.getAttribute("name") || "") + " " +
      (el.getAttribute("id") || "") + " " +
      (el.getAttribute("placeholder") || "") + " " +
      (el.getAttribute("aria-label") || "")).toLowerCase()
      .replace(/[^a-z0-9]/g, "");
    if (!hay) return "";
    var rules = [
      ["cc-number", /cardnumber|ccnumber|creditcardnumber|cardnum|pan$/],
      ["cc-csc", /cvc|cvv|securitycode|cardcode|ccsc/],
      ["cc-exp-month", /expmonth|expirymonth|expirationmonth|ccmonth/],
      ["cc-exp-year", /expyear|expiryyear|expirationyear|ccyear/],
      ["cc-exp", /expdate|expirydate|expirationdate|ccexp|validthru|expiry|expiration/],
      ["cc-name", /nameoncard|cardholder|ccname/],
      ["postal-code", /postalcode|zipcode|postcode|zip$|postal/],
      ["street-address", /streetaddress|addressline1|address1|street/],
      ["address-level2", /city|town/],
      ["address-level1", /state|province|region|county/],
      ["country-name", /country/],
      ["tel", /phonenumber|mobile|telephone|phone|tel$/],
      ["email", /email/],
      ["given-name", /firstname|givenname|fname/],
      ["family-name", /lastname|familyname|surname|lname/],
      ["name", /fullname|yourname/]
    ];
    for (var i = 0; i < rules.length; i++) {
      if (rules[i][1].test(hay)) return rules[i][0];
    }
    return "";
  }

  function setSelect(el, v) {
    var want = String(v).toLowerCase();
    var opts = el.options || [];
    for (var i = 0; i < opts.length; i++) {
      var value = String(opts[i].value || "").toLowerCase();
      var text = String(opts[i].text || "").trim().toLowerCase();
      // Month/year selects: accept 3 / 03 / March-ish starts, 2030 / 30.
      var numeric = /^\d+$/.test(want) &&
        (value === want || value === String(parseInt(want, 10)) ||
         text === want || text === String(parseInt(want, 10)) ||
         (want.length === 4 && (value === want.slice(2) || text === want.slice(2))));
      if (value === want || text === want || numeric) {
        el.selectedIndex = i;
        if (filledByOxide) filledByOxide.add(el);
        el.dispatchEvent(new Event("input", { bubbles: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
        return true;
      }
    }
    return false;
  }

  function profileValue(el, token, fields) {
    if (token === "cc-exp") {
      // MM/YY fields (short maxlength or a YY placeholder) get the short
      // form; everything else gets MM/YYYY.
      var hint = ((el.getAttribute("placeholder") || "") + " " +
        (el.getAttribute("aria-label") || "")).toLowerCase();
      var max = el.getAttribute("maxlength");
      if (fields["cc-exp-short"] &&
          ((max && Number(max) <= 5) || /yy(?!yy)/.test(hint))) {
        return fields["cc-exp-short"];
      }
    }
    return fields[token];
  }

  function fillProfile(fields) {
    if (!fillAllowedHere()) return false;
    var filled = 0;
    var inputs = document.querySelectorAll("input, select, textarea");
    for (var i = 0; i < inputs.length; i++) {
      var el = inputs[i];
      if (!shown(el)) continue;
      var type = (el.getAttribute("type") || "text").toLowerCase();
      if (type === "password" || type === "hidden" || type === "checkbox" ||
          type === "radio" || type === "file" || type === "search") continue;
      var token = "";
      var declared = false;
      var tokens = autocompleteOf(el).split(/\s+/);
      for (var t = 0; t < tokens.length; t++) {
        if (fields[tokens[t]]) { token = tokens[t]; declared = true; break; }
      }
      if (!token) token = inferToken(el);
      if (!token) continue;
      var v = profileValue(el, token, fields);
      if (!v) continue;
      // A guessed field that already has text is left alone.
      if (!declared && el.value) continue;
      if (el.tagName === "SELECT") {
        if (setSelect(el, String(v))) filled++;
      } else {
        setVal(el, String(v));
        filled++;
      }
    }
    return filled > 0;
  }
  // Fixed page actions (same names as the WebView path). Anything else gets ok:false.
  // Adds pageMetrics / scrollToY (full-page screenshot), pageArchive
  // (local page archive) and fingerprintProbe (self-test). All are fixed
  // names with at most one numeric argument; no script text ever arrives.
  function pageMetrics() {
    var doc = document.documentElement;
    var height = Math.max(
      doc ? doc.scrollHeight : 0,
      document.body ? document.body.scrollHeight : 0
    );
    return JSON.stringify({
      scrollY: Math.round(window.scrollY || 0),
      innerHeight: Math.round(window.innerHeight || 0),
      innerWidth: Math.round(window.innerWidth || 0),
      scrollHeight: Math.round(height),
      dpr: window.devicePixelRatio || 1
    });
  }

  // Sanitised HTML for the local page archive: scripts, frames, objects,
  // event-handler attributes and javascript: URLs are removed, and form
  // values are blanked so a typed password is never archived. The app
  // shows the text and can export this HTML; it never renders it.
  function pageArchive() {
    var clone = document.documentElement.cloneNode(true);
    // Exported archives are opened as local .html files, so nothing in
    // them may load, refresh, or run (audit F-b65f9e8904): active and
    // resource-loading elements go entirely (meta refresh, link/style
    // external refs, media sources), and attributes are allowlisted --
    // src/srcset/poster/style/on*/xlink:href/formaction etc. never
    // survive. Anchor hrefs keep only http(s)/fragment targets.
    var kill = clone.querySelectorAll(
      "script, iframe, frame, frameset, object, embed, applet, form, " +
      "noscript, template, base, link, meta, style, title, audio, video, " +
      "source, track, img, picture, input, button, select, textarea, " +
      "keygen, portal, fencedframe"
    );
    for (var i = 0; i < kill.length; i++) kill[i].remove();
    var keepAttrs = {
      "class": 1, "id": 1, "lang": 1, "dir": 1, "title": 1, "alt": 1,
      "colspan": 1, "rowspan": 1, "scope": 1, "datetime": 1,
      "width": 1, "height": 1, "role": 1, "aria-label": 1
    };
    var all = [clone].concat(
      Array.prototype.slice.call(clone.querySelectorAll("*")));
    for (var j = 0; j < all.length; j++) {
      var el = all[j];
      var attrs = Array.prototype.slice.call(el.attributes || []);
      for (var k = 0; k < attrs.length; k++) {
        var attr = attrs[k];
        var low = attr.name.toLowerCase();
        if (low === "href" && el.tagName === "A") {
          var href = String(attr.value || "").trim();
          if (!/^(https?:|#)/i.test(href)) el.removeAttribute(attr.name);
        } else if (!keepAttrs[low]) {
          el.removeAttribute(attr.name);
        }
      }
    }
    var html = "<!DOCTYPE html>\n" + clone.outerHTML;
    return JSON.stringify({
      title: document.title || "",
      url: location.href,
      text: document.body ? document.body.innerText.slice(0, 120000) : "",
      html: html.slice(0, 300000),
      htmlTruncated: html.length > 300000
    });
  }

  // Identity self-test probe. Identity Shield runs in the page's
  // MAIN world, so read through wrappedJSObject (the page's own objects)
  // where available; a plain content-script read would see unspoofed
  // prototypes and report false failures.
  function fingerprintProbe() {
    var W = window.wrappedJSObject || window;
    var nav = W.navigator || navigator;
    var doc = W.document || document;
    function safe(f, fallback) {
      try {
        var v = f();
        return v === undefined || v === null ? fallback : String(v);
      } catch (e) {
        return fallback;
      }
    }
    function hash(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
        h ^= s.charCodeAt(i);
        h = Math.imul(h, 0x01000193) >>> 0;
      }
      return ("0000000" + h.toString(16)).slice(-8);
    }
    function canvasHash() {
      var c = doc.createElement("canvas");
      c.width = 240;
      c.height = 60;
      var ctx = c.getContext("2d");
      ctx.textBaseline = "top";
      ctx.font = "16px Arial";
      ctx.fillStyle = "#f60";
      ctx.fillRect(10, 10, 80, 24);
      ctx.fillStyle = "#069";
      ctx.fillText("Oxide fingerprint", 12, 14);
      ctx.fillStyle = "rgba(102,204,0,0.7)";
      ctx.fillText("Oxide fingerprint", 14, 16);
      return hash(c.toDataURL());
    }
    var glVendor = "";
    var glRenderer = "";
    try {
      var glCanvas = doc.createElement("canvas");
      var gl = glCanvas.getContext("webgl") ||
        glCanvas.getContext("experimental-webgl");
      if (gl) {
        glVendor = String(gl.getParameter(37445) || "");
        glRenderer = String(gl.getParameter(37446) || "");
      }
    } catch (e) {}
    var fonts = safe(function () {
      if (!doc.fonts || !doc.fonts.check) return "";
      var probes = ["Comic Sans MS", "Papyrus", "Impact"];
      var visible = probes.filter(function (f) {
        return doc.fonts.check("16px '" + f + "'");
      });
      return visible.length === 0
        ? "hidden (non-standard fonts unavailable)"
        : "visible: " + visible.join(", ");
    }, "");
    var result = {
      canvasHash: safe(canvasHash, ""),
      canvasHashRepeat: safe(canvasHash, ""),
      webglVendor: glVendor,
      webglRenderer: glRenderer,
      hardwareConcurrency: safe(function () { return nav.hardwareConcurrency; }, ""),
      deviceMemory: safe(function () { return nav.deviceMemory; }, ""),
      fonts: fonts,
      timezone: safe(function () {
        return new W.Intl.DateTimeFormat().resolvedOptions().timeZone;
      }, ""),
      userAgent: safe(function () { return nav.userAgent; }, ""),
      screen: safe(function () {
        return W.screen.width + "×" + W.screen.height +
          " @" + (W.devicePixelRatio || 1) + "x";
      }, ""),
      languages: safe(function () {
        return (nav.languages || [nav.language]).join(", ");
      }, ""),
      touchPoints: safe(function () { return nav.maxTouchPoints; }, ""),
      audioSampleRate: safe(function () {
        var AC = W.AudioContext || W.webkitAudioContext;
        if (!AC) return "";
        var ac = new AC();
        var rate = ac.sampleRate;
        if (ac.close) ac.close();
        return rate + " Hz";
      }, ""),
      doNotTrack: safe(function () { return nav.doNotTrack; }, ""),
      platform: safe(function () { return nav.platform; }, ""),
      vendor: safe(function () { return nav.vendor; }, ""),
      plugins: safe(function () { return nav.plugins ? nav.plugins.length : ""; }, ""),
      colorDepth: safe(function () { return W.screen.colorDepth; }, ""),
      intlLocale: safe(function () {
        return new W.Intl.DateTimeFormat().resolvedOptions().locale;
      }, ""),
      extensionResources: safe(function () {
        if (!W.performance || !W.performance.getEntriesByType) return "";
        return W.performance.getEntriesByType("resource").filter(function (e) {
          return /^(moz-extension|chrome-extension):/i.test(e.name || "");
        }).length;
      }, ""),
      voices: safe(function () {
        return W.speechSynthesis ? W.speechSynthesis.getVoices().length : "";
      }, ""),
      battery: "",
      mediaDevices: ""
    };
    // Battery and device lists answer asynchronously. The self-test runs
    // from Settings, so this page is hidden/inactive then: Gecko throttles
    // timers in inactive documents and those promises may never settle,
    // which used to hang the probe past the app's timeout on every site
    // ("probe could not run"). Only wait when the page is visible, and
    // then only briefly; hidden pages answer synchronously with the
    // values already gathered (battery/mediaDevices stay empty = info).
    if (document.hidden) return Promise.resolve(JSON.stringify(result));
    var waits = [];
    try {
      if (nav.getBattery) {
        waits.push(nav.getBattery().then(function (b) {
          result.battery = Math.round(b.level * 100) + "%" +
            (b.charging ? ", charging" : ", not charging");
        }, function () {}));
      }
    } catch (e) {}
    try {
      if (nav.mediaDevices && nav.mediaDevices.enumerateDevices) {
        waits.push(nav.mediaDevices.enumerateDevices().then(function (list) {
          result.mediaDevices = list.map(function (d) {
            return d.kind + (d.label ? " (" + d.label + ")" : "");
          }).join(", ");
        }, function () {}));
      }
    } catch (e) {}
    return Promise.race([
      Promise.all(waits),
      new Promise(function (resolve) { setTimeout(resolve, 400); })
    ]).then(function () { return JSON.stringify(result); });
  }

  // Element zapper (Boosts): the app asks with zapStart, the user taps an
  // element on the page, confirms Hide in the in-page bar, and the app
  // polls zapPoll for the chosen selector. Standard tabs only (this whole
  // script is off in private browsing), so a private host is never stored.
  // The selector is built here from tag/id/stable classes/nth-of-type; the
  // app re-validates it before storing (site_boosts.dart).
  var zap = null; // {state, selector, target, bar, box}
  function zapEscapeIdent(s) {
    return String(s).replace(/[^a-zA-Z0-9_-]/g, function (c) {
      return "\\" + c;
    });
  }
  function zapStableClass(c) {
    // Skip generated/hash-looking classes that change between visits.
    if (!/^[a-zA-Z][a-zA-Z0-9_-]{1,40}$/.test(c)) return false;
    if (/[0-9]{4,}/.test(c)) return false;
    if (/^(css|sc|jsx|emotion|styled)-/i.test(c)) return false;
    return true;
  }
  function zapSelectorFor(el) {
    if (!el || el === document.body || el === document.documentElement) return "";
    if (el.id && /^[a-zA-Z][a-zA-Z0-9_-]{0,60}$/.test(el.id)) {
      return "#" + zapEscapeIdent(el.id);
    }
    var parts = [];
    var node = el;
    while (node && node.nodeType === 1 && parts.length < 5) {
      var part = node.tagName.toLowerCase();
      var classes = [];
      if (typeof node.className === "string") {
        node.className.split(/\s+/).forEach(function (c) {
          if (c && zapStableClass(c) && classes.length < 2) classes.push(c);
        });
      }
      if (classes.length) {
        part += "." + classes.map(zapEscapeIdent).join(".");
      } else if (node.parentElement) {
        var siblings = Array.prototype.filter.call(
          node.parentElement.children,
          function (s) { return s.tagName === node.tagName; }
        );
        if (siblings.length > 1) {
          part += ":nth-of-type(" + (siblings.indexOf(node) + 1) + ")";
        }
      }
      parts.unshift(part);
      if (node.id && /^[a-zA-Z][a-zA-Z0-9_-]{0,60}$/.test(node.id)) {
        parts[0] = "#" + zapEscapeIdent(node.id);
        break;
      }
      node = node.parentElement;
      if (node === document.body) { parts.unshift("body"); break; }
    }
    var selector = parts.join(" > ");
    try {
      // Prefer a selector that matches just this element; if it matches
      // more, the app still stores it (hiding twins is usually the point
      // for repeated banners), but never store one matching the whole page.
      if (document.querySelectorAll(selector).length > 50) return "";
    } catch (e) { return ""; }
    return selector;
  }
  function zapCleanup() {
    if (!zap) return;
    document.removeEventListener("click", zapOnClick, true);
    document.removeEventListener("touchmove", zapOnMove, true);
    document.removeEventListener("mousemove", zapOnMove, true);
    if (zap.bar && zap.bar.parentNode) zap.bar.remove();
    if (zap.box && zap.box.parentNode) zap.box.remove();
  }
  function zapHighlight(el) {
    if (!zap || !el) return;
    var r = el.getBoundingClientRect();
    zap.box.style.display = "block";
    zap.box.style.left = r.left + "px";
    zap.box.style.top = r.top + "px";
    zap.box.style.width = r.width + "px";
    zap.box.style.height = r.height + "px";
  }
  function zapPick(el) {
    if (!zap || !el || el === zap.bar || zap.bar.contains(el)) return;
    zap.target = el;
    zapHighlight(el);
    zap.label.textContent = "Hide this element on this site?";
    zap.hideBtn.style.display = "";
  }
  function zapOnClick(ev) {
    if (!zap) return;
    if (zap.bar.contains(ev.target)) return; // bar buttons handle themselves
    ev.preventDefault();
    ev.stopPropagation();
    zapPick(ev.target);
  }
  function zapOnMove(ev) {
    if (!zap || zap.target) return;
    var t = ev.touches && ev.touches[0];
    var el = t ? document.elementFromPoint(t.clientX, t.clientY) : ev.target;
    if (el && !zap.bar.contains(el)) zapHighlight(el);
  }
  function zapStart() {
    zapCleanup();
    zap = { state: "pending", selector: "", target: null };
    var box = document.createElement("div");
    box.setAttribute("style",
      "position:fixed;z-index:2147483646;pointer-events:none;display:none;" +
      "border:2px solid #F05A24;background:rgba(240,90,36,0.18);border-radius:4px");
    var bar = document.createElement("div");
    bar.setAttribute("style",
      "position:fixed;left:12px;right:12px;bottom:16px;z-index:2147483647;" +
      "background:#141414;color:#F5F0EB;border:1px solid #333;border-radius:14px;" +
      "padding:12px 14px;font:14px system-ui,sans-serif;display:flex;gap:10px;" +
      "align-items:center;box-shadow:0 8px 28px rgba(0,0,0,0.55)");
    var label = document.createElement("span");
    label.textContent = "Tap an element to hide it on this site.";
    label.setAttribute("style", "flex:1");
    var hideBtn = document.createElement("button");
    hideBtn.textContent = "Hide";
    hideBtn.setAttribute("style",
      "display:none;background:#F05A24;color:#fff;border:0;border-radius:10px;" +
      "padding:9px 16px;font:600 14px system-ui,sans-serif");
    var cancelBtn = document.createElement("button");
    cancelBtn.textContent = "Cancel";
    cancelBtn.setAttribute("style",
      "background:#262626;color:#F5F0EB;border:0;border-radius:10px;" +
      "padding:9px 14px;font:14px system-ui,sans-serif");
    hideBtn.addEventListener("click", function () {
      if (!zap || !zap.target) return;
      var selector = zapSelectorFor(zap.target);
      zap.state = selector ? "done" : "cancelled";
      zap.selector = selector;
      if (selector) {
        try { zap.target.style.setProperty("display", "none", "important"); } catch (e) {}
      }
      zapCleanup();
    });
    cancelBtn.addEventListener("click", function () {
      if (!zap) return;
      zap.state = "cancelled";
      zap.selector = "";
      zapCleanup();
    });
    bar.appendChild(label);
    bar.appendChild(hideBtn);
    bar.appendChild(cancelBtn);
    (document.body || document.documentElement).appendChild(box);
    (document.body || document.documentElement).appendChild(bar);
    zap.bar = bar;
    zap.box = box;
    zap.label = label;
    zap.hideBtn = hideBtn;
    document.addEventListener("click", zapOnClick, true);
    document.addEventListener("touchmove", zapOnMove, true);
    document.addEventListener("mousemove", zapOnMove, true);
    return "started";
  }
  // Darken page (Boosts): force-dark this document live, no reload.
  // Same invert rules the document-start boost script uses, in their own
  // style element so toggling off removes exactly what toggling on added.
  // When the boost script already darkened this page at load, its style
  // carries the same rules: on is then a no-op (a second invert would
  // flip the page back to light) and off strips the rules out of it.
  var DARK_CSS =
    "html{filter:invert(1) hue-rotate(180deg) !important;background:#fff !important}" +
    "img,picture,video,canvas,iframe{filter:invert(1) hue-rotate(180deg) !important}";
  function darkenOn() {
    var boost = document.getElementById("oxide-boost");
    if (boost && boost.textContent.indexOf("invert(1)") >= 0) return "on";
    if (!document.getElementById("oxide-darken-live")) {
      var style = document.createElement("style");
      style.id = "oxide-darken-live";
      style.textContent = DARK_CSS;
      (document.head || document.documentElement).appendChild(style);
    }
    return "on";
  }
  function darkenOff() {
    var live = document.getElementById("oxide-darken-live");
    if (live) live.remove();
    var boost = document.getElementById("oxide-boost");
    if (boost && boost.textContent.indexOf(DARK_CSS) >= 0) {
      boost.textContent = boost.textContent.split(DARK_CSS).join("");
    }
    return "off";
  }
  function zapPoll() {
    if (!zap) return JSON.stringify({ state: "idle", selector: "" });
    var out = JSON.stringify({ state: zap.state, selector: zap.selector || "" });
    if (zap.state !== "pending") zap = null;
    return out;
  }
  function zapCancel() {
    if (zap && zap.state === "pending") {
      zapCleanup();
      zap = null;
    }
    return "cancelled";
  }

  function runAction(id, name, arg) {
    var value = null;
    try {
      if (name === "readText") value = document.body ? document.body.innerText.slice(0, 200000) : "";
      else if (name === "scrollTop") { window.scrollTo(0, 0); value = "ok"; }
      else if (name === "scrollBottom") { window.scrollTo(0, document.body ? document.body.scrollHeight : 0); value = "ok"; }
      else if (name === "pageMetrics") value = pageMetrics();
      else if (name === "scrollToY") {
        var y = Math.max(0, Math.min(1000000, Math.round(Number(arg) || 0)));
        window.scrollTo(0, y);
        value = String(Math.round(window.scrollY || 0));
      }
      else if (name === "pageArchive") value = pageArchive();
      else if (name === "fingerprintProbe") {
        // A synchronous throw inside the probe must still answer with a
        // minimal result, never ok:false (which the app can only show as
        // "probe could not run").
        Promise.resolve().then(fingerprintProbe).then(function (v) {
          post({ type: "actionResult", id: id, ok: true, value: v });
        }, function () {
          var fallback = "{}";
          try {
            fallback = JSON.stringify({
              userAgent: String(navigator.userAgent || ""),
              languages: (navigator.languages || [navigator.language]).join(", "),
              platform: String(navigator.platform || ""),
              hardwareConcurrency: String(navigator.hardwareConcurrency || "")
            });
          } catch (e) {}
          post({ type: "actionResult", id: id, ok: true, value: fallback });
        });
        return;
      }
      else if (name === "zapStart") value = zapStart();
      else if (name === "darkenOn") value = darkenOn();
      else if (name === "darkenOff") value = darkenOff();
      else if (name === "zapPoll") value = zapPoll();
      else if (name === "zapCancel") value = zapCancel();
    } catch (e) {
      value = null;
    }
    post({ type: "actionResult", id: id, ok: value !== null, value: value === null ? "" : value });
  }

  // Background audio (15.9). Tracks the video that plays on this page and
  // reports it to the app, so leaving Oxide (Home/lock/switch) can continue
  // it as audio with notification controls. No picture-in-picture. This port
  // exists only on standard tabs, so private and onion tabs never report video.
  var video = null;
  function reportVideo(playing) {
    post({ type: "video", playing: playing });
  }

  function playVideo() {
    if (!video) return;
    var p = video.play();
    if (p && p.catch) p.catch(function () {});
  }

  // Next/previous from Oxide's media notification when the site did not
  // expose Web Media Session track handlers. YouTube only: use the
  // player's own next/previous buttons, never a guessed page link.
  function isYouTubeHost() {
    var h = String(window.location.hostname || "").toLowerCase();
    return h === "youtube.com" || h.endsWith(".youtube.com") ||
      h === "youtube-nocookie.com" || h.endsWith(".youtube-nocookie.com") ||
      h === "youtu.be";
  }
  function clickPlayerButton(selectors) {
    for (var i = 0; i < selectors.length; i++) {
      var el = document.querySelector(selectors[i]);
      if (!el || el.disabled) continue;
      if (el.getAttribute && el.getAttribute("aria-disabled") === "true") continue;
      try { el.click(); return true; } catch (e) {}
    }
    return false;
  }
  function nextVideo() {
    if (!isYouTubeHost()) return;
    clickPlayerButton([
      ".ytp-next-button",
      "ytm-media-controls .next-button",
      "[aria-label='Next video']",
      "[aria-label='Next']"
    ]);
  }
  function previousVideo() {
    if (!isYouTubeHost()) return;
    if (clickPlayerButton([
      ".ytp-prev-button",
      "ytm-media-controls .previous-button",
      "[aria-label='Previous video']",
      "[aria-label='Previous']"
    ])) return;
    // No playlist previous button: restart when well into the video,
    // otherwise go back to the previous video in history.
    if (video && video.currentTime > 3) {
      try { video.currentTime = 0; playVideo(); } catch (e) {}
    } else {
      try { window.history.back(); } catch (e) {}
    }
  }

  // Background Play: YouTube and friends pause themselves when
  // document.hidden flips true on Home/lock, before any foreground service
  // can help. While a standard tab's video is playing and the setting is on,
  // the page keeps seeing a visible document: hidden/visibilityState are
  // pinned through wrappedJSObject (page world, no injected <script>, so CSP
  // cannot block it) and visibilitychange is swallowed in the capture phase.
  // Armed on play, disarmed when the setting turns off, or a while after
  // the video ends with no next track (see the ended handler: disarming
  // the instant a track ends let the site see document.hidden during the
  // autoplay gap and pause/refuse the next track, which also took the
  // media notification down with it). This script never runs in
  // private/Tor tabs (incognito: not_allowed).
  var bgPlayEnabled = true;
  var bgShimArmed = false;
  var bgShimDisarmTimer = null;
  function cancelBgShimDisarm() {
    if (bgShimDisarmTimer !== null) {
      clearTimeout(bgShimDisarmTimer);
      bgShimDisarmTimer = null;
    }
  }
  function scheduleBgShimDisarm() {
    cancelBgShimDisarm();
    // Matches the native between-tracks retention window: long enough for
    // an autoplay countdown + load on a slow connection, bounded so a
    // finished playlist does not pin the page visible forever.
    bgShimDisarmTimer = setTimeout(function () {
      bgShimDisarmTimer = null;
      if (!video || video.paused || video.ended) disarmBgShim();
    }, 90000);
  }
  function armBgShim() {
    if (bgShimArmed || !bgPlayEnabled) return;
    bgShimArmed = true;
    try {
      var W = window.wrappedJSObject || window;
      var doc = W.document || document;
      var define = (W.Object && W.Object.defineProperty) || Object.defineProperty;
      var hiddenGetter = function () { return false; };
      var stateGetter = function () { return "visible"; };
      try {
        if (typeof exportFunction === "function") {
          hiddenGetter = exportFunction(hiddenGetter, W);
          stateGetter = exportFunction(stateGetter, W);
        }
      } catch (e) {}
      define(doc, "hidden", { configurable: true, get: hiddenGetter });
      define(doc, "visibilityState", { configurable: true, get: stateGetter });
    } catch (e) {}
  }
  function disarmBgShim() {
    if (!bgShimArmed) return;
    bgShimArmed = false;
    try {
      var W = window.wrappedJSObject || window;
      var doc = W.document || document;
      delete doc.hidden;
      delete doc.visibilityState;
    } catch (e) {}
  }
  window.addEventListener("visibilitychange", function (ev) {
    if (bgShimArmed && bgPlayEnabled && video && !video.ended) {
      ev.stopPropagation();
      if (ev.stopImmediatePropagation) ev.stopImmediatePropagation();
    }
  }, true);

  function videoPlaying(ev) {
    var v = ev.target;
    if (!v || v.tagName !== "VIDEO") return;
    video = v;
    cancelBgShimDisarm();
    armBgShim();
    reportVideo(true);
  }
  document.addEventListener("play", videoPlaying, true);
  // "playing" fires when frames actually flow after buffering — the
  // autoplay-next track may buffer between play and playing, and a pause
  // report from the old element in between must not be the last word.
  // Reporting true again is idempotent on the native side.
  document.addEventListener("playing", videoPlaying, true);

  function videoStopped(ev) {
    var v = ev.target;
    if (!v || v.tagName !== "VIDEO" || v !== video) return;
    reportVideo(!v.paused && !v.ended);
  }
  document.addEventListener("pause", videoStopped, true);
  document.addEventListener("ended", function (ev) {
    videoStopped(ev);
    // Do NOT disarm the visibility shim yet: if the site autoplays the
    // next track in this document, it must keep seeing a visible page
    // through the gap or it pauses the new track before it starts (and
    // the background-audio notification dies with it). The next play
    // cancels this timer; if no next track comes, it disarms then.
    if (ev.target === video && bgPlayEnabled) scheduleBgShimDisarm();
  }, true);

  function handleMessage(msg) {
    if (msg && msg.type === "fill") {
      // the credential's expected origin must be this document's
      // origin. Refuse (and say so, so UI feedback stays truthful) on any
      // mismatch or missing origin — never fill on trust.
      if (typeof msg.origin !== "string" || msg.origin !== window.location.origin) {
        post({ type: "fillResult", ok: false, origin: location.origin, id: msg.id });
        return;
      }
      var ok = false;
      try { ok = fill(String(msg.user || ""), String(msg.pass || "")); } catch (e) { ok = false; }
      // Additive report so the app can make its "Filled login" feedback truthful.
      post({ type: "fillResult", ok: ok, origin: location.origin, id: msg.id });
    }
    if (msg && msg.type === "fillProfile") {
      if (typeof msg.origin !== "string" || msg.origin !== window.location.origin) {
        post({ type: "fillResult", ok: false, origin: location.origin, id: msg.id });
        return;
      }
      var ok2 = false;
      try { ok2 = fillProfile(msg.fields || {}); } catch (e) { ok2 = false; }
      post({ type: "fillResult", ok: ok2, origin: location.origin, id: msg.id });
    }
    if (msg && msg.type === "action") runAction(msg.id, String(msg.name || ""), msg.arg);
    if (msg && msg.type === "video") {
      // Transport commands are origin-bound like fill commands: a stale
      // command for another site must never act on this page.
      if (typeof msg.origin === "string" && msg.origin &&
          msg.origin !== window.location.origin) return;
      if (msg.cmd === "play") playVideo();
      if (msg.cmd === "pause" && video) video.pause();
      if (msg.cmd === "seek" && video) {
        // Fallback when Gecko's media session is gone (it deactivates
        // at end-of-track, so seek-back from 100% was a no-op).
        try {
          var target = Math.max(0, Number(msg.positionMs) || 0) / 1000;
          if (isFinite(video.duration) && video.duration > 1) {
            target = Math.min(target, video.duration - 0.5);
          }
          var wasEnded = video.ended;
          video.currentTime = target;
          if (wasEnded) playVideo();
        } catch (e) {}
      }
      if (msg.cmd === "next") nextVideo();
      if (msg.cmd === "previous") previousVideo();
    }
    if (msg && msg.type === "backgroundPlay") {
      if (typeof msg.origin === "string" && msg.origin &&
          msg.origin !== window.location.origin) return;
      bgPlayEnabled = msg.on === true;
      if (bgPlayEnabled) {
        if (video && !video.paused && !video.ended) armBgShim();
      } else {
        cancelBgShimDisarm();
        disarmBgShim();
      }
    }
  }

  // One capture path for form submits and JS-driven (SPA) sign-ins.
  // [scope] is the form, or the document for a formless login (the caller
  // guarantees a single eligible password field then). Same guards either
  // way: visible field, typed by the user or filled by Oxide, value not
  // script-swapped after typing, same-origin form action.
  var lastCaptureKey = "";
  var lastCaptureAt = 0;
  function captureFrom(scope, form) {
    try {
      if (form && !sameOriginForm(form)) return;
      var inputs = scope.querySelectorAll("input");
      var candidates = [];
      for (var i = 0; i < inputs.length; i++) {
        var el = inputs[i];
        if ((el.getAttribute("type") || "").toLowerCase() === "password" &&
            el.value && shown(el) &&
            autocompleteOf(el) !== "one-time-code") {
          candidates.push(el);
        }
      }
      if (!candidates.length) return;
      // Sign-up / change-password forms: save the NEW password, not the
      // current one. A confirm field that disagrees means a typo: save
      // nothing rather than a password the site is about to reject.
      var pw = null;
      var news = candidates.filter(function (c) {
        return autocompleteOf(c) === "new-password";
      });
      if (news.length) {
        pw = news[0];
        for (var n = 1; n < news.length; n++) {
          if (news[n].value !== pw.value) return;
        }
      } else {
        pw = candidates[0];
      }
      var pwTouched = (edited && edited.has(pw)) ||
        (filledByOxide && filledByOxide.has(pw));
      if (!pwTouched) return;
      if (trustedValues && trustedValues.has(pw) &&
          trustedValues.get(pw) !== pw.value) return;
      var user = usernameIn(scope, pw);
      var username = user && user.value ? user.value : lastUsername;
      if (user && user.value && trustedValues && trustedValues.has(user) &&
          trustedValues.get(user) !== user.value) return;
      // Click + submit (or Enter + submit) for one sign-in is one prompt.
      var key = location.origin + "\n" + username + "\n" + pw.value;
      var now = Date.now();
      if (key === lastCaptureKey && now - lastCaptureAt < 10000) return;
      lastCaptureKey = key;
      lastCaptureAt = now;
      setTimeout(function () {
        if (lastCaptureKey === key) lastCaptureKey = "";
      }, 10000);
      post({
        type: "submit",
        json: JSON.stringify({
          u: username,
          p: pw.value,
          origin: location.origin,
          actionOrigin: form
            ? (formActionOrigin(form) || location.origin)
            : location.origin
        })
      });
    } catch (e) {
      // Never break the page's own sign-in.
    }
  }

  document.addEventListener("submit", function (ev) {
    if (!ev.isTrusted) return; // script-dispatched submit: never capture
    var form = ev.target;
    if (!form || !form.querySelectorAll || !form.isConnected) return;
    captureFrom(form, form);
  }, true);

  // SPA sign-ins often have no form submit at all: a button click handler
  // sends the credentials with fetch. Capture on a trusted click of a
  // sign-in-like button, or Enter in a formless login. A real submit
  // button is left to the submit event above, so a form the browser
  // rejects (missing required field) does not prompt.
  var SIGN_IN_TEXT = /sign\s*in|log\s*in|login|continue|next|submit|create account|sign\s*up|register|change password|update password|save password/i;
  document.addEventListener("click", function (ev) {
    if (!ev.isTrusted || !ev.target || !ev.target.closest) return;
    var btn = ev.target.closest(
      "button, input[type=submit], input[type=button], [role=button]");
    if (!btn) return;
    var type = (btn.getAttribute("type") || "").toLowerCase();
    if (btn.form && type === "submit") return; // submit event handles it
    var label = (btn.innerText || btn.value ||
      btn.getAttribute("aria-label") || "").trim();
    if (!SIGN_IN_TEXT.test(label)) return;
    if (btn.form) {
      captureFrom(btn.form, btn.form);
    } else {
      // Formless: only when one eligible password field exists, so the
      // credential being saved is unambiguous.
      var pws = document.querySelectorAll("input[type=password]");
      var eligible = 0;
      for (var i = 0; i < pws.length; i++) {
        if (pws[i].value && shown(pws[i]) &&
            autocompleteOf(pws[i]) !== "one-time-code") eligible++;
      }
      if (eligible === 1) captureFrom(document, null);
    }
  }, true);

  document.addEventListener("keydown", function (ev) {
    if (!ev.isTrusted || ev.key !== "Enter") return;
    var el = ev.target;
    if (!el || el.tagName !== "INPUT" || el.form) return;
    var type = (el.getAttribute("type") || "text").toLowerCase();
    if (type !== "password" && type !== "text" && type !== "email") return;
    captureFrom(document, null);
  }, true);
  connect();
})();
