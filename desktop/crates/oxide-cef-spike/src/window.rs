//! Phase 0 CEF window spike (Linux/Xvfb first, Windows RDP next).
//!
//! One run proves, against a local test server (no external network):
//! 1. Alloy-style CEF windows render + navigate (standard/private/Tor).
//! 2. Shield interception in OnBeforeResourceLoad cancels an ad script
//!    on the page's own host (server must see zero /ad.js hits).
//! 3. Private context (empty cache_path = in-memory) does not see the
//!    standard context's cookie/localStorage on the same origin.
//! 4. Tor context (in-memory + per-context SOCKS5 proxy preference +
//!    WebRTC non-proxied UDP disabled) reaches the test host ONLY via
//!    the SOCKS5 endpoint. This is proxy plumbing proof, NOT a real
//!    Tor circuit — Arti integration is the next step.
//! 5. Media: VP9/Opus WebM plays; canPlayType/MSE/Widevine reported.
//!
//! Run twice with the same --profile dir: run 2 standard must see its
//! persisted cookie, private/Tor must still see none.

use cef::*;
use oxide_shield::{Decision, Shield};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct Stats {
    created: usize,
    load_ends: usize,
    blocked: Vec<String>,
    allowed: usize,
}

#[derive(Clone)]
struct Config {
    http_port: u16,
    socks_port: u16,
    profile: String,
    shield: Arc<Shield>,
    stats: Arc<Mutex<Stats>>,
}

fn s(u: CefStringUserfree) -> String {
    CefString::from(&u).to_string()
}

fn log(tag: &str, msg: String) {
    println!("OXIDE-{tag} {msg}");
    let _ = std::io::stdout().flush();
}

// ---------- handlers ----------

wrap_task! {
    struct QuitTask;
    impl Task {
        fn execute(&self) {
            log("CEF", "quit_message_loop".into());
            quit_message_loop();
        }
    }
}

wrap_resource_request_handler! {
    struct ShieldHandler {
        label: String,
        shield: Arc<Shield>,
        stats: Arc<Mutex<Stats>>,
    }
    impl ResourceRequestHandler {
        fn on_before_resource_load(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            request: Option<&mut Request>,
            _callback: Option<&mut Callback>,
        ) -> ReturnValue {
            let Some(request) = request else { return ReturnValue::CONTINUE };
            let url = s(request.url());
            let source = frame.map(|f| s(f.url())).unwrap_or_default();
            let rtype = match request.resource_type() {
                ResourceType::MAIN_FRAME => "document",
                ResourceType::SUB_FRAME => "sub_frame",
                ResourceType::SCRIPT => "script",
                ResourceType::IMAGE => "image",
                ResourceType::STYLESHEET => "stylesheet",
                ResourceType::MEDIA => "media",
                _ => "other",
            };
            if url.contains("/__done") {
                log("CEF", format!("done signal from {}", self.label));
                let mut task = QuitTask::new();
                post_delayed_task(ThreadId::UI, Some(&mut task), 800);
                return ReturnValue::CONTINUE;
            }
            let decision = self.shield.check(&url, &source, rtype);
            if rtype == "script" || rtype == "document" {
                log("RES", format!(
                    "[{}] {rtype} {decision:?} {url} src={source}",
                    self.label
                ));
            }
            match decision {
                Decision::Block => {
                    log("SHIELD", format!("BLOCK [{}] {rtype} {url}", self.label));
                    self.stats.lock().unwrap().blocked.push(url);
                    ReturnValue::CANCEL
                }
                Decision::Allow => {
                    self.stats.lock().unwrap().allowed += 1;
                    ReturnValue::CONTINUE
                }
            }
        }
    }
}

