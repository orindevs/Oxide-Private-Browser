//! Real filter-list benchmark: builds ONE Shield engine from the actual
//! Android default catalog (fetched by scripts/fetch-filter-lists.sh into
//! target/filter-lists/, never committed) and measures build time, RSS,
//! serialized size, and check() latency/block-rate over a realistic
//! request corpus. Phishing.Database is a plain domain list, not adblock
//! syntax: counted here, excluded from the engine (Android checks it on
//! a separate path; desktop needs the same separate check).
//!
//! Usage: shield-real-bench [list-dir]   (default: target/filter-lists)

use oxide_shield::{Decision, Shield};
use std::path::PathBuf;
use std::time::Instant;

fn rss_kib() -> u64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines()
                .find(|l| l.starts_with("VmRSS:"))
                .and_then(|l| l.split_whitespace().nth(1))
                .and_then(|v| v.parse().ok())
        })
        .unwrap_or(0)
}

#[derive(Clone, Copy, PartialEq)]
enum Class {
    AdTracker,
    Content,
}

struct Req {
    url: String,
    source: String,
    ty: &'static str,
    class: Class,
}

const NEWS_SOURCES: &[&str] = &[
    "https://www.bbc.com/news/articles/c123",
    "https://www.nytimes.com/2026/12/20/world/story.html",
    "https://www.theguardian.com/world/2026/dec/20/story",
    "https://edition.cnn.com/2026/12/20/politics/story",
    "https://www.reuters.com/world/story-2026-12-20/",
    "https://www.washingtonpost.com/national/2026/12/20/story/",
    "https://arstechnica.com/tech-policy/2026/12/story/",
    "https://www.theverge.com/2026/12/20/story",
];

/// (url, request type) for well-known ad/tracker endpoints, as loaded
/// third-party from news pages. Each base gets a second variant with a
/// cache-buster query + different source page.
const AD_BASES: &[(&str, &str)] = &[
    ("https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js", "script"),
    ("https://googleads.g.doubleclick.net/pagead/id", "image"),
    ("https://securepubads.g.doubleclick.net/tag/js/gpt.js", "script"),
    ("https://tpc.googlesyndication.com/sodar/sodar2.js", "script"),
    ("https://www.googleadservices.com/pagead/conversion.js", "script"),
    ("https://adservice.google.com/adsid/integrator.js", "script"),
    ("https://www.google-analytics.com/analytics.js", "script"),
    ("https://www.google-analytics.com/g/collect?v=2&tid=G-XXXX", "image"),
    ("https://www.googletagmanager.com/gtag/js?id=G-XXXX", "script"),
    ("https://connect.facebook.net/en_US/fbevents.js", "script"),
    ("https://www.facebook.com/tr?id=123&ev=PageView", "image"),
    ("https://aax.amazon-adsystem.com/e/dtb/bid", "script"),
    ("https://c.amazon-adsystem.com/aax2/apstag.js", "script"),
    ("https://static.criteo.net/js/ld/publishertag.js", "script"),
    ("https://bidder.criteo.com/cdb", "xmlhttprequest"),
    ("https://gum.criteo.com/sync", "image"),
    ("https://cdn.taboola.com/libtrc/publisher/loader.js", "script"),
    ("https://trc.taboola.com/publisher/log/3/unip", "image"),
    ("https://widgets.outbrain.com/outbrain.js", "script"),
    ("https://log.outbrain.com/loggerServices/log", "image"),
    ("https://sb.scorecardresearch.com/beacon.js", "script"),
    ("https://static.hotjar.com/c/hotjar-123.js", "script"),
    ("https://script.hotjar.com/modules.abc.js", "script"),
    ("https://cdn.mxpnl.com/libs/mixpanel-2-latest.min.js", "script"),
    ("https://api.mixpanel.com/track/", "xmlhttprequest"),
    ("https://cdn.segment.com/analytics.js/v1/KEY/analytics.min.js", "script"),
    ("https://api.segment.io/v1/t", "xmlhttprequest"),
    ("https://bat.bing.com/bat.js", "script"),
    ("https://snap.licdn.com/li.lms-analytics/insight.min.js", "script"),
    ("https://analytics.twitter.com/i/adsct", "image"),
    ("https://static.ads-twitter.com/uwt.js", "script"),
    ("https://ads.yahoo.com/sttc.js", "script"),
    ("https://ads.pubmatic.com/AdServer/js/pwt/123/abc", "script"),
    ("https://hbopenbid.pubmatic.com/translator", "xmlhttprequest"),
    ("https://ib.adnxs.com/ttj?id=123", "script"),
    ("https://match.adsrvr.org/track/cmf/generic", "image"),
    ("https://id5-sync.com/s/123.js", "script"),
    ("https://sync.1rx.io/usersync2/iframe", "sub_frame"),
    ("https://ssum.casalemedia.com/usermatch", "image"),
    ("https://fastlane.rubiconproject.com/a/api/fastlane.json", "xmlhttprequest"),
    ("https://u.openx.net/w/1.0/jstag", "script"),
    ("https://www5.smartadserver.com/config.js", "script"),
    ("https://a.teads.tv/page/123/tag", "script"),
    ("https://native.sharethrough.com/assets/sfp.js", "script"),
    ("https://js-sec.indexww.com/ht/p/123.js", "script"),
    ("https://ssc.33across.com/ps/", "script"),
    ("https://tlx.3lift.com/header/auction", "xmlhttprequest"),
    ("https://edge.quantserve.com/quant.js", "script"),
    ("https://static.chartbeat.com/js/chartbeat.js", "script"),
    ("https://cdn.parsely.com/keys/example.com/p.js", "script"),
    ("https://www.clarity.ms/tag/abc123", "script"),
    ("https://edge.fullstory.com/s/fs.js", "script"),
    ("https://cdn.amplitude.com/libs/analytics-browser-2.min.js", "script"),
    ("https://js.hs-scripts.com/123456.js", "script"),
    ("https://munchkin.marketo.net/munchkin.js", "script"),
    ("https://tags.bluekai.com/site/123", "script"),
    ("https://loadm.exelator.com/load/", "script"),
    ("https://pixel.tapad.com/idsync/ex/receive", "image"),
    ("https://idsync.rlcdn.com/123.gif", "image"),
    ("https://cdn.ampproject.org/v0/amp-ad-0.1.js", "script"),
    ("https://cdn.onesignal.com/sdks/web/v16/OneSignalSDK.page.js", "script"),
];

