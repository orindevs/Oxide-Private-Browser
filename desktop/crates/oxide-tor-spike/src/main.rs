//! Phase 0 Arti Tor spike for Oxide Desktop.
//!
//! Proves, on Linux, that Arti (Rust Tor) can:
//!   1. bootstrap against the real Tor network,
//!   2. fetch a clearnet page through a circuit (exit IP != direct IP),
//!   3. open a stream to a v3 .onion service, and
//!   4. expose a loopback SOCKS5 endpoint (`127.0.0.1:19051`) that the CEF
//!      Tor request context can use — the plumbing for that was proven with
//!      a fake SOCKS server in the window spike (docs/PHASE0.md, Tor section).
//!
//! Usage (from repo root, after `. scripts/env.sh`):
//!   oxide-tor-spike [--fresh] [--state-dir DIR] [--timeout-secs N]
//!                   [--clearnet] [--onion] [--socks [--self-test]
//!                   [--exit-after-self-test]] [--proxy-from-env]
//! `--proxy-from-env` routes guard connections through the environment's
//! HTTP CONNECT proxy (sandbox egress workaround; unused on user machines).
//! In this sandbox also set ARTI_FS_DISABLE_PERMISSION_CHECKS=1: $HOME is
//! group-writable, which Arti's fs-mistrust rightly refuses for state dirs.
//! With no mode flag it runs clearnet + onion + socks self-test, then exits.
//! `--socks` alone serves until Ctrl-C (the CEF integration shape).

mod socks;

use anyhow::{bail, Context, Result};
use arti_client::config::TorClientConfigBuilder;
use arti_client::TorClient;
use futures::io::{AsyncReadExt, AsyncWriteExt};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Arti client on the preferred (tokio+rustls) runtime.
pub type OxideTorClient = TorClient<tor_rtcompat::PreferredRuntime>;

const DDG_ONION: &str =
    "duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion";

struct Args {
    fresh: bool,
    state_dir: PathBuf,
    timeout: Duration,
    clearnet: bool,
    onion: bool,
    socks: bool,
    proxy_from_env: bool,
    self_test: bool,
    exit_after_self_test: bool,
}

fn parse_args() -> Result<Args> {
    let mut args = Args {
        fresh: false,
        state_dir: default_state_dir(),
        timeout: Duration::from_secs(180),
        clearnet: false,
        onion: false,
        socks: false,
        proxy_from_env: false,
        self_test: false,
        exit_after_self_test: false,
    };
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--fresh" => args.fresh = true,
            "--clearnet" => args.clearnet = true,
            "--onion" => args.onion = true,
            "--socks" => args.socks = true,
            "--proxy-from-env" => args.proxy_from_env = true,
            "--self-test" => args.self_test = true,
            "--exit-after-self-test" => args.exit_after_self_test = true,
            "--state-dir" => {
                args.state_dir = PathBuf::from(it.next().context("--state-dir needs a path")?)
            }
            "--timeout-secs" => {
                let v: u64 = it
                    .next()
                    .context("--timeout-secs needs a value")?
                    .parse()
                    .context("--timeout-secs must be a number")?;
                args.timeout = Duration::from_secs(v);
            }
            "--help" | "-h" => {
                println!(
                    "oxide-tor-spike [--fresh] [--state-dir DIR] [--timeout-secs N]\n\
                     \x20               [--clearnet] [--onion]\n\
                     \x20               [--socks [--self-test] [--exit-after-self-test]]\n\
                     No mode flag = clearnet + onion + socks self-test, then exit."
                );
                std::process::exit(0);
            }
            other => bail!("unknown argument {other} (try --help)"),
        }
    }
    if !args.clearnet && !args.onion && !args.socks {
        // Default: prove everything, then exit.
        args.clearnet = true;
        args.onion = true;
        args.socks = true;
        args.self_test = true;
        args.exit_after_self_test = true;
    }
    if args.self_test {
        args.socks = true;
    }
    Ok(args)
}