wrap_request_handler! {
    struct ReqHandler {
        label: String,
        shield: Arc<Shield>,
        stats: Arc<Mutex<Stats>>,
    }
    impl RequestHandler {
        fn resource_request_handler(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _request: Option<&mut Request>,
            _is_navigation: std::os::raw::c_int,
            _is_download: std::os::raw::c_int,
            _request_initiator: Option<&CefString>,
            _disable_default_handling: Option<&mut std::os::raw::c_int>,
        ) -> Option<ResourceRequestHandler> {
            Some(ShieldHandler::new(
                self.label.clone(),
                self.shield.clone(),
                self.stats.clone(),
            ))
        }
        fn on_render_process_terminated(
            &self,
            _browser: Option<&mut Browser>,
            status: TerminationStatus,
            error_code: std::os::raw::c_int,
            error_string: Option<&CefString>,
        ) {
            log("CEF", format!(
                "render terminated [{}] status={status:?} code={error_code} err={}",
                self.label,
                error_string.map(|s| s.to_string()).unwrap_or_default()
            ));
        }
    }
}

wrap_life_span_handler! {
    struct LifeHandler {
        label: String,
        stats: Arc<Mutex<Stats>>,
        cfg: Arc<Config>,
    }
    impl LifeSpanHandler {
        fn on_after_created(&self, browser: Option<&mut Browser>) {
            let id = browser.as_ref().map(|b| b.identifier()).unwrap_or(-1);
            self.stats.lock().unwrap().created += 1;
            log("CEF", format!("browser created [{}] id={id}", self.label));
            if self.label == "tor" {
                if let Some(browser) = browser {
                    if let Some(host) = browser.host() {
                        if let Some(ctx) = host.request_context() {
                            set_tor_prefs(&self.cfg, &ctx);
                        }
                    }
                    if let Some(frame) = browser.main_frame() {
                        frame.load_url(Some(&CefString::from(
                            format!("http://oxide.test:{}/page?ctx=tor", self.cfg.http_port)
                                .as_str(),
                        )));
                    }
                }
            }
        }
        fn on_before_close(&self, _browser: Option<&mut Browser>) {
            log("CEF", format!("browser closing [{}]", self.label));
        }
    }
}

wrap_load_handler! {
    struct LoadHandlerImpl {
        label: String,
        stats: Arc<Mutex<Stats>>,
    }
    impl LoadHandler {
        fn on_load_end(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            http_status_code: std::os::raw::c_int,
        ) {
            if let Some(frame) = frame {
                if frame.is_main() != 0 {
                    self.stats.lock().unwrap().load_ends += 1;
                    log("CEF", format!(
                        "load_end [{}] status={http_status_code} url={}",
                        self.label,
                        s(frame.url())
                    ));
                }
            }
        }
        fn on_load_error(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            error_code: Errorcode,
            error_text: Option<&CefString>,
            failed_url: Option<&CefString>,
        ) {
            log("CEF", format!(
                "load_error [{}] code={error_code:?} text={} url={} main={}",
                self.label,
                error_text.map(|t| t.to_string()).unwrap_or_default(),
                failed_url.map(|t| t.to_string()).unwrap_or_default(),
                frame.map(|f| f.is_main()).unwrap_or(0)
            ));
        }
    }
}

wrap_client! {
    struct SpikeClient {
        label: String,
        shield: Arc<Shield>,
        stats: Arc<Mutex<Stats>>,
        cfg: Arc<Config>,
    }
    impl Client {
        fn life_span_handler(&self) -> Option<LifeSpanHandler> {
            Some(LifeHandler::new(
                self.label.clone(),
                self.stats.clone(),
                self.cfg.clone(),
            ))
        }
        fn load_handler(&self) -> Option<LoadHandler> {
            Some(LoadHandlerImpl::new(self.label.clone(), self.stats.clone()))
        }
        fn request_handler(&self) -> Option<RequestHandler> {
            Some(ReqHandler::new(
                self.label.clone(),
                self.shield.clone(),
                self.stats.clone(),
            ))
        }
    }
}