/// (url, source, request type) first-party/content requests that must
/// overwhelmingly Allow. Each base also gets a query variant.
const CONTENT_BASES: &[(&str, &str, &str)] = &[
    ("https://www.bbc.com/news/articles/c123", "https://www.bbc.com/", "document"),
    ("https://static.files.bbci.co.uk/core/bundle.js", "https://www.bbc.com/news", "script"),
    ("https://ichef.bbci.co.uk/news/1024/branded_news/abc.jpg", "https://www.bbc.com/news", "image"),
    ("https://www.nytimes.com/2026/12/20/world/story.html", "https://www.nytimes.com/", "document"),
    ("https://static01.nyt.com/images/2026/12/20/photo.jpg", "https://www.nytimes.com/2026/12/20/world/story.html", "image"),
    ("https://www.theguardian.com/world/2026/dec/20/story", "https://www.theguardian.com/", "document"),
    ("https://assets.guim.co.uk/javascripts/bundle.js", "https://www.theguardian.com/world", "script"),
    ("https://i.guim.co.uk/img/media/abc/photo.jpg", "https://www.theguardian.com/world", "image"),
    ("https://en.wikipedia.org/wiki/Chromium_(web_browser)", "https://en.wikipedia.org/", "document"),
    ("https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Photo.jpg/640px-Photo.jpg", "https://en.wikipedia.org/wiki/Test", "image"),
    ("https://github.com/rust-lang/rust", "https://github.com/", "document"),
    ("https://github.githubassets.com/assets/app-abc.js", "https://github.com/rust-lang/rust", "script"),
    ("https://avatars.githubusercontent.com/u/5430905?v=4", "https://github.com/rust-lang", "image"),
    ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://www.youtube.com/", "document"),
    ("https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg", "https://www.youtube.com/", "image"),
    ("https://www.youtube.com/s/player/abc/player_ias.vflset/en_US/base.js", "https://www.youtube.com/watch?v=x", "script"),
    ("https://www.google.com/search?q=oxide+browser", "https://www.google.com/", "document"),
    ("https://www.gstatic.com/images/branding/product/1x/translate_24dp.png", "https://www.google.com/", "image"),
    ("https://fonts.googleapis.com/css2?family=Roboto", "https://example.com/", "stylesheet"),
    ("https://fonts.gstatic.com/s/roboto/v30/font.woff2", "https://example.com/", "font"),
    ("https://cdn.jsdelivr.net/npm/react@18/umd/react.production.min.js", "https://example.com/app", "script"),
    ("https://unpkg.com/react@18/umd/react.production.min.js", "https://example.com/app", "script"),
    ("https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js", "https://example.com/", "script"),
    ("https://www.wikipedia.org/", "https://www.wikipedia.org/", "document"),
    ("https://example.com/", "https://example.com/", "document"),
    ("https://example.com/style.css", "https://example.com/", "stylesheet"),
    ("https://news.ycombinator.com/item?id=12345", "https://news.ycombinator.com/", "document"),
    ("https://www.reddit.com/r/rust/", "https://www.reddit.com/", "document"),
    ("https://www.redditstatic.com/desktop2x/abc.js", "https://www.reddit.com/r/rust/", "script"),
    ("https://stackoverflow.com/questions/12345/how-to", "https://stackoverflow.com/", "document"),
    ("https://cdn.sstatic.net/Js/stub.en.js", "https://stackoverflow.com/questions/1", "script"),
    ("https://www.amazon.com/dp/B012345678", "https://www.amazon.com/", "document"),
    ("https://m.media-amazon.com/images/I/abc123.jpg", "https://www.amazon.com/dp/B01", "image"),
    ("https://www.netflix.com/title/80100179", "https://www.netflix.com/browse", "document"),
    ("https://assets.nflxext.com/ffe/siteui/akira/abc.js", "https://www.netflix.com/title/1", "script"),
    ("https://open.spotify.com/album/abc123", "https://open.spotify.com/", "document"),
    ("https://i.scdn.co/image/ab67616d0000b273abc", "https://open.spotify.com/album/x", "image"),
    ("https://www.bbc.co.uk/sounds/play/live:bbc_radio_one", "https://www.bbc.co.uk/sounds", "document"),
    ("https://api.github.com/repos/rust-lang/rust", "https://github.com/rust-lang/rust", "xmlhttprequest"),
    ("https://huggingface.co/models", "https://huggingface.co/", "document"),
];

