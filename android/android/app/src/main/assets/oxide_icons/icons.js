// Oxide Icons (background). Fetches a page's small icon and sends it to the app as a 32 px PNG.
// Owner decision (engine plan 12.20): fetch only while Tor is off. The app says so through the
// port; until it does, nothing is fetched (fail closed). The extension is off in private
// browsing, so private and onion tabs never send icon requests.
//
// redirects are followed manually (max 3 hops) and every hop is
// re-validated with the same private-host check, so a public icon URL cannot
// bounce the fetch onto loopback/LAN/link-local services. Trailing-dot hosts
// (localhost., foo.localhost.) and .local/.internal/.lan/.onion names are
// rejected. The body is streamed with a hard byte cap, a timeout, and decoded
// dimension caps. The old permanent `requested` set is replaced by an in-flight
// map (pageUrls waiting on one fetch) plus a small LRU result cache, so a
// shared CDN icon reaches every page and a result dropped because Tor turned
// on can be fetched again later. Note: name checks cannot stop DNS rebinding
// (a public name resolving to a private address); that needs resolver-level
// enforcement in the engine.
var port = null;
var allowed = false;
var reconnectDelayMs = 250;
var reconnectTimer = null;

var MAX_ICON_BYTES = 256 * 1024;
var MAX_ICON_DIMENSION = 1024;
var ICON_TIMEOUT_MS = 10000;
var MAX_REDIRECTS = 3;
var RESULT_CACHE_MAX = 128;

var inFlight = new Map(); // iconUrl -> Set of pageUrls waiting
var resultCache = new Map(); // iconUrl -> base64 PNG (LRU, oldest first)

function cachePut(iconUrl, png) {
  resultCache.delete(iconUrl);
  resultCache.set(iconUrl, png);
  while (resultCache.size > RESULT_CACHE_MAX) {
    resultCache.delete(resultCache.keys().next().value);
  }
}

function sendFavicon(pageUrl, png) {
  if (!allowed || !port) return false;
  try {
    port.postMessage({ type: "favicon", pageUrl: pageUrl, png: png });
    return true;
  } catch (e) {
    return false;
  }
}

function connectNative() {
  if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
  var p;
  try {
    p = browser.runtime.connectNative("oxide_icons");
  } catch (e) {
    scheduleReconnect();
    return;
  }
  port = p;
  p.onMessage.addListener(function (msg) {
    reconnectDelayMs = 250;
    if (msg && msg.type === "allowed") allowed = msg.on === true;
  });
  if (p.onDisconnect && p.onDisconnect.addListener) {
    p.onDisconnect.addListener(function () {
      if (port === p) port = null;
      // Fail closed until the app re-states the Tor gate on the new port.
      // The app re-sends "allowed" on every connect (IconsExtension).
      allowed = false;
      scheduleReconnect();
    });
  }
}

function scheduleReconnect() {
  if (reconnectTimer !== null) return;
  var delay = reconnectDelayMs;
  reconnectDelayMs = Math.min(reconnectDelayMs * 2, 5000);
  reconnectTimer = setTimeout(function () {
    reconnectTimer = null;
    connectNative();
  }, delay);
}

if (typeof browser !== "undefined" && browser.runtime && browser.runtime.connectNative) {
  connectNative();
}

// Validates one URL (initial or redirect hop). Returns the URL object or null.
function validatedIconUrl(raw) {
  var u;
  try {
    u = new URL(raw);
  } catch (e) {
    return null;
  }
  if (u.protocol !== "http:" && u.protocol !== "https:") return null;
  if (u.username || u.password) return null;
  if (isPrivateHostName(u.hostname)) return null;
  return u;
}

function fetchIcon(iconUrl) {
  var controller = typeof AbortController !== "undefined" ? new AbortController() : null;
  var timer = controller ? setTimeout(function () { controller.abort(); }, ICON_TIMEOUT_MS) : null;

  function hop(url, redirectsLeft) {
    var u = validatedIconUrl(url);
    if (!u) return Promise.reject(new Error("blocked host"));
    var opts = {
      credentials: "omit",
      referrerPolicy: "no-referrer",
      cache: "force-cache",
      redirect: "manual"
    };
    if (controller) opts.signal = controller.signal;
    return fetch(u.href, opts).then(function (r) {
      if (r.status >= 300 && r.status < 400) {
        var location = r.headers && r.headers.get ? r.headers.get("location") : null;
        if (!location || redirectsLeft <= 0) throw new Error("redirect");
        // Resolve relative redirects, then re-validate the target host.
        return hop(new URL(location, u.href).href, redirectsLeft - 1);
      }
      if (!r.ok) throw new Error("status");
      var type = r.headers && r.headers.get ? (r.headers.get("content-type") || "") : "";
      if (type && type.indexOf("image/") !== 0 &&
          type.indexOf("application/octet-stream") !== 0) {
        throw new Error("type");
      }
      return readCapped(r);
    });
  }

  function readCapped(r) {
    var declared = r.headers && r.headers.get ? Number(r.headers.get("content-length")) : NaN;
    if (isFinite(declared) && declared > MAX_ICON_BYTES) {
      return Promise.reject(new Error("too large"));
    }
    if (!r.body || !r.body.getReader) {
      // No streaming reader: fall back to blob() but still enforce the cap
      // before decoding. (The download itself is then bounded only by the
      // timeout; Gecko provides getReader, so this is a safety net.)
      return r.blob().then(function (blob) {
        if (blob.size > MAX_ICON_BYTES) throw new Error("too large");
        return blob;
      });
    }
    var reader = r.body.getReader();
    var chunks = [];
    var total = 0;
    function pump() {
      return reader.read().then(function (step) {
        if (step.done) {
          return new Blob(chunks, { type: "image/png" });
        }
        total += step.value.byteLength;
        if (total > MAX_ICON_BYTES) {
          try { reader.cancel(); } catch (e) {}
          throw new Error("too large");
        }
        chunks.push(step.value);
        return pump();
      });
    }
    return pump();
  }

  return hop(iconUrl, MAX_REDIRECTS)
    .then(function (blob) { return createImageBitmap(blob); })
    .then(function (bmp) {
      try {
        if (!bmp.width || !bmp.height ||
            bmp.width > MAX_ICON_DIMENSION || bmp.height > MAX_ICON_DIMENSION) {
          throw new Error("dimensions");
        }
        var canvas = document.createElement("canvas");
        canvas.width = 32;
        canvas.height = 32;
        canvas.getContext("2d").drawImage(bmp, 0, 0, 32, 32);
        return canvas.toDataURL("image/png").split(",")[1];
      } finally {
        if (bmp.close) bmp.close();
      }
    })
    .then(function (png) {
      if (timer) clearTimeout(timer);
      return png;
    }, function (e) {
      if (timer) clearTimeout(timer);
      throw e;
    });
}

