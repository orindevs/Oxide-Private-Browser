// Oxide Icons (content script). Tells the background which icon this page uses.
// Sends only the page address and the icon address. It never sends page content.
//
// every icon link is considered (not just the first), data: URIs
// are skipped in favour of a fetchable icon or /favicon.ico, the OpenSearch
// type match is case-insensitive, and a <head> observer reports icons that
// SPA code inserts or changes after document_idle.
(function () {
  if (location.protocol.indexOf("http") !== 0) return;
  if (typeof browser === "undefined" || !browser.runtime || !browser.runtime.sendMessage) return;

  var lastIconUrl = null;
  var lastOsHref = null;
  var scheduled = false;

  function send(msg) {
    try {
      var p = browser.runtime.sendMessage(msg);
      if (p && p.catch) p.catch(function () {});
    } catch (e) {}
  }

  function report() {
    scheduled = false;
    // OpenSearch: tell the background where this site's search description is. Only the address.
    var links = document.querySelectorAll("link[rel~=\"search\"]");
    for (var i = 0; i < links.length; i++) {
      var type = (links[i].getAttribute("type") || "").toLowerCase();
      if (type.indexOf("opensearchdescription") < 0) continue;
      var osHref = links[i].getAttribute("href");
      if (!osHref) continue;
      try {
        var osUrl = new URL(osHref, location.href).href;
        if (osUrl !== lastOsHref) {
          lastOsHref = osUrl;
          send({ type: "opensearch", pageUrl: location.href, href: osUrl });
        }
      } catch (e) {}
      break;
    }

    // Icon: first fetchable (http/https) rel=icon link; data: URIs and other
    // schemes are skipped so the /favicon.ico fallback still applies.
    var iconUrl = null;
    var icons = document.querySelectorAll("link[rel~=\"icon\"]");
    for (var j = 0; j < icons.length; j++) {
      var href = icons[j].getAttribute("href");
      if (!href) continue;
      try {
        var u = new URL(href, location.href);
        if (u.protocol === "http:" || u.protocol === "https:") { iconUrl = u.href; break; }
      } catch (e) {}
    }
    if (!iconUrl) {
      try { iconUrl = new URL("/favicon.ico", location.href).href; } catch (e) { return; }
    }
    if (iconUrl !== lastIconUrl) {
      lastIconUrl = iconUrl;
      send({ type: "icon", pageUrl: location.href, iconUrl: iconUrl });
    }
  }

  function schedule() {
    if (scheduled) return;
    scheduled = true;
    setTimeout(report, 250);
  }

  report();
  if (typeof MutationObserver !== "undefined" && document.head) {
    new MutationObserver(schedule).observe(document.head, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["href", "rel", "type"]
    });
  }
  window.addEventListener("popstate", schedule);
})();