fn corpus() -> Vec<Req> {
    let mut out = Vec::new();
    for (i, (url, ty)) in AD_BASES.iter().enumerate() {
        out.push(Req {
            url: url.to_string(),
            source: NEWS_SOURCES[i % NEWS_SOURCES.len()].to_string(),
            ty,
            class: Class::AdTracker,
        });
        let sep = if url.contains('?') { '&' } else { '?' };
        out.push(Req {
            url: format!("{url}{sep}cb={}", 1000 + i),
            source: NEWS_SOURCES[(i + 3) % NEWS_SOURCES.len()].to_string(),
            ty,
            class: Class::AdTracker,
        });
    }
    for (i, (url, source, ty)) in CONTENT_BASES.iter().enumerate() {
        out.push(Req { url: url.to_string(), source: source.to_string(), ty, class: Class::Content });
        let sep = if url.contains('?') { '&' } else { '?' };
        out.push(Req {
            url: format!("{url}{sep}v={}", i + 2),
            source: source.to_string(),
            ty,
            class: Class::Content,
        });
    }
    out
}

fn pct(n: usize, d: usize) -> f64 {
    if d == 0 { 0.0 } else { n as f64 / d as f64 * 100.0 }
}

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).unwrap_or_else(|| "target/filter-lists".into()));
    println!("shield-real-bench: list dir {}", dir.display());
    println!("rss at start: {} KiB", rss_kib());

    let mut paths: Vec<PathBuf> = std::fs::read_dir(&dir)
        .unwrap_or_else(|e| panic!("cannot read {}: {e} (run scripts/fetch-filter-lists.sh first)", dir.display()))
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "txt"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "no .txt lists in {}", dir.display());

    let t_read = Instant::now();
    let (mut total_bytes, mut total_lines, mut total_rules) = (0u64, 0u64, 0u64);
    let (mut network_approx, mut cosmetic_approx, mut exceptions) = (0u64, 0u64, 0u64);
    let mut lists: Vec<String> = Vec::new();
    for path in &paths {
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        let text = std::fs::read_to_string(path).unwrap_or_else(|e| panic!("read {name}: {e}"));
        let bytes = text.len() as u64;
        let lines = text.lines().count() as u64;
        if name == "phishing_domains.txt" {
            let phishing_domains = text
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty() && !l.starts_with(['!', '#', '[']) && l.contains('.') && !l.contains(char::is_whitespace))
                .count() as u64;
            println!("list {name}: bytes={bytes} lines={lines} domains={phishing_domains} [EXCLUDED from engine: plain domain list, needs separate phishing check path like Android]");
            total_bytes += bytes;
            total_lines += lines;
            continue;
        }
        let mut rules = 0u64;
        for line in text.lines() {
            let l = line.trim();
            if l.is_empty() || l.starts_with('!') || l.starts_with('[') {
                continue;
            }
            rules += 1;
            if l.starts_with("@@") {
                exceptions += 1;
            } else if l.contains("##") || l.contains("#@#") || l.contains("#?#") || l.contains("#$#") || l.contains("#%#") {
                cosmetic_approx += 1;
            } else {
                network_approx += 1;
            }
        }
        println!("list {name}: bytes={bytes} lines={lines} rule_lines={rules}");
        total_bytes += bytes;
        total_lines += lines;
        total_rules += rules;
        lists.push(text);
    }
    println!(
        "catalog total: {} lists ({} into engine + phishing), bytes={} lines={} rule_lines={} \
         (approx network={} cosmetic/scriptlet={} exceptions={}; exact parsed counts need \
         adblock debug-info feature, not enabled)",
        paths.len(), lists.len(), total_bytes, total_lines, total_rules,
        network_approx, cosmetic_approx, exceptions
    );
    println!("read lists: {:?}, rss with list text in memory: {} KiB", t_read.elapsed(), rss_kib());

    let t = Instant::now();
    let shield = Shield::from_lists(lists);
    let build = t.elapsed();
    println!("engine build (parse+compile all lists, one engine): {build:?}");
    println!("rss after build (list text dropped): {} KiB", rss_kib());

    let t = Instant::now();
    let serialized = shield.serialized();
    println!("serialized engine: {} bytes ({:.2} MiB), serialize time {:?}", serialized.len(), serialized.len() as f64 / 1048576.0, t.elapsed());
    println!("rss holding serialized copy: {} KiB", rss_kib());
    let t = Instant::now();
    let reloaded = Shield::from_serialized(&serialized).expect("deserialize own engine");
    println!("deserialize (startup-cache path): {:?}", t.elapsed());
    drop(serialized);
    println!("rss after deserialize, serialized dropped (two engines alive): {} KiB", rss_kib());

    let reqs = corpus();
    let (ad_n, content_n) = (
        reqs.iter().filter(|r| r.class == Class::AdTracker).count(),
        reqs.iter().filter(|r| r.class == Class::Content).count(),
    );
    println!("corpus: {} requests ({} ad/tracker bases x2 variants, {} content bases x2 variants)",
        reqs.len(), AD_BASES.len(), CONTENT_BASES.len());

    let decisions: Vec<Decision> = reqs.iter().map(|r| shield.check(&r.url, &r.source, r.ty)).collect();
    let blocked = decisions.iter().filter(|d| **d == Decision::Block).count();
    let ad_blocked = reqs.iter().zip(&decisions).filter(|(r, d)| r.class == Class::AdTracker && **d == Decision::Block).count();
    let content_blocked = reqs.iter().zip(&decisions).filter(|(r, d)| r.class == Class::Content && **d == Decision::Block).count();
    println!("blocked overall: {blocked}/{} ({:.1}%)", reqs.len(), pct(blocked, reqs.len()));
    println!("blocked ad/tracker class: {ad_blocked}/{ad_n} ({:.1}%)", pct(ad_blocked, ad_n));
    println!("blocked content class (false-positive candidates): {content_blocked}/{content_n} ({:.1}%)", pct(content_blocked, content_n));
    for (r, d) in reqs.iter().zip(&decisions) {
        if r.class == Class::Content && *d == Decision::Block {
            println!("  CONTENT BLOCKED: {} (source {}, type {})", r.url, r.source, r.ty);
        }
    }
    let mut shown = 0;
    for (r, d) in reqs.iter().zip(&decisions) {
        if r.class == Class::AdTracker && *d == Decision::Allow && shown < 20 {
            println!("  ad/tracker allowed: {} (type {})", r.url, r.ty);
            shown += 1;
        }
    }

    // False-positive spot checks: must Allow.
    let spot: &[(&str, &str, &str)] = &[
        ("https://example.com/", "https://example.com/", "document"),
        ("https://en.wikipedia.org/wiki/Chromium_(web_browser)", "https://en.wikipedia.org/", "document"),
        ("https://github.com/rust-lang/rust", "https://github.com/", "document"),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://www.youtube.com/", "document"),
        ("https://www.google.com/search?q=test", "https://www.google.com/", "document"),
        ("https://www.bbc.com/news", "https://www.bbc.com/", "document"),
    ];
    let mut spot_fail = 0;
    for (url, source, ty) in spot {
        let d = shield.check(url, source, ty);
        println!("spot check {url} -> {d:?} (want Allow)");
        if d != Decision::Allow { spot_fail += 1; }
    }

    // Deserialized engine must agree with the parsed engine on the corpus.
    let mismatches = reqs.iter().zip(&decisions)
        .filter(|(r, d)| reloaded.check(&r.url, &r.source, r.ty) != **d)
        .count();
    println!("deserialized-vs-parsed decision mismatches on corpus: {mismatches}");
    drop(reloaded);

    // Latency: warmup, then per-call timing, then batch timing (no
    // per-call Instant overhead) for checks/sec.
    for _ in 0..10 {
        for r in &reqs { std::hint::black_box(shield.check(&r.url, &r.source, r.ty)); }
    }
    let rounds = 100usize;
    let mut samples_ns: Vec<u64> = Vec::with_capacity(reqs.len() * rounds);
    let mut ad_ns: Vec<u64> = Vec::new();
    let mut content_ns: Vec<u64> = Vec::new();
    let mut per_req_ns: Vec<Vec<u64>> = vec![Vec::with_capacity(rounds); reqs.len()];
    for _ in 0..rounds {
        for (i, r) in reqs.iter().enumerate() {
            let t = Instant::now();
            std::hint::black_box(shield.check(&r.url, &r.source, r.ty));
            let ns = t.elapsed().as_nanos() as u64;
            samples_ns.push(ns);
            per_req_ns[i].push(ns);
            match r.class {
                Class::AdTracker => ad_ns.push(ns),
                Class::Content => content_ns.push(ns),
            }
        }
    }
    fn stats(label: &str, v: &mut Vec<u64>) {
        v.sort_unstable();
        let mean = v.iter().sum::<u64>() as f64 / v.len() as f64;
        let at = |q: f64| v[((v.len() as f64 * q) as usize).min(v.len() - 1)];
        println!("check latency {label}: n={} mean={mean:.0}ns p50={}ns p95={}ns p99={}ns max={}ns",
            v.len(), at(0.50), at(0.95), at(0.99), v[v.len() - 1]);
    }
    stats("overall (per-call Instant)", &mut samples_ns);
    stats("ad/tracker class", &mut ad_ns);
    stats("content class", &mut content_ns);
    let mut medians: Vec<(u64, usize)> = per_req_ns.iter_mut().enumerate().map(|(i, v)| {
        v.sort_unstable();
        (v[v.len() / 2], i)
    }).collect();
    medians.sort_unstable_by(|a, b| b.cmp(a));
    println!("slowest requests by median check time:");
    for (median, i) in medians.iter().take(10) {
        println!("  median={}ns {} (source {}, type {})", median, reqs[*i].url, reqs[*i].source, reqs[*i].ty);
    }

    let t = Instant::now();
    let mut sink = 0usize;
    for _ in 0..rounds {
        for r in &reqs {
            if shield.check(&r.url, &r.source, r.ty) == Decision::Block { sink += 1; }
        }
    }
    let elapsed = t.elapsed();
    let total = reqs.len() * rounds;
    println!("batch: {total} checks in {elapsed:?}, per-check {:?}, checks/sec {:.0} (blocked sink={sink})",
        elapsed / total as u32, total as f64 / elapsed.as_secs_f64());
    println!("rss at end: {} KiB", rss_kib());

    if spot_fail > 0 || mismatches > 0 {
        eprintln!("FAIL: spot_fail={spot_fail} mismatches={mismatches}");
        std::process::exit(1);
    }
    println!("OK");
}