fn default_state_dir() -> PathBuf {
    // Ephemeral spike state under target/ (gitignored build output), never
    // the user's real Arti directory. Honour CARGO_TARGET_DIR from env.sh.
    match std::env::var_os("CARGO_TARGET_DIR") {
        Some(dir) => PathBuf::from(dir).join("arti-state"),
        None => PathBuf::from("target/arti-state"),
    }
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_max_level(tracing_subscriber::filter::LevelFilter::WARN)
        .with_target(false)
        .init();
    // Arti/rustls: pick the crypto provider explicitly, else bootstrap panics.
    // ring is deprecated by rustls for lacking post-quantum key exchange;
    // Phase 1 should evaluate the aws-lc-rs provider instead.
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    let args = parse_args()?;
    println!(
        "OXIDE-TOR start arti-client=0.49.0 state_dir={} fresh={} timeout={}s",
        args.state_dir.display(),
        args.fresh,
        args.timeout.as_secs()
    );

    if args.fresh && args.state_dir.exists() {
        std::fs::remove_dir_all(&args.state_dir)
            .with_context(|| format!("wiping {}", args.state_dir.display()))?;
        println!("OXIDE-TOR wiped state dir (--fresh)");
    }
    let state = args.state_dir.join("state");
    let cache = args.state_dir.join("cache");
    for dir in [&state, &cache] {
        std::fs::create_dir_all(dir)
            .with_context(|| format!("creating {}", dir.display()))?;
        restrict_permissions(dir);
    }

    let mut builder = TorClientConfigBuilder::from_directories(&state, &cache);
    if args.proxy_from_env {
        // Sandbox egress is SNI-filtered/fake-IP: direct TLS to Tor relays is
        // reset/times out, but the sandbox HTTP proxy CONNECTs to relay IPs.
        // On a user machine Arti connects to guards directly and this flag is
        // unused. Credentials come from the environment and are never logged.
        let proxy = proxy_from_env()?;
        println!("OXIDE-TOR outbound proxy from env enabled (credentials redacted)");
        builder.channel().outbound_proxy(Some(proxy));
    }
    let config = builder
        .build()
        .context("building TorClientConfig with spike dirs")?;

    println!("OXIDE-TOR bootstrapping (directory consensus + guard selection)...");
    let started = Instant::now();
    let tor: Arc<OxideTorClient> = tokio::time::timeout(
        args.timeout,
        TorClient::create_bootstrapped(config),
    )
    .await
    .map_err(|_| {
        anyhow::anyhow!(
            "bootstrap timed out after {}s (sandbox egress to Tor relays/directory authorities may be blocked)",
            args.timeout.as_secs()
        )
    })?
    .context("Arti bootstrap failed")?;
    println!(
        "OXIDE-TOR bootstrap OK in {:.1}s",
        started.elapsed().as_secs_f64()
    );

    let mut failures = 0;

    if args.clearnet {
        match clearnet_check(&tor).await {
            Ok(ip) => println!("OXIDE-TOR clearnet OK exit_ip={ip}"),
            Err(e) => {
                failures += 1;
                eprintln!("OXIDE-TOR clearnet FAILED: {e:#}");
            }
        }
    }

    if args.onion {
        match onion_check(&tor).await {
            Ok(()) => println!("OXIDE-TOR onion OK host={DDG_ONION} port=443 stream-open"),
            Err(e) => {
                failures += 1;
                eprintln!("OXIDE-TOR onion FAILED: {e:#}");
            }
        }
    }

    if args.socks {
        let server = tokio::spawn(socks::serve(Arc::clone(&tor), socks::SOCKS_ADDR));
        // Give the listener a moment to bind before the self-test dials it.
        tokio::time::sleep(Duration::from_millis(300)).await;
        if server.is_finished() {
            failures += 1;
            eprintln!("OXIDE-TOR socks FAILED: server exited early (bind error?)");
        } else if args.self_test {
            match socks::self_test(socks::SOCKS_ADDR).await {
                Ok(ip) => println!(
                    "OXIDE-TOR socks self-test OK via {} exit_ip={ip}",
                    socks::SOCKS_ADDR
                ),
                Err(e) => {
                    failures += 1;
                    eprintln!("OXIDE-TOR socks self-test FAILED: {e:#}");
                }
            }
            if args.exit_after_self_test {
                server.abort();
            } else {
                println!("OXIDE-TOR socks serving (Ctrl-C to stop)");
                let _ = server.await;
            }
        } else {
            println!("OXIDE-TOR socks serving (Ctrl-C to stop)");
            let _ = server.await;
        }
    }

    if failures > 0 {
        bail!("{failures} check(s) failed");
    }
    println!("OXIDE-TOR all requested checks passed");
    Ok(())
}

