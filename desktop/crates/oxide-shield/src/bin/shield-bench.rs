//! Phase 0 Shield benchmark (synthetic, honest): builds a 50k-rule engine
//! shaped like EasyList host rules, then times check() over a request mix
//! simulating an ad-heavy news page. Real-list + real-page numbers come
//! from the CEF spike on Windows; this proves matching cost per request.
use oxide_shield::{Decision, Shield};
use std::time::Instant;

fn main() {
    let mut rules = String::new();
    for i in 0..50_000 {
        rules.push_str(&format!("||ads{i}.tracker{i}.example^\n"));
    }
    rules.push_str("||doubleclick.example^\n||googlesyndication.example^\n");
    let t = Instant::now();
    let shield = Shield::from_rules(&rules);
    println!("engine build (50k rules): {:?}", t.elapsed());

    // 1,000 requests: 40% ad/tracker, 60% first-party content
    let mut reqs: Vec<String> = Vec::new();
    for i in 0..400 {
        reqs.push(format!("https://ads{}.tracker{}.example/banner.js", i * 37 % 50_000, i * 37 % 50_000));
    }
    for i in 0..600 {
        reqs.push(format!("https://news.example/assets/chunk{i}.js"));
    }
    let rounds = 20;
    let t = Instant::now();
    let mut blocked = 0usize;
    for _ in 0..rounds {
        for u in &reqs {
            if shield.check(u, "https://news.example/article", "script") == Decision::Block {
                blocked += 1;
            }
        }
    }
    let elapsed = t.elapsed();
    let total = reqs.len() * rounds;
    println!("checks: {total}, blocked: {blocked} ({:.0}%)", blocked as f64 / total as f64 * 100.0);
    println!("total: {elapsed:?}, per-check: {:?}, checks/sec: {:.0}",
        elapsed / total as u32, total as f64 / elapsed.as_secs_f64());
}