fn set_pref(ctx: &RequestContext, name: &str, value: &mut Value) -> i32 {
    log("CTX", format!(
        "pref {name} has={} can_set={}",
        ctx.has_preference(Some(&CefString::from(name))),
        ctx.can_set_preference(Some(&CefString::from(name)))
    ));
    let ok = ctx.set_preference(Some(&CefString::from(name)), Some(value), None);
    log("CTX", format!("set_preference {name} -> {ok}"));
    ok
}

fn set_tor_prefs(cfg: &Config, ctx: &RequestContext) {
    let mut dict = dictionary_value_create().expect("proxy dict");
    dict.set_string(
        Some(&CefString::from("mode")),
        Some(&CefString::from("fixed_servers")),
    );
    dict.set_string(
        Some(&CefString::from("server")),
        Some(&CefString::from(
            format!("socks5://127.0.0.1:{}", cfg.socks_port).as_str(),
        )),
    );
    let mut proxy_val = value_create().expect("proxy value");
    log("CTX", format!(
        "dict size={} set_dictionary={} val_type={:?}",
        dict.size(),
        proxy_val.set_dictionary(Some(&mut dict)),
        proxy_val.get_type()
    ));
    set_pref(ctx, "proxy", &mut proxy_val);
    let mut webrtc_val = value_create().expect("webrtc value");
    webrtc_val.set_string(Some(&CefString::from("disable_non_proxied_udp")));
    set_pref(ctx, "webrtc.ip_handling_policy", &mut webrtc_val);
}

fn create_browser(cfg: &Config, label: &str, url: &str, x: i32, ctx: &mut RequestContext) {
    let window_info = WindowInfo {
        window_name: CefString::from(format!("Oxide Desktop spike - {label}").as_str()),
        bounds: Rect { x, y: 40, width: 1100, height: 760 },
        runtime_style: RuntimeStyle::ALLOY,
        ..Default::default()
    };
    let mut client = SpikeClient::new(
        label.into(),
        cfg.shield.clone(),
        cfg.stats.clone(),
        Arc::new(cfg.clone()),
    );
    let ok = browser_host_create_browser(
        Some(&window_info),
        Some(&mut client),
        Some(&CefString::from(url)),
        Some(&BrowserSettings::default()),
        None,
        Some(ctx),
    );
    log("CEF", format!("create_browser [{label}] url={url} -> {ok}"));
}

wrap_request_context_handler! {
    struct CtxHandler {
        cfg: Arc<Config>,
        label: String,
    }
    impl RequestContextHandler {
        fn on_request_context_initialized(
            &self,
            request_context: Option<&mut RequestContext>,
        ) {
            let Some(ctx) = request_context else { return };
            let cfg = &self.cfg;
            log("CTX", format!(
                "[{}] initialized cache_path={:?} is_global={}",
                self.label,
                s(ctx.cache_path()),
                ctx.is_global()
            ));
            // Tor starts at about:blank; proxy prefs are set in
            // on_after_created, then it navigates (set_preference in
            // on_request_context_initialized returned 0 in probes).
            let (url, x) = match self.label.as_str() {
                "private" => (
                    format!("http://127.0.0.1:{}/page?ctx=private", cfg.http_port),
                    80,
                ),
                "tor" => ("about:blank".to_string(), 140),
                _ => (
                    format!("http://127.0.0.1:{}/page?ctx=standard", cfg.http_port),
                    20,
                ),
            };
            create_browser(cfg, &self.label, &url, x, ctx);
        }
    }
}

