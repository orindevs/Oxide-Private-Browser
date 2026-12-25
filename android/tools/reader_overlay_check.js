// Checks Oxide Reader extraction against paywall/account overlays.
// Run: node tools/reader_overlay_check.js
//
// Drives the LIVE path: android/.../oxide_reader/background.js receives
// {type:"extract"} on the native port and runs extractInPage in the tab
// via tabs.executeScript. (reader.js is not wired as a content script in
// the manifest; background.js is what actually extracts.)
// Boundary under test: loaded content only. An overlay covering a fully
// loaded article must not pollute/truncate Reader output; a teaser-only
// page must return only the teaser (flagged gated), never invented text.
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "android", "app", "src", "main", "assets", "oxide_reader");
const bg = fs.readFileSync(path.join(root, "background.js"), "utf8");
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));

let pass = 0, fail = 0;
function check(name, ok, extra) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fail++; console.log("FAIL " + name + (extra ? " :: " + extra : "")); }
}
const sleep = ms => new Promise(r => setTimeout(r, ms));

// ---- mini DOM (only what extractInPage uses) ----
function el(tag, attrs, children) {
  const node = {
    tagName: tag.toUpperCase(), attrs: attrs || {}, children: [], parentNode: null,
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
    get textContent() {
      return this.children.map(c => typeof c === "string" ? c : c.textContent).join(" ");
    },
    matches(sel) { return sel.split(",").some(s => matchOne(this, s.trim())); },
    querySelectorAll(sel) {
      const out = [];
      (function walk(n) {
        for (const c of n.children) {
          if (typeof c === "string") continue;
          if (c.matches(sel)) out.push(c);
          walk(c);
        }
      })(this);
      return out;
    },
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; },
  };
  for (const c of children || []) {
    node.children.push(c);
    if (typeof c !== "string") c.parentNode = node;
  }
  return node;
}
function matchOne(node, sel) {
  // compound selector: tag? then .class/#id/[attr...] parts (no combinators used)
  let rest = sel;
  const tagM = rest.match(/^[a-zA-Z][\w-]*/);
  if (tagM) {
    if (node.tagName !== tagM[0].toUpperCase()) return false;
    rest = rest.slice(tagM[0].length);
  }
  while (rest.length) {
    let m;
    if ((m = rest.match(/^\.([\w-]+)/))) {
      const cls = (node.attrs.class || "").split(/\s+/);
      if (!cls.includes(m[1])) return false;
    } else if ((m = rest.match(/^#([\w-]+)/))) {
      if (node.attrs.id !== m[1]) return false;
    } else if ((m = rest.match(/^\[([\w-]+)(?:(\*?=)"([^"]*)"( i)?)?\]/))) {
      const v = node.attrs[m[1]];
      if (v === undefined) return false;
      if (m[2]) {
        const hay = m[4] ? String(v).toLowerCase() : String(v);
        const needle = m[4] ? m[3].toLowerCase() : m[3];
        if (m[2] === "*=" ? !hay.includes(needle) : hay !== needle) return false;
      }
    } else return false;
    rest = rest.slice(m[0].length);
  }
  return true;
}
function makeDoc(bodyChildren, title, headExtra) {
  const body = el("body", {}, bodyChildren);
  const head = el("head", {}, [
    el("meta", { property: "og:title", content: title }),
    el("meta", { name: "author", content: "A. Reporter" }),
    ...(headExtra || []),
  ]);
  const html = el("html", {}, [head, body]);
  return {
    body, title, documentElement: html,
    querySelectorAll: s => html.querySelectorAll(s),
    querySelector: s => html.querySelector(s),
  };
}

// ---- mocked browser.* + native port ----
let nativePort = null;
let tabs = [];
let currentDoc = null;
let currentUrl = "https://news.example/story";
global.browser = {
  runtime: {
    connectNative: () => {
      nativePort = {
        sent: [], _msg: [],
        onMessage: { addListener: fn => nativePort._msg.push(fn) },
        onDisconnect: { addListener: () => {} },
        postMessage: m => nativePort.sent.push(m),
      };
      return nativePort;
    },
  },
  tabs: {
    query: () => Promise.resolve(tabs),
    executeScript: (tabId, opts) => {
      global.document = currentDoc;
      global.location = { href: currentUrl, host: "news.example", hostname: "news.example", search: (currentUrl.split('?')[1] ? '?' + currentUrl.split('?')[1] : '') };
      return Promise.resolve([eval(opts.code)]);
    },
  },
};
eval(bg);

async function request(msg) {
  nativePort.sent.length = 0;
  for (const fn of nativePort._msg) fn(msg);
  await sleep(20);
  return nativePort.sent[nativePort.sent.length - 1];
}
const P = (cls, text) => el("p", cls ? { class: cls } : {}, [text]);
const long = s => (s + " ").repeat(6).trim(); // >200 chars, real paragraph

async function main() {
  check("manifest wires background.js (live extractor)", manifest.background.scripts.includes("background.js"));

  // Fixture 1: full article loaded, account overlay covering it, teaser card first.
  const paras = [
    long("The council voted on Tuesday to rebuild the harbour wall after the winter storms."),
    long("Engineers said the new barrier would protect the old town for at least fifty years."),
    long("Fishing crews welcomed the decision but asked for moorings to stay open during works."),
    long("The mayor promised a public timetable and monthly reports until the project ends."),
  ];
  const overlay = el("div", { class: "paywall-overlay", "aria-modal": "true" }, [
    el("h2", {}, ["Create an account to read the full article"]),
    P("", "Subscribe to continue reading this story and unlock every article on the site today."),
    P("", "Already a subscriber? Sign in to continue reading without limits right now please."),
  ]);
  const teaser = el("article", { class: "teaser-card" }, [
    el("h2", {}, ["Other story"]),
    P("", long("A short teaser card for a different story that readers might also enjoy today.")),
  ]);
  const article = el("article", { class: "subscriber-article" }, [
    el("h1", {}, ["Harbour wall gets the go-ahead"]),
    ...paras.map(t => P("", t)),
    el("div", { class: "subscribe-box" }, [P("", "Subscribe for unlimited access to all our reporting and archives.")]),
    P("", "Create an account to continue reading."),
    overlay,
  ]);
  currentDoc = makeDoc([teaser, el("main", {}, [article])], "Harbour wall gets the go-ahead");
  tabs = [{ id: 1, active: true, incognito: false, url: currentUrl }];
  let r = await request({ type: "extract", id: 11, expectedUrl: currentUrl, privateMode: false });
  let art = r && r.json ? JSON.parse(r.json) : null;
  const text1 = art ? art.blocks.map(b => b.x).join("\n") : "";
  check("full loaded article extracted despite overlay", paras.every(p => text1.includes(p.slice(0, 60))), text1.slice(0, 200));
  check("overlay/CTA copy excluded", !/Create an account|Subscribe to continue|Already a subscriber|unlimited access/.test(text1), text1.slice(0, 300));
  check("teaser card not chosen over article", !text1.includes("short teaser card"));
  check("misnamed subscriber-article container kept", text1.includes("council voted"));
  check("gated flag set when overlay present", !!(art && art.gated === true), JSON.stringify(art && art.gated));

  // Fixture 2: teaser only, rest never loaded (server-side gate).
  currentDoc = makeDoc([
    el("main", {}, [el("article", {}, [
      el("h1", {}, ["Harbour wall gets the go-ahead"]),
      P("", long("The council voted on Tuesday to rebuild the harbour wall after the winter storms.")),
      overlay,
    ])]),
  ], "Harbour wall gets the go-ahead");
  r = await request({ type: "extract", id: 12, expectedUrl: currentUrl, privateMode: false });
  art = r && r.json ? JSON.parse(r.json) : null;
  const text2 = art ? art.blocks.map(b => b.x).join("\n") : "";
  check("teaser-only: only loaded teaser returned, nothing invented",
    text2.includes("council voted") && !text2.includes("Engineers said") && !/Create an account/.test(text2), text2.slice(0, 200));
  check("teaser-only: gated flag set (honest partial)", !!(art && art.gated === true));

  // Fixture 3: no gate at all -> gated false.
  currentDoc = makeDoc([el("main", {}, [el("article", {}, paras.map(t => P("", t)))])], "Plain");
  r = await request({ type: "extract", id: 13, expectedUrl: currentUrl, privateMode: false });
  art = r && r.json ? JSON.parse(r.json) : null;
  check("ungated article: gated flag false", !!(art && art.gated === false), JSON.stringify(art && art.gated));

  // Fixture 4: private/Tor manual Reader (bound request) must work; probe must not.
  tabs = [{ id: 2, active: true, incognito: true, url: currentUrl }];
  r = await request({ type: "extract", id: 14, expectedUrl: currentUrl, privateMode: true });
  art = r && r.json ? JSON.parse(r.json) : null;
  check("private manual extract (bound by URL+privateMode) works", !!(art && art.blocks.length >= 3), JSON.stringify(r).slice(0, 200));
  r = await request({ type: "probe", id: 15, expectedUrl: currentUrl, privateMode: true });
  check("private probe refused", !!(r && r.ok === false), JSON.stringify(r));
  r = await request({ type: "extract", id: 16 }); // unbound: no URL, no private flag
  check("unbound extract never runs in incognito tab", !!(r && !r.json), JSON.stringify(r).slice(0, 200));
  r = await request({ type: "extract", id: 17, expectedUrl: "https://other.example/x", privateMode: true });
  check("bound extract with wrong URL refused", !!(r && !r.json), JSON.stringify(r).slice(0, 200));


  // Fixture 5: Medium member-only story (phone report 25 Dec 2026).
  // Preview paragraphs loaded, rest held server-side; gate copy uses
  // hashed classes (no paywall/subscribe class names) and a large
  // recommended-stories rail below the article outweighs the preview
  // in body score. Reader must return the clean preview, flag gated,
  // and not pollute it with gate copy or recommendations.
  tabs = [{ id: 1, active: true, incognito: false, url: currentUrl }];
  const preview = [
    long("Finally the message arrived and the consulting life packed in a suitcase began again."),
    long("A life packed in a suitcase, missing everything and everyone except spreadsheets."),
    long("After a few hours of sleep the driver took me to the airport for the morning flight."),
    long("The salary was fancy too, and the company was proud to be a top payer in the industry."),
  ];
  const recs = [];
  for (let i = 0; i < 8; i++) {
    recs.push(el("div", { class: "x9f2" }, [
      el("h2", {}, ["Recommended story number " + i + " about startups"]),
      P("pw-post-body-paragraph", long("A recommended story description that is not part of this article at all.")),
    ]));
  }
  currentDoc = makeDoc([
    el("header", {}, [el("nav", {}, [P("", long("Medium navigation sign in get started write search notifications profile links here."))])]),
    el("main", {}, [
      el("article", {}, [
        el("h1", {}, ["How quitting my corporate job changed my life"]),
        el("div", { class: "m9q1" }, ["Member-only story"]),
        ...preview.map(t => P("pw-post-body-paragraph", t)),
        el("div", { class: "z71k" }, [
          el("h2", {}, ["Read the full story"]),
          P("", "Join Medium to read this story and thousands of others from writers you follow."),
          el("button", {}, ["Create an account"]),
        ]),
      ]),
      el("section", {}, [el("h2", {}, ["More from The Startup"]), ...recs]),
    ]),
  ], "How quitting my corporate job changed my life");
  r = await request({ type: "extract", id: 21, expectedUrl: currentUrl, privateMode: false });
  art = r && r.json ? JSON.parse(r.json) : null;
  const text5 = art ? art.blocks.map(b => b.x).join("\n") : "";
  check("medium: loaded preview extracted", preview.every(p => text5.includes(p.slice(0, 60))), text5.slice(0, 200));
  check("medium: gate copy excluded", !/Read the full story|Join Medium|Member-only/.test(text5), text5.slice(0, 300));
  check("medium: recommendations excluded", !/Recommended story|More from/.test(text5), text5.slice(-300));
  check("medium: gated flag set (honest partial)", !!(art && art.gated === true), JSON.stringify(art && art.gated));


  // Fixture 6: legal routes — site-declared AMP/feed, gift param,
  // library sign-in link, JSON-LD articleBody, leaf-div paragraphs.
  const ldParas = [
    long("Structured data paragraph one carries the full loaded story text here."),
    long("Structured data paragraph two continues with the harbour details in full."),
    long("Structured data paragraph three finishes the story the site embedded."),
    long("Structured data paragraph four adds the timetable and the next steps."),
  ];
  currentUrl = "https://news.example/story?sk=gift123";
  currentDoc = makeDoc([
    el("main", {}, [el("article", {}, [
      el("h1", {}, ["Harbour wall gets the go-ahead"]),
      P("", long("Only a short preview paragraph is visible in the page body today.")),
      el("a", { href: "https://news.example/library-signin" }, ["Sign in through your library"]),
    ])]),
  ], "Harbour wall", [
    el("link", { rel: "amphtml", href: "https://news.example/story/amp" }),
    el("link", { rel: "alternate", type: "application/rss+xml", href: "https://news.example/feed.xml" }),
    el("link", { rel: "amphtml", href: "https://amp-cache.example/story" }),
    el("script", { type: "application/ld+json" }, [
      JSON.stringify({ "@type": "NewsArticle", articleBody: ldParas.join("\n\n") }),
    ]),
  ]);
  tabs = [{ id: 1, active: true, incognito: false, url: currentUrl }];
  r = await request({ type: "extract", id: 31, expectedUrl: currentUrl, privateMode: false });
  art = r && r.json ? JSON.parse(r.json) : null;
  const text6 = art ? art.blocks.map(b => b.x).join("\n") : "";
  check("json-ld: site-embedded full text preferred", ldParas.every(p => text6.includes(p.slice(0, 50))), text6.slice(0, 200));
  check("alternates: site AMP + feed, off-site cache rejected",
    !!(art && art.alternates && art.alternates.some(a => a.k === "amp" && a.u.includes("news.example")) &&
       art.alternates.some(a => a.k === "feed") &&
       !art.alternates.some(a => a.u.includes("amp-cache"))),
    JSON.stringify(art && art.alternates));
  check("access: gift param + library link detected",
    !!(art && art.access && art.access.some(a => a.k === "gift") &&
       art.access.some(a => a.k === "library" && a.u.includes("library-signin"))),
    JSON.stringify(art && art.access));

  // Fixture 7: leaf-div paragraphs (no <p> markup).
  currentUrl = "https://news.example/story";
  const divParas = [
    long("Div paragraph one tells the harbour story without paragraph tags at all."),
    long("Div paragraph two keeps going with engineers and fishing crews quoted."),
    long("Div paragraph three ends with the mayor and the public timetable plan."),
  ];
  currentDoc = makeDoc([
    el("main", {}, [el("article", {}, [
      el("h1", {}, ["Harbour wall"]),
      ...divParas.map(t => el("div", { class: "para" }, [t])),
      el("h2", {}, ["More from News"]),
      P("", long("A recommended rail story that must not enter the article text.")),
    ])]),
  ], "Harbour wall");
  tabs = [{ id: 1, active: true, incognito: false, url: currentUrl }];
  r = await request({ type: "extract", id: 32, expectedUrl: currentUrl, privateMode: false });
  art = r && r.json ? JSON.parse(r.json) : null;
  const text7 = art ? art.blocks.map(b => b.x).join("\n") : "";
  check("leaf divs extracted, rail cut",
    divParas.every(p => text7.includes(p.slice(0, 50))) && !text7.includes("recommended rail"),
    text7.slice(0, 200));

  console.log(`\n${pass} pass, ${fail} fail`);
  process.exit(fail ? 1 : 0);
}
main();