if (typeof browser !== "undefined" && browser.runtime && browser.runtime.onMessage) {
  browser.runtime.onMessage.addListener(function (msg) {
    if (!msg || !allowed || !port) return;
    if (msg.type === "opensearch") {
      // Address only. The app shows it in Add Custom Search Engine and fetches it only on the user's tap.
      var osHref = String(msg.href || "");
      var osPage = String(msg.pageUrl || "");
      var osUrl = validatedIconUrl(osHref);
      if (osUrl && osUrl.protocol === "https:" && /^https?:\/\//.test(osPage)) {
        try { port.postMessage({ type: "opensearch", pageUrl: osPage, href: osUrl.href }); } catch (e) {}
      }
      return;
    }
    if (msg.type !== "icon") return;
    var iconUrl = String(msg.iconUrl || "");
    var pageUrl = String(msg.pageUrl || "");
    if (!validatedIconUrl(iconUrl)) return;

    var cached = resultCache.get(iconUrl);
    if (cached) {
      cachePut(iconUrl, cached); // refresh LRU position
      sendFavicon(pageUrl, cached);
      return;
    }
    var waiting = inFlight.get(iconUrl);
    if (waiting) {
      waiting.add(pageUrl);
      return;
    }
    waiting = new Set([pageUrl]);
    inFlight.set(iconUrl, waiting);
    fetchIcon(iconUrl).then(function (png) {
      inFlight.delete(iconUrl);
      if (!allowed) {
        // Dropped because Tor turned on mid-fetch: do not cache, so the icon
        // can be fetched again when Tor turns off.
        return;
      }
      cachePut(iconUrl, png);
      waiting.forEach(function (page) { sendFavicon(page, png); });
    }, function () {
      inFlight.delete(iconUrl);
    });
  });
}

// Name or literal check for the icon fetch. Brackets around IPv6 are removed first.
function isPrivateHostName(raw) {
  var h = String(raw || "").toLowerCase().replace(/^\[/, "").replace(/\]$/, "");
  // Trailing dot: localhost. / example.com. resolve like the bare name.
  if (h.length > 1 && h.charAt(h.length - 1) === ".") h = h.slice(0, -1);
  if (!h || h === "localhost" || /\.localhost$/.test(h)) return true;
  // LAN / special-use names that should never be probed for an icon.
  if (/\.(local|internal|lan|home|corp|onion)$/.test(h)) return true;
  if (h.indexOf(":") >= 0) {
    if (h === "::" || h === "::1") return true;
    if (h.indexOf("::ffff:") === 0) {
      var v4 = h.slice(7);
      if (v4.indexOf(".") >= 0) return isPrivateIpv4(v4);
      // ::ffff:7f00:1 form: decode the last 32 bits.
      var parts = v4.split(":");
      if (parts.length === 2) {
        var hi = parseInt(parts[0], 16);
        var lo = parseInt(parts[1], 16);
        if (isFinite(hi) && isFinite(lo)) {
          return isPrivateIpv4([hi >> 8, hi & 255, lo >> 8, lo & 255].join("."));
        }
      }
      return true;
    }
    // fe80::/10 link-local and fc00::/7 unique-local.
    if (/^fe[89ab]/.test(h) || /^f[cd]/.test(h)) return true;
    return false;
  }
  if (/^[0-9.]+$/.test(h)) return isPrivateIpv4(h);
  return false;
}

function isPrivateIpv4(h) {
  var o = h.split(".").map(Number);
  if (o.length !== 4 || o.some(function (x) { return !(x >= 0 && x <= 255); })) return true;
  return o[0] === 0 || o[0] === 10 || o[0] === 127 ||
    (o[0] === 169 && o[1] === 254) ||
    (o[0] === 172 && o[1] >= 16 && o[1] <= 31) ||
    (o[0] === 192 && o[1] === 168) ||
    (o[0] === 100 && o[1] >= 64 && o[1] <= 127) ||
    o[0] >= 224;
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = { isPrivateHostName: isPrivateHostName, isPrivateIpv4: isPrivateIpv4 };
}