wrap_browser_process_handler! {
    struct BrowserHandler {
        cfg: Arc<Config>,
    }
    impl BrowserProcessHandler {
        fn on_context_initialized(&self) {
            let cfg = &self.cfg;
            log("CEF", "context initialized; creating contexts".into());
            // Standard: persistent cache. Private/Tor: empty cache_path
            // = in-memory, nothing to disk. Browsers are created from
            // each context's on_request_context_initialized.
            let std_settings = RequestContextSettings {
                cache_path: CefString::from(format!("{}/standard", cfg.profile).as_str()),
                persist_session_cookies: 1,
                ..Default::default()
            };
            let mut std_h = CtxHandler::new(cfg.clone(), "standard".into());
            let std_ctx = request_context_create_context(Some(&std_settings), Some(&mut std_h));
            let mut priv_h = CtxHandler::new(cfg.clone(), "private".into());
            let priv_ctx = request_context_create_context(
                Some(&RequestContextSettings::default()),
                Some(&mut priv_h),
            );
            // Tor: set_preference returns 0 on every context probed
            // (in-memory + disk, can_set=1). Workaround under test:
            // ephemeral cache dir wiped at startup + seeded Preferences.
            let tor_dir = format!("{}/tor-ephemeral", cfg.profile);
            std::fs::create_dir_all(&tor_dir).ok();
            let prefs = format!(
                "{{\"proxy\":{{\"mode\":\"fixed_servers\",\"server\":\"socks5://127.0.0.1:{}\"}},\"webrtc\":{{\"ip_handling_policy\":\"disable_non_proxied_udp\"}}}}",
                cfg.socks_port
            );
            std::fs::write(format!("{tor_dir}/Preferences"), &prefs).ok();
            log("CTX", format!("seeded tor Preferences: {prefs}"));
            let tor_settings = RequestContextSettings {
                cache_path: CefString::from(tor_dir.as_str()),
                ..Default::default()
            };
            let mut tor_h = CtxHandler::new(cfg.clone(), "tor".into());
            let tor_ctx = request_context_create_context(Some(&tor_settings), Some(&mut tor_h));
            log("CTX", format!(
                "created standard={} private={} tor={}",
                std_ctx.is_some(),
                priv_ctx.is_some(),
                tor_ctx.is_some()
            ));
            std::mem::forget((std_ctx, priv_ctx, tor_ctx));
        }
    }
}

wrap_app! {
    struct SpikeApp {
        cfg: Arc<Config>,
    }
    impl App {
        fn on_before_command_line_processing(
            &self,
            _process_type: Option<&CefString>,
            command_line: Option<&mut CommandLine>,
        ) {
            if let Some(cl) = command_line {
                for sw in [
                    "no-sandbox",
                    "disable-gpu",
                    "disable-dev-shm-usage",
                    "autoplay-policy=no-user-gesture-required",
                    "no-first-run",
                    "disable-extensions",
                    // Observed in spike: tor context tried
                    // www.google.com / redirector.gvt1.com (variations /
                    // component update). Oxide ships none of this.
                    "disable-background-networking",
                    "disable-component-update",
                    "disable-domain-reliability",
                    "disable-sync",
                    "no-pings",
                    "metrics-recording-only",
                    "disable-features=Translate,MediaRouter,OptimizationHints",
                ] {
                    cl.append_switch(Some(&CefString::from(sw)));
                }
            }
        }
        fn browser_process_handler(&self) -> Option<BrowserProcessHandler> {
            Some(BrowserHandler::new(self.cfg.clone()))
        }
    }
}

// ---------- local test server ----------

