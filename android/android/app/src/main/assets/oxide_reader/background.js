// Oxide Reader background: extraction runs via tabs.executeScript when the
// app asks over the native port. GeckoView has no browser windows, so
// tabs.query must not filter on currentWindow (that returns no tabs);
// query all and prefer the active one.
var port = null;
var reconnectDelayMs = 1000;
function connect() {
  try { port = browser.runtime.connectNative("oxide_reader"); } catch (e) { return; }
  try { port.postMessage({ type: "hello" }); } catch (e) {}
  port.onMessage.addListener(function (msg) {
    reconnectDelayMs = 1000;
    if (!msg || (msg.type !== "extract" && msg.type !== "probe")) return;
    var code = "(" + extractInPage.toString() + ")()";
    browser.tabs.query({}).then(function (tabs) {
      if (!tabs || !tabs.length) throw new Error("no tabs");
      var tab = null;
      for (var i = 0; i < tabs.length; i++) if (tabs[i].active) { tab = tabs[i]; break; }
      if (!tab) tab = tabs[tabs.length - 1];
      return browser.tabs.executeScript(tab.id, { code: code });
    }).then(function (results) {
      var article = results && results[0];
      if (msg.type === "probe") {
        var blocks = article && article.blocks ? article.blocks.length : 0;
        var chars = 0;
        if (article && article.blocks) article.blocks.forEach(function (b) { chars += (b.x || "").length; });
        port.postMessage({ type: "probe", id: msg.id, ok: blocks >= 3 && chars >= 600, blocks: blocks, chars: chars, url: article ? article.url : "" });
      } else {
        port.postMessage({ type: "article", id: msg.id, json: article ? JSON.stringify(article) : "" });
      }
    }).catch(function (err) {
      var reason = String(err && err.message ? err.message : err).slice(0, 200);
      if (msg.type === "probe") port.postMessage({ type: "probe", id: msg.id, ok: false, blocks: 0, chars: 0, url: "", error: reason });
      else port.postMessage({ type: "article", id: msg.id, json: "", error: reason });
    });
  });
  port.onDisconnect.addListener(function () { port = null; var d = reconnectDelayMs; reconnectDelayMs = Math.min(reconnectDelayMs * 2, 30000); setTimeout(connect, d); });
}
function extractInPage() {
  var root = document.querySelector('article') || document.querySelector('[role="main"]') || document.querySelector('main') || document.body;
  if (!root) return null;
  var clone = root.cloneNode(true);
  var junk = clone.querySelectorAll('script,style,nav,header,footer,aside,form,iframe,noscript,svg,button,input,select,textarea,[aria-hidden="true"]');
  for (var j = 0; j < junk.length; j++) junk[j].parentNode && junk[j].parentNode.removeChild(junk[j]);
  var nodes = clone.querySelectorAll('h1,h2,h3,p,li,blockquote,pre');
  var blocks = [], seen = {}, total = 0;
  for (var i = 0; i < nodes.length && blocks.length < 400 && total < 60000; i++) {
    var el = nodes[i], tag = el.tagName.toLowerCase();
    if ((tag === 'li' || tag === 'p') && el.querySelector('p')) continue;
    var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
    if (t.length < (tag === 'p' || tag === 'li' ? 25 : 2)) continue;
    if (t.length > 8000) t = t.slice(0, 8000);
    if (seen[t]) continue; seen[t] = true;
    total += t.length;
    blocks.push({ t: tag[0] === 'h' ? 'h' : (tag === 'blockquote' ? 'q' : (tag === 'pre' ? 'c' : 'p')), x: t });
  }
  if (!blocks.length) return null;
  return { ok: true, title: (document.title || '').slice(0, 300), byline: '', host: location.hostname, url: location.href, blocks: blocks };
}
connect();