/// Fetch http://api.ipify.org/ through Tor; the body is the exit relay's IP.
async fn clearnet_check(tor: &Arc<OxideTorClient>) -> Result<String> {
    println!("OXIDE-TOR clearnet connecting api.ipify.org:80 via Tor...");
    let started = Instant::now();
    let mut stream = tokio::time::timeout(
        Duration::from_secs(60),
        tor.connect(("api.ipify.org", 80)),
    )
    .await
    .context("clearnet connect timed out after 60s")?
    .context("clearnet tor connect failed")?;
    println!(
        "OXIDE-TOR clearnet stream open in {:.1}s, sending HTTP request",
        started.elapsed().as_secs_f64()
    );
    stream
        .write_all(b"GET / HTTP/1.0\r\nHost: api.ipify.org\r\nConnection: close\r\n\r\n")
        .await
        .context("clearnet write")?;
    stream.flush().await.context("clearnet flush")?;
    let mut buf = Vec::new();
    tokio::time::timeout(Duration::from_secs(60), stream.read_to_end(&mut buf))
        .await
        .context("clearnet read timed out after 60s")?
        .context("clearnet read")?;
    let text = String::from_utf8_lossy(&buf);
    let status = text.lines().next().unwrap_or("").to_owned();
    let ip = text
        .split("\r\n\r\n")
        .nth(1)
        .unwrap_or("")
        .trim()
        .to_owned();
    println!("OXIDE-TOR clearnet response status={status:?} body={ip:?}");
    if ip.is_empty() {
        bail!("empty exit-IP body; raw response: {text:?}");
    }
    Ok(ip)
}

/// Stream-open proof to a v3 onion service. No TLS validation here: a
/// successful connect means descriptor fetch + rendezvous circuit worked;
/// CEF/Chromium does the real TLS handshake over the SOCKS endpoint.
async fn onion_check(tor: &Arc<OxideTorClient>) -> Result<()> {
    println!("OXIDE-TOR onion connecting {DDG_ONION}:443 via Tor...");
    let started = Instant::now();
    let mut stream = tokio::time::timeout(
        Duration::from_secs(120),
        tor.connect((DDG_ONION, 443)),
    )
    .await
    .context("onion connect timed out after 120s")?
    .context("onion tor connect failed")?;
    println!(
        "OXIDE-TOR onion stream open in {:.1}s",
        started.elapsed().as_secs_f64()
    );
    // Send a TLS ClientHello-ish probe? No — arbitrary bytes would just get
    // the connection dropped by the real TLS server. Stream-open is the
    // proof; close cleanly.
    stream.close().await.ok();
    Ok(())
}

/// Build Arti's outbound-proxy config from `HTTPS_PROXY`/`https_proxy`/
/// `ALL_PROXY`. Arti requires the proxy host to be an IP literal, so a
/// hostname is resolved first. The URI (which may embed credentials) is
/// never printed; parse errors are replaced with a redacted message.
fn proxy_from_env() -> Result<tor_chanmgr::ProxyProtocol> {
    use std::net::ToSocketAddrs;
    use std::str::FromStr;
    let uri = ["HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"]
        .iter()
        .find_map(|k| std::env::var(k).ok().filter(|v| !v.is_empty()))
        .context("--proxy-from-env: no HTTPS_PROXY/https_proxy/ALL_PROXY in environment")?;
    let (scheme, rest) = uri
        .split_once("://")
        .context("--proxy-from-env: proxy URI has no scheme (redacted)")?;
    let (userinfo, hostport) = match rest.rsplit_once('@') {
        Some((u, h)) => (Some(u), h),
        None => (None, rest),
    };
    let hostport = hostport.trim_end_matches('/');
    // Resolve host:port to an IP:port (handles bracketed IPv6 as-is).
    let resolved = hostport
        .to_socket_addrs()
        .ok()
        .and_then(|mut it| it.next())
        .context("--proxy-from-env: cannot resolve proxy host (redacted)")?;
    let ip_port = match resolved.ip() {
        std::net::IpAddr::V6(v6) => format!("[{v6}]:{}", resolved.port()),
        std::net::IpAddr::V4(v4) => format!("{v4}:{}", resolved.port()),
    };
    let rewritten = match userinfo {
        Some(u) => format!("{scheme}://{u}@{ip_port}"),
        None => format!("{scheme}://{ip_port}"),
    };
    tor_chanmgr::ProxyProtocol::from_str(&rewritten)
        .map_err(|_| anyhow::anyhow!("--proxy-from-env: Arti rejected proxy URI (redacted)"))
}

#[cfg(unix)]
fn restrict_permissions(dir: &std::path::Path) {
    use std::os::unix::fs::PermissionsExt;
    // Arti's fs-mistrust refuses state/cache dirs other users can read.
    let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700));
    if let Some(parent) = dir.parent() {
        let _ = std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700));
    }
}

#[cfg(not(unix))]
fn restrict_permissions(_dir: &std::path::Path) {}