fn page_html(ctx: &str) -> String {
    format!(
        r#"<!doctype html><title>Oxide spike {ctx}</title>
<body style="font-family:sans-serif;background:#171310;color:#f3e9dc">
<h1>Oxide Desktop spike — {ctx}</h1>
<script src="/ad.js"></script>
<script src="/good.js"></script>
<video id=v src="/test.webm" muted autoplay playsinline width="480"></video>
<pre id=out></pre>
<script>
const ctx = "{ctx}";
const report = (q) => fetch("/report?ctx=" + ctx + "&" + q).catch(()=>{{}});
async function main() {{
  if (ctx === "private") {{
    // Wait until standard has set its cookie, then prove we cannot see it.
    for (let i = 0; i < 50; i++) {{
      const s = await (await fetch("/state")).text();
      if (s.includes("std_set=1")) break;
      await new Promise(r => setTimeout(r, 200));
    }}
  }}
  const cookieBefore = document.cookie || "(none)";
  let lsBefore = "(none)";
  try {{ lsBefore = localStorage.getItem("oxide_ls") || "(none)"; }} catch(e) {{ lsBefore = "err"; }}
  document.cookie = "oxide_ctx=" + ctx + "; path=/; max-age=86400";
  try {{ localStorage.setItem("oxide_ls", ctx); }} catch(e) {{}}
  document.getElementById("out").textContent =
    "ctx=" + ctx + " cookie_before=" + cookieBefore + " ls_before=" + lsBefore;
  await report("cookie_before=" + encodeURIComponent(cookieBefore) +
               "&ls_before=" + encodeURIComponent(lsBefore) +
               "&good=" + (window.__good ? 1 : 0) + "&ad_ran=" + (window.__ad ? 1 : 0));
  if (ctx === "standard") {{
    const v = document.getElementById("v");
    const types = {{
      webm_vp9_opus: v.canPlayType('video/webm; codecs="vp9, opus"'),
      webm_vp8_vorbis: v.canPlayType('video/webm; codecs="vp8, vorbis"'),
      mp4_h264_aac: v.canPlayType('video/mp4; codecs="avc1.640028, mp4a.40.2"'),
      mse: typeof MediaSource !== "undefined" ? "yes" : "no",
      mse_h264: (typeof MediaSource !== "undefined" &&
        MediaSource.isTypeSupported('video/mp4; codecs="avc1.640028"')) ? "yes" : "no",
    }};
    await report("media_types=" + encodeURIComponent(JSON.stringify(types)));
    v.addEventListener("playing", () =>
      report("media=playing&readyState=" + v.readyState + "&dur=" + v.duration));
    v.addEventListener("error", () =>
      report("media=error&code=" + (v.error && v.error.code)), true);
    try {{ await v.play(); }} catch(e) {{ report("media=play_rejected&err=" + encodeURIComponent(e.name)); }}
    if (navigator.requestMediaKeySystemAccess) {{
      try {{
        await navigator.requestMediaKeySystemAccess("com.widevine.alpha",
          [{{initDataTypes:["cenc"], videoCapabilities:[{{contentType:'video/mp4; codecs="avc1.640028"'}}]}}]);
        report("widevine=available");
      }} catch(e) {{ report("widevine=unavailable"); }}
    }} else report("widevine=no_api");
  }}
  if (ctx === "private") {{
    setTimeout(() => fetch("/__done").catch(()=>{{}}), 6000);
  }}
}}
main();
</script></body>"#
    )
}

