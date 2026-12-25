// Oxide Media Sniffer (built-in extension). UC-style local video sniffing:
// it only *observes* requests a standard tab already made (webRequest, never
// blocking, never rewriting) and reports direct media files and streaming
// manifests to the app over the native port. On request from the app (the
// user opened "Download media") it also scans the page DOM in every frame
// for <video>/<audio> sources, OpenGraph/Twitter stream meta tags and
// JSON-LD contentUrl — that is what catches embedded players and sites
// whose media never showed a recognisable extension. Nothing is fetched,
// decrypted, or sent anywhere else; the app keeps the list in memory only.
//
// Deliberate exclusions (no bypasses):
// - Private and Tor tabs: the manifest is incognito:"not_allowed", the app
//   also restricts the built-in from private browsing, and incognito
//   requests are dropped here as a third belt.
// - Onion services (media or page host ending in .onion).
// - YouTube / googlevideo: no YouTube download bypass.
// - DRM: manifests and segments are only *flagged* (kind "stream"); the app
//   does not download HLS/DASH, merge segments, or touch licence URLs, and
//   known DRM licence endpoints are never reported. blob:/MSE playback is
//   flagged as format "mse" so the sheet can say honestly that the video
//   streams in chunks and there is no single file.
(function () {
  "use strict";

  var DIRECT = {
    mp4: "video", webm: "video", mov: "video", m4v: "video",
    ogv: "video", mkv: "video", "3gp": "video", "3gpp": "video",
    mpg: "video", mpeg: "video",
    mp3: "audio", m4a: "audio", m4b: "audio", ogg: "audio",
    oga: "audio", opus: "audio", wav: "audio", flac: "audio",
    aac: "audio",
  };
  var MANIFEST = { m3u8: "hls", mpd: "dash" };
  // Streaming segments: never downloads, but sighting one proves the page
  // streams, so the sheet can say so instead of "nothing found".
  var SEGMENT = {
    ts: "segment", m4s: "segment", cmfv: "segment", cmfa: "segment",
    cmft: "segment", m4f: "segment",
  };
  var CONTENT_TYPES = {
    "video/mp4": ["video", "mp4"],
    "video/webm": ["video", "webm"],
    "video/ogg": ["video", "ogg"],
    "video/quicktime": ["video", "mov"],
    "video/x-m4v": ["video", "m4v"],
    "video/3gpp": ["video", "3gp"],
    "video/x-matroska": ["video", "mkv"],
    "video/mpeg": ["video", "mpg"],
    "audio/mpeg": ["audio", "mp3"],
    "audio/mp3": ["audio", "mp3"],
    "audio/mp4": ["audio", "m4a"],
    "audio/x-m4a": ["audio", "m4a"],
    "audio/m4a": ["audio", "m4a"],
    "audio/ogg": ["audio", "ogg"],
    "audio/opus": ["audio", "opus"],
    "audio/wav": ["audio", "wav"],
    "audio/x-wav": ["audio", "wav"],
    "audio/wave": ["audio", "wav"],
    "audio/flac": ["audio", "flac"],
    "audio/x-flac": ["audio", "flac"],
    "audio/aac": ["audio", "aac"],
    "audio/x-aac": ["audio", "aac"],
    "application/vnd.apple.mpegurl": ["stream", "hls"],
    "application/x-mpegurl": ["stream", "hls"],
    "audio/x-mpegurl": ["stream", "hls"],
    "audio/mpegurl": ["stream", "hls"],
    "application/mpegurl": ["stream", "hls"],
    "video/vnd.apple.mpegurl": ["stream", "hls"],
    "application/dash+xml": ["stream", "dash"],
    "video/mp2t": ["stream", "segment"],
    "video/iso.segment": ["stream", "segment"],
  };
  // Hosts whose media is never reported (suffix match on the host).
  var EXCLUDED_HOSTS = [
    "youtube.com", "youtube-nocookie.com", "youtu.be", "googlevideo.com",
    "ytimg.com",
  ];
  var DRM_HINT = /(widevine|playready|fairplay|license|licence|drm)/i;
  var MEDIA_EXT_RE =
    /\.(mp4|webm|mov|m4v|ogv|mkv|3gp|3gpp|mpg|mpeg|mp3|m4a|m4b|ogg|oga|opus|wav|flac|aac|m3u8|mpd)(?:[?#&;\/]|$)/i;

  // Pure: lower-case host of an http(s) URL, or "" for anything else.
  function hostOf(url) {
    var m = /^https?:\/\/([^/?#]+)/i.exec(String(url || ""));
    if (!m) return "";
    var authority = m[1];
    var at = authority.lastIndexOf("@");
    if (at >= 0) authority = authority.slice(at + 1);
    if (authority.charAt(0) === "[") {
      var close = authority.indexOf("]");
      return close > 0 ? authority.slice(1, close).toLowerCase() : "";
    }
    return authority.split(":")[0].toLowerCase().replace(/\.$/, "");
  }

  function hostExcluded(host) {
    if (!host) return true;
    if (host === "onion" || host.slice(-6) === ".onion") return true;
    for (var i = 0; i < EXCLUDED_HOSTS.length; i++) {
      var suffix = EXCLUDED_HOSTS[i];
      if (host === suffix || host.slice(-(suffix.length + 1)) === "." + suffix) return true;
    }
    return false;
  }

  // Pure: the path extension (lower case, no dot), ignoring query/fragment
  // and any ";params" a CDN glued onto the last segment.
  function extensionOf(url) {
    var path = String(url || "").split(/[?#]/)[0].split(";")[0];
    var slash = path.lastIndexOf("/");
    var dot = path.lastIndexOf(".");
    if (dot <= slash || dot === path.length - 1) return "";
    return path.slice(dot + 1).toLowerCase();
  }

  // Pure: media hinted by query parameters CDNs use instead of an
  // extension (?mime=video/mp4, ?format=m3u8, ?filetype=mp3, ?type=hls).
  function queryHint(url) {
    var q = String(url || "").split("#")[0];
    var qi = q.indexOf("?");
    if (qi < 0) return null;
    var params = q.slice(qi + 1).split("&");
    for (var i = 0; i < params.length; i++) {
      var eq = params[i].indexOf("=");
      if (eq < 0) continue;
      var key = params[i].slice(0, eq).toLowerCase();
      if (key !== "mime" && key !== "mimetype" && key !== "format" &&
          key !== "filetype" && key !== "type" && key !== "ext") continue;
      var value = params[i].slice(eq + 1).toLowerCase();
      try { value = decodeURIComponent(value); } catch (e) { /* keep raw */ }
      if (CONTENT_TYPES[value]) {
        return { kind: CONTENT_TYPES[value][0], format: CONTENT_TYPES[value][1] };
      }
      if (DIRECT[value]) return { kind: DIRECT[value], format: value };
      if (MANIFEST[value]) return { kind: "stream", format: MANIFEST[value] };
      if (value === "hls" || value === "dash") return { kind: "stream", format: value };
    }
    return null;
  }

  // Pure: {kind: video|audio|stream, format} for a URL (+ optional
  // Content-Type and webRequest type), or null when it is not sniffable
  // media. A recognised Content-Type wins over the extension (CDNs often
  // hide the extension); then the extension; then a media extension buried
  // in a proxy path/query; then query hints. A request the browser itself
  // made for a media element (type "media") with no other signal is a
  // direct file behind an opaque CDN URL — reported as mp4, the container
  // virtually every such endpoint serves.
  function classify(url, contentType, requestType) {
    var ct = String(contentType || "").split(";")[0].trim().toLowerCase();
    if (CONTENT_TYPES[ct]) {
      return { kind: CONTENT_TYPES[ct][0], format: CONTENT_TYPES[ct][1] };
    }
    var ext = extensionOf(url);
    if (DIRECT[ext]) return { kind: DIRECT[ext], format: ext };
    if (MANIFEST[ext]) return { kind: "stream", format: MANIFEST[ext] };
    if (SEGMENT[ext]) return { kind: "stream", format: SEGMENT[ext] };
    var buried = MEDIA_EXT_RE.exec(String(url || ""));
    if (buried) {
      var bext = buried[1].toLowerCase();
      if (DIRECT[bext]) return { kind: DIRECT[bext], format: bext };
      if (MANIFEST[bext]) return { kind: "stream", format: MANIFEST[bext] };
    }
    var hint = queryHint(url);
    if (hint) return hint;
    // Extension-less manifest endpoints: /hls/…/playlist, /dash/manifest.
    var path = String(url || "").split(/[?#]/)[0].toLowerCase();
    if (/\/(hls|dash|stream|streams|live)\//.test(path) &&
        /(playlist|manifest|master|index|chunklist)/.test(path) &&
        (ct === "" || ct === "application/octet-stream" ||
         ct === "text/plain" || ct === "application/xml" || ct === "text/xml")) {
      return { kind: "stream", format: path.indexOf("/dash/") >= 0 ? "dash" : "hls" };
    }
    if (requestType === "media" &&
        (ct === "" || ct === "application/octet-stream" ||
         ct === "binary/octet-stream" || ct.indexOf("video/") === 0 ||
         ct.indexOf("audio/") === 0)) {
      return ct.indexOf("audio/") === 0
        ? { kind: "audio", format: "mp3" }
        : { kind: "video", format: "mp4" };
    }
    return null;
  }

  // Pure: true when this request must never be reported.
  function excluded(details, pageUrl) {
    if (!details || details.incognito) return true;
    var url = String(details.url || "");
    if (!/^https?:\/\//i.test(url)) return true; // blob:, data:, moz-extension:, …
    if (hostExcluded(hostOf(url))) return true;
    if (pageUrl && hostExcluded(hostOf(pageUrl))) return true;
    // Licence calls are not downloads; only whole files, manifests and
    // segment sightings are reported.
    if (DRM_HINT.test(url.split(/[?#]/)[0])) return true;
    return false;
  }

  // Pure: the top-level page URL for a webRequest details object.
  function pageUrlOf(details) {
    if (!details) return "";
    var ancestors = details.frameAncestors;
    if (ancestors && ancestors.length) {
      var top = ancestors[ancestors.length - 1];
      if (top && typeof top.url === "string" && top.url) return top.url;
    }
    return details.documentUrl || details.originUrl || "";
  }

  function headerValue(headers, name) {
    if (!headers) return "";
    for (var i = 0; i < headers.length; i++) {
      if (String(headers[i].name || "").toLowerCase() === name) {
        return String(headers[i].value || "");
      }
    }
    return "";
  }

  // Pure: total size from response headers. A 206 range reply's
  // Content-Length is only the chunk the player asked for; the real total
  // is in Content-Range ("bytes 0-999/123456").
  function contentLengthOf(headers) {
    var range = headerValue(headers, "content-range");
    var m = /\/(\d+)\s*$/.exec(range);
    if (m) {
      var total = parseInt(m[1], 10);
      if (isFinite(total) && total > 0) return total;
    }
    if (/^bytes\s/i.test(range)) return -1; // partial, total unknown
    var length = parseInt(headerValue(headers, "content-length"), 10);
    return isFinite(length) && length > 0 ? length : -1;
  }

  // Pure: the native-port message for one request, or null to stay silent.
  // [headers] is details.responseHeaders on onHeadersReceived, else null.
  function sniffMessage(details, headers) {
    if (!details || details.type === "main_frame" || details.type === "sub_frame") return null;
    var pageUrl = pageUrlOf(details);
    if (excluded(details, pageUrl)) return null;
    var contentType = headerValue(headers, "content-type");
    var found = classify(details.url, contentType, details.type);
    if (!found) return null;
    return {
      type: "media",
      tabId: typeof details.tabId === "number" ? details.tabId : -1,
      url: String(details.url),
      pageUrl: pageUrl,
      kind: found.kind,
      format: found.format,
      contentType: contentType.split(";")[0].trim().toLowerCase(),
      contentLength: headers ? contentLengthOf(headers) : -1,
    };
  }

  // Pure: a redirect target is often the real CDN media URL behind a
  // tracker/proxy hop; report it like a request of its own.
  function redirectMessage(details) {
    if (!details || !details.redirectUrl) return null;
    var copy = {};
    for (var k in details) copy[k] = details[k];
    copy.url = details.redirectUrl;
    return sniffMessage(copy, null);
  }

  // Pure: a main-frame navigation prunes that tab's earlier finds, so the
  // app never offers media from a page the user already left.
  function navigateMessage(details) {
    if (!details || details.type !== "main_frame" || details.incognito) return null;
    if (!/^https?:\/\//i.test(String(details.url || ""))) return null;
    return {
      type: "navigate",
      tabId: typeof details.tabId === "number" ? details.tabId : -1,
      pageUrl: String(details.url),
    };
  }

  // ---- DOM scan (runs in the page via executeScript, all frames) ----
  // Serialised into the tab, so it must not close over anything here.
  // Returns candidate URLs plus whether playback is blob:/MSE (no file).
  function scanInPage() {
    var urls = [];
    var seen = {};
    var blob = false;
    var hasMedia = false;
    function add(u) {
      if (!u || typeof u !== "string") return;
      u = u.trim();
      if (!u) return;
      if (u.indexOf("blob:") === 0) { blob = true; return; }
      if (!/^https?:\/\//i.test(u)) return;
      if (seen[u] || urls.length >= 60) return;
      seen[u] = true;
      urls.push(u);
    }
    try {
      var media = document.querySelectorAll("video, audio");
      for (var i = 0; i < media.length; i++) {
        hasMedia = true;
        add(media[i].currentSrc);
        add(media[i].src);
        var sources = media[i].querySelectorAll("source");
        for (var j = 0; j < sources.length; j++) add(sources[j].src);
      }
      var metas = document.querySelectorAll(
        'meta[property="og:video"], meta[property="og:video:url"],' +
        'meta[property="og:video:secure_url"], meta[property="og:audio"],' +
        'meta[name="twitter:player:stream"]');
      for (var m = 0; m < metas.length; m++) {
        hasMedia = true;
        add(metas[m].getAttribute("content"));
      }
      var scripts = document.querySelectorAll(
        'script[type="application/ld+json"]');
      for (var s = 0; s < scripts.length && urls.length < 60; s++) {
        var text = scripts[s].textContent || "";
        var re = /"contentUrl"\s*:\s*"([^"]+)"/g;
        var hit;
        while ((hit = re.exec(text)) !== null) {
          hasMedia = true;
          add(hit[1].replace(/\\\//g, "/"));
        }
      }
      var links = document.querySelectorAll(
        'a[href$=".mp4"], a[href$=".webm"], a[href$=".mov"],' +
        'a[href$=".mp3"], a[href$=".m4a"], a[href$=".m3u8"], a[href$=".mpd"]');
      for (var a = 0; a < links.length; a++) add(links[a].href);
    } catch (e) { /* a hostile page must not break the scan */ }
    return {
      pageUrl: String(location.href || ""),
      urls: urls,
      blob: blob,
      hasMedia: hasMedia,
    };
  }

  // Pure: native-port messages for one frame's scan result. [topPageUrl]
  // is the page the user is looking at (the embed frame's own URL is kept
  // out of pageUrl so the app's per-page filter matches embedded players).
  function scanMessages(tabId, topPageUrl, frame) {
    var out = [];
    if (!frame) return out;
    var pageUrl = topPageUrl || frame.pageUrl || "";
    if (hostExcluded(hostOf(pageUrl))) return out;
    var urls = frame.urls || [];
    for (var i = 0; i < urls.length; i++) {
      var details = { url: urls[i], type: "media", tabId: tabId };
      if (excluded(details, pageUrl)) continue;
      var found = classify(urls[i], "", null);
      if (!found) continue;
      out.push({
        type: "media",
        tabId: tabId,
        url: String(urls[i]),
        pageUrl: pageUrl,
        kind: found.kind,
        format: found.format,
        contentType: "",
        contentLength: -1,
      });
    }
    if (frame.blob) {
      out.push({
        type: "media",
        tabId: tabId,
        url: pageUrl,
        pageUrl: pageUrl,
        kind: "stream",
        format: "mse",
        contentType: "",
        contentLength: -1,
        label: "Streamed video on this page",
      });
    }
    return out;
  }

  // Report gate (audit F-77c2130685): dedupe by tab+URL, cap distinct
  // finds per tab, and rate-limit messages per tab, so a page minting
  // media URLs cannot flood the native port. One enriched re-report per
  // URL is allowed (the headers pass adds Content-Type/Length after the
  // before-request pass). A main-frame navigation resets the tab.
  var MAX_REPORTS_PER_TAB = 200;
  var MAX_MESSAGES_PER_WINDOW = 600;
  var REPORT_WINDOW_MS = 10000;
  function createReportGate(nowFn) {
    var now = nowFn || function () { return Date.now(); };
    var tabs = new Map(); // tabId -> {seen: Map url->enriched, windowStart, count}
    return {
      allow: function (message) {
        if (!message) return false;
        if (message.type === "navigate") {
          tabs.delete(message.tabId);
          return true;
        }
        if (message.type !== "media") return true;
        var tabId = typeof message.tabId === "number" ? message.tabId : -1;
        var state = tabs.get(tabId);
        var t = now();
        if (!state) {
          if (tabs.size >= 64) tabs.delete(tabs.keys().next().value);
          state = { seen: new Map(), windowStart: t, count: 0 };
          tabs.set(tabId, state);
        }
        if (t - state.windowStart >= REPORT_WINDOW_MS) {
          state.windowStart = t;
          state.count = 0;
        }
        if (state.count >= MAX_MESSAGES_PER_WINDOW) return false;
        var url = String(message.url || "");
        var enriched = (typeof message.contentLength === "number" &&
                        message.contentLength >= 0) || !!message.contentType;
        if (state.seen.has(url)) {
          if (!enriched || state.seen.get(url)) return false;
          state.seen.set(url, true);
        } else {
          if (state.seen.size >= MAX_REPORTS_PER_TAB) return false;
          state.seen.set(url, enriched);
        }
        state.count++;
        return true;
      },
      reset: function () { tabs.clear(); }
    };
  }

  function start() {
    var port = null;
    var reconnectDelayMs = 1000;
    function connect() {
      try { port = browser.runtime.connectNative("oxide_media_sniffer"); } catch (e) { return; }
      try { port.postMessage({ type: "hello" }); } catch (e) {}
      port.onMessage.addListener(function (msg) {
        reconnectDelayMs = 1000;
        if (msg && msg.type === "scan") scan(msg);
      });
      port.onDisconnect.addListener(function () { port = null; var d = reconnectDelayMs; reconnectDelayMs = Math.min(reconnectDelayMs * 2, 30000); setTimeout(connect, d); });
    }
    var reportGate = createReportGate();
    function send(message) {
      if (!message || !port) return;
      if (!reportGate.allow(message)) return;
      try { port.postMessage(message); } catch (e) {}
    }
    // The user opened "Download media": scan the matching tab's DOM in
    // every frame (embedded players live in sub-frames), report finds,
    // then tell the app the scan is done so it need not wait blindly.
    function scan(msg) {
      var pageUrl = String(msg.pageUrl || "");
      var pageHost = hostOf(pageUrl);
      var done = function () { send({ type: "scanDone", id: msg.id }); };
      if (!pageHost || hostExcluded(pageHost)) { done(); return; }
      browser.tabs.query({}).then(function (tabs) {
        var targets = [];
        for (var i = 0; i < (tabs || []).length; i++) {
          var tab = tabs[i];
          if (tab.incognito) continue;
          if (hostOf(tab.url || "") === pageHost) targets.push(tab);
        }
        if (!targets.length) { done(); return; }
        var pending = targets.length;
        targets.forEach(function (tab) {
          browser.tabs.executeScript(tab.id, {
            code: "(" + scanInPage.toString() + ")()",
            allFrames: true,
          }).then(function (frames) {
            (frames || []).forEach(function (frame) {
              scanMessages(tab.id, pageUrl, frame).forEach(send);
            });
          }).catch(function () { /* frame refused; network finds stand */ })
            .then(function () { if (--pending <= 0) done(); });
        });
      }).catch(done);
    }
    var filter = { urls: ["<all_urls>"] };
    // Before the response: catches media served from cache/redirects by
    // extension. Headers: adds Content-Type/Content-Length and catches
    // extension-less CDN URLs. The app merges both reports by URL.
    browser.webRequest.onBeforeRequest.addListener(function (details) {
      send(navigateMessage(details) || sniffMessage(details, null));
    }, filter);
    browser.webRequest.onHeadersReceived.addListener(function (details) {
      send(sniffMessage(details, details.responseHeaders));
    }, filter, ["responseHeaders"]);
    browser.webRequest.onBeforeRedirect.addListener(function (details) {
      send(redirectMessage(details));
    }, filter);
    connect();
  }

  if (typeof module !== "undefined" && module.exports) {
    // Test hook for tools/media_sniffer_check.js. Not present in the extension.
    module.exports = {
      classify: classify, excluded: excluded, hostOf: hostOf,
      extensionOf: extensionOf, pageUrlOf: pageUrlOf,
      sniffMessage: sniffMessage, navigateMessage: navigateMessage,
      redirectMessage: redirectMessage, contentLengthOf: contentLengthOf,
      scanMessages: scanMessages, scanInPage: scanInPage,
      createReportGate: createReportGate,
    };
  } else {
    start();
  }
})();