fn handle_http(mut stream: TcpStream, state: Arc<Mutex<bool>>, media: Arc<Vec<u8>>) {
    let mut buf = [0u8; 8192];
    let n = stream.read(&mut buf).unwrap_or(0);
    let req = String::from_utf8_lossy(&buf[..n]).to_string();
    let path = req.split_whitespace().nth(1).unwrap_or("/").to_string();
    let (status, ctype, body): (&str, &str, Vec<u8>) = if path.starts_with("/page") {
        let ctx = if path.contains("ctx=private") {
            "private"
        } else if path.contains("ctx=tor") {
            "tor"
        } else {
            "standard"
        };
        ("200 OK", "text/html", page_html(ctx).into_bytes())
    } else if path.starts_with("/ad.js") {
        log("SERVER", "AD.JS HIT — SHIELD FAILED".into());
        ("200 OK", "text/javascript", b"window.__ad=1;".to_vec())
    } else if path.starts_with("/good.js") {
        ("200 OK", "text/javascript", b"window.__good=1;".to_vec())
    } else if path.starts_with("/test.webm") {
        // Minimal Range support for the media element.
        if let Some(range) = req.lines().find(|l| l.to_lowercase().starts_with("range:")) {
            let spec = range.split('=').nth(1).unwrap_or("0-").trim();
            let start: usize = spec.split('-').next().and_then(|s| s.parse().ok()).unwrap_or(0);
            let end = media.len().saturating_sub(1);
            let slice = media[start.min(end)..=end].to_vec();
            let head = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Type: video/webm\r\nContent-Range: bytes {start}-{end}/{}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
                media.len(),
                slice.len()
            );
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&slice);
            log("SERVER", format!("GET {path} range {start}-{end}"));
            return;
        }
        ("200 OK", "video/webm", (*media).clone())
    } else if path.starts_with("/state") {
        let v = if *state.lock().unwrap() { "std_set=1" } else { "std_set=0" };
        ("200 OK", "text/plain", v.as_bytes().to_vec())
    } else if path.starts_with("/report") {
        if path.contains("ctx=standard") && path.contains("cookie_before") {
            *state.lock().unwrap() = true;
        }
        log("REPORT", path.clone());
        ("204 No Content", "text/plain", Vec::new())
    } else if path.starts_with("/__done") {
        log("SERVER", "done".into());
        ("204 No Content", "text/plain", Vec::new())
    } else {
        ("404 Not Found", "text/plain", b"nope".to_vec())
    };
    log("SERVER", format!("GET {path} -> {status}"));
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&body);
}

// ---------- minimal SOCKS5 (Tor-context plumbing proof) ----------

fn handle_socks(mut stream: TcpStream, http_port: u16) {
    let mut buf = [0u8; 512];
    // greeting: VER NMETHODS METHODS...
    if stream.read_exact(&mut buf[..2]).is_err() {
        return;
    }
    let nmethods = buf[1] as usize;
    if stream.read_exact(&mut buf[..nmethods]).is_err() {
        return;
    }
    if stream.write_all(&[5, 0]).is_err() {
        return; // no-auth
    }
    // request: VER CMD RSV ATYP ...
    if stream.read_exact(&mut buf[..4]).is_err() {
        return;
    }
    let (cmd, atyp) = (buf[1], buf[3]);
    let host = match atyp {
        1 => {
            if stream.read_exact(&mut buf[..4]).is_err() {
                return;
            }
            format!("{}.{}.{}.{}", buf[0], buf[1], buf[2], buf[3])
        }
        3 => {
            if stream.read_exact(&mut buf[..1]).is_err() {
                return;
            }
            let len = buf[0] as usize;
            if stream.read_exact(&mut buf[..len]).is_err() {
                return;
            }
            String::from_utf8_lossy(&buf[..len]).to_string()
        }
        _ => return,
    };
    if stream.read_exact(&mut buf[..2]).is_err() {
        return;
    }
    let port = u16::from_be_bytes([buf[0], buf[1]]);
    log("SOCKS", format!("CONNECT cmd={cmd} {host}:{port}"));
    // Fail-closed: only the spike host, mapped to the local test server.
    if cmd != 1 || host != "oxide.test" {
        let _ = stream.write_all(&[5, 2, 0, 1, 0, 0, 0, 0, 0, 0]);
        log("SOCKS", format!("REFUSED {host}:{port}"));
        return;
    }
    let upstream = TcpStream::connect(("127.0.0.1", http_port));
    match upstream {
        Ok(mut up) => {
            let _ = stream.write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 0]);
            let mut a = stream.try_clone().unwrap();
            let mut b = up.try_clone().unwrap();
            let t = std::thread::spawn(move || {
                let _ = std::io::copy(&mut a, &mut up);
                let _ = up.shutdown(std::net::Shutdown::Write);
            });
            let _ = std::io::copy(&mut b, &mut stream);
            let _ = stream.shutdown(std::net::Shutdown::Write);
            let _ = t.join();
        }
        Err(e) => {
            let _ = stream.write_all(&[5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
            log("SOCKS", format!("upstream failed: {e}"));
        }
    }
}

// ---------- entry ----------

pub fn run(profile: String) -> i32 {
    // Registers the CEF API version; without it libcef FATALs with
    // "CefApp_0_CToCpp called with invalid version -1".
    let _ = api_hash(sys::CEF_API_VERSION_LAST, 0);
    let args = args::Args::new();
    let shield = Arc::new(Shield::from_rules(
        "||ads.example.com^\n/ad.js$script,domain=127.0.0.1|oxide.test\n",
    ));
    let cfg = Arc::new(Config {
        http_port: 0, // filled below before CEF init (browser process only)
        socks_port: 0,
        profile,
        shield,
        stats: Arc::new(Mutex::new(Stats::default())),
    });
    let mut app = SpikeApp::new(cfg.clone());

    // Subprocesses (renderer/GPU/...) re-exec this binary; hand them to CEF.
    let code = execute_process(Some(args.as_main_args()), Some(&mut app), std::ptr::null_mut());
    if code >= 0 {
        return code;
    }

    // Browser process: start local servers, then rebuild config with ports.
    let media_path = std::env::var("OXIDE_MEDIA")
        .unwrap_or_else(|_| "spikes/media/test.webm".into());
    let media = Arc::new(std::fs::read(&media_path).unwrap_or_else(|e| {
        log("SERVER", format!("media read {media_path} failed: {e}"));
        Vec::new()
    }));
    log("SERVER", format!("media {media_path} {} bytes", media.len()));

    let http = TcpListener::bind("127.0.0.1:18080").expect("http bind 18080");
    let http_port = http.local_addr().unwrap().port();
    let socks = TcpListener::bind("127.0.0.1:19050").expect("socks bind 19050");
    let socks_port = socks.local_addr().unwrap().port();
    log("SERVER", format!("http=127.0.0.1:{http_port} socks5=127.0.0.1:{socks_port}"));

    let state = Arc::new(Mutex::new(false));
    std::thread::spawn(move || {
        for stream in http.incoming().flatten() {
            let (state, media) = (state.clone(), media.clone());
            std::thread::spawn(move || handle_http(stream, state, media));
        }
    });
    std::thread::spawn(move || {
        for stream in socks.incoming().flatten() {
            std::thread::spawn(move || handle_socks(stream, http_port));
        }
    });

    let cfg = Arc::new(Config {
        http_port,
        socks_port,
        profile: cfg.profile.clone(),
        shield: cfg.shield.clone(),
        stats: cfg.stats.clone(),
    });
    let mut app = SpikeApp::new(cfg.clone());

    std::fs::remove_dir_all(format!("{}/tor-ephemeral", cfg.profile)).ok();
    std::fs::create_dir_all(format!("{}/global", cfg.profile)).ok();
    std::fs::create_dir_all(format!("{}/standard", cfg.profile)).ok();
    let settings = Settings {
        no_sandbox: 1,
        root_cache_path: CefString::from(cfg.profile.as_str()),
        cache_path: CefString::from(format!("{}/global", cfg.profile).as_str()),
        log_severity: LogSeverity::WARNING,
        ..Default::default()
    };
    let ok = initialize(
        Some(args.as_main_args()),
        Some(&settings),
        Some(&mut app),
        std::ptr::null_mut(),
    );
    log("CEF", format!("initialize -> {ok}"));
    if ok == 0 {
        return 1;
    }
    // Watchdog: never hang a spike run forever.
    let mut quit = QuitTask::new();
    post_delayed_task(ThreadId::UI, Some(&mut quit), 45_000);
    run_message_loop();
    shutdown();
    let stats = cfg.stats.lock().unwrap();
    log("RESULT", format!(
        "created={} load_ends={} blocked={} allowed={} blocked_urls={:?}",
        stats.created,
        stats.load_ends,
        stats.blocked.len(),
        stats.allowed,
        stats.blocked
    ));
    0
}
