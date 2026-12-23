//! Phase 0 Chrome-extensions spike (Linux/Xvfb first, Windows RDP next).
//!
//! Question: do MV3 extensions work in CEF 158 when the browser window
//! uses the Chrome runtime style? There is no CefExtension API in the
//! CEF 158 headers (checked: include/ has no cef_extension*.h; the only
//! "extension" entry points are V8 extensions and resource IDs), and the
//! Alloy extension API was removed in M128. The supported path is:
//!   * native-hosted window, WindowInfo.runtime_style = CHROME,
//!     CefBrowserHost::CreateBrowser (cef_types_runtime.h: windowed
//!     rendering with a default window can configure the style via
//!     CefWindowInfo.runtime_style; no CefWindow/CefBrowserView needed),
//!   * global request context (Settings.cache_path = <profile>/Default)
//!     so the browser belongs to the default Chrome profile that owns
//!     extension state,
//!   * unpacked extension via Chromium switches --load-extension=<abs>
//!     + --disable-extensions-except=<abs>, and crucially NO
//!     --disable-extensions switch (window.rs appends it; this mode
//!     must not, in any process — see subprocess routing below).
//!
//! Subprocess routing: CEF subprocesses re-exec this binary with
//! --type=... and without --extensions. main.rs routes on the marker
//! switch --oxide-extensions, which OnBeforeChildProcessLaunch appends
//! to every child command line. Without that, children would fall into
//! window mode and append --disable-extensions to renderer processes.
//!
//! One run: Chrome-style window -> local test page (content script must
//! inject marker + bump chrome.storage counter) -> chrome://extensions
//! -> chrome-extension://<id>/popup.html -> .../options.html -> quit.
//! Popup/options are loaded by direct navigation, NOT by clicking the
//! toolbar action (no synthetic click in this spike; see README).
//! Run twice with the same --profile: run 2 counter must be run 1 + 1
//! (storage persistence). Note --load-extension itself is re-applied
//! every run; it does not prove Web Store/CRX install persistence.
//!
//! Watchdog quits after ~30 s regardless; OXIDE-EXT RESULT summarises.

use cef::*;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};

pub const MARKER_SWITCH: &str = "oxide-extensions";
const HTTP_PORT: u16 = 18081; // fixture background.js hard-codes this

#[derive(Default)]
struct State {
    created: usize,
    load_ends: Vec<String>,
    reports: Vec<String>,
    consoles: Vec<String>,
    ext_id: Option<String>,
    stage: u8,
    browser: Option<Browser>,
    browsers: Vec<Browser>,
    closed: usize,
    quitting: bool,
}

struct Config {
    profile: String,
    ext_dir: String,
    state: Arc<Mutex<State>>,
}

fn s(u: CefStringUserfree) -> String {
    CefString::from(&u).to_string()
}

fn log(msg: String) {
    println!("OXIDE-EXT {msg}");
    let _ = std::io::stdout().flush();
}

// ---------- tasks ----------

wrap_task! {
    struct ForceQuitTask;
    impl Task {
        fn execute(&self) {
            log("quit_message_loop".into());
            quit_message_loop();
        }
    }
}

wrap_task! {
    struct QuitTask {
        cfg: Arc<Config>,
    }
    impl Task {
        fn execute(&self) {
            // Chrome-style: quit_message_loop alone hangs in shutdown
            // while Chrome windows are open (observed: 40 s hang, killed
            // by script timeout). Close every browser first, quit when
            // on_before_close has fired for all of them (force after 4 s).
            let browsers = {
                let mut st = self.cfg.state.lock().unwrap();
                if st.quitting {
                    return;
                }
                st.quitting = true;
                st.browsers.clone()
            };
            log(format!("closing {} browser(s) before quit", browsers.len()));
            for b in &browsers {
                if let Some(host) = b.host() {
                    host.close_browser(1);
                }
            }
            let mut force = ForceQuitTask::new();
            post_delayed_task(ThreadId::UI, Some(&mut force), 4_000);
        }
    }
}

wrap_task! {
    struct NavigateTask {
        cfg: Arc<Config>,
        url: String,
    }
    impl Task {
        fn execute(&self) {
            let browser = self.cfg.state.lock().unwrap().browser.clone();
            match browser {
                Some(b) => {
                    log(format!("navigate -> {}", self.url));
                    if let Some(frame) = b.main_frame() {
                        frame.load_url(Some(&CefString::from(self.url.as_str())));
                    }
                }
                None => log(format!("navigate {} skipped: no browser", self.url)),
            }
        }
    }
}

fn navigate_later(cfg: &Arc<Config>, url: String, delay_ms: i64) {
    let mut task = NavigateTask::new(cfg.clone(), url);
    post_delayed_task(ThreadId::UI, Some(&mut task), delay_ms);
}

fn quit_later(cfg: &Arc<Config>, delay_ms: i64) {
    let mut task = QuitTask::new(cfg.clone());
    post_delayed_task(ThreadId::UI, Some(&mut task), delay_ms);
}

fn screenshot(tag: &str) {
    // Optional evidence: OXIDE_EXT_SCREENSHOT=<path prefix>; needs
    // ffmpeg x11grab under Xvfb. Failure is logged, never fatal.
    let Ok(prefix) = std::env::var("OXIDE_EXT_SCREENSHOT") else { return };
    let display = std::env::var("DISPLAY").unwrap_or_else(|_| ":99".into());
    let path = format!("{prefix}-{tag}.png");
    match std::process::Command::new("ffmpeg")
        .args([
            "-y", "-loglevel", "error", "-f", "x11grab",
            "-video_size", "1400x900", "-i", &display,
            "-frames:v", "1", &path,
        ])
        .status()
    {
        Ok(st) => log(format!("screenshot {path} status={st}")),
        Err(e) => log(format!("screenshot {path} failed: {e}")),
    }
}

// ---------- handlers ----------

wrap_life_span_handler! {
    struct LifeHandler {
        cfg: Arc<Config>,
    }
    impl LifeSpanHandler {
        fn on_before_popup(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _popup_id: std::os::raw::c_int,
            target_url: Option<&CefString>,
            _target_frame_name: Option<&CefString>,
            target_disposition: WindowOpenDisposition,
            _user_gesture: std::os::raw::c_int,
            _popup_features: Option<&PopupFeatures>,
            _window_info: Option<&mut WindowInfo>,
            _client: Option<&mut Option<Client>>,
            _settings: Option<&mut BrowserSettings>,
            _extra_info: Option<&mut Option<DictionaryValue>>,
            _no_javascript_access: Option<&mut std::os::raw::c_int>,
        ) -> std::os::raw::c_int {
            log(format!(
                "on_before_popup disposition={target_disposition:?} url={}",
                target_url.map(|u| u.to_string()).unwrap_or_default()
            ));
            0 // allow default (Chrome UI popup for Chrome-style parent)
        }
        fn on_after_created(&self, browser: Option<&mut Browser>) {
            let (id, style) = match browser.as_ref() {
                Some(b) => (
                    b.identifier(),
                    b.host().map(|h| format!("{:?}", h.runtime_style()))
                        .unwrap_or_else(|| "?".into()),
                ),
                None => (-1, "?".into()),
            };
            let mut st = self.cfg.state.lock().unwrap();
            st.created += 1;
            if let Some(b) = browser {
                if st.browser.is_none() {
                    st.browser = Some(b.clone());
                }
                st.browsers.push(b.clone());
            }
            log(format!("browser created id={id} runtime_style={style}"));
        }
        fn on_before_close(&self, browser: Option<&mut Browser>) {
            let (closed, total, quitting) = {
                let mut st = self.cfg.state.lock().unwrap();
                st.closed += 1;
                (st.closed, st.browsers.len(), st.quitting)
            };
            log(format!(
                "browser closing id={} closed={closed}/{total}",
                browser.as_ref().map(|b| b.identifier()).unwrap_or(-1)
            ));
            if quitting && closed >= total {
                let mut force = ForceQuitTask::new();
                post_delayed_task(ThreadId::UI, Some(&mut force), 500);
            }
        }
    }
}

wrap_load_handler! {
    struct LoadHandlerImpl {
        cfg: Arc<Config>,
    }
    impl LoadHandler {
        fn on_load_end(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            http_status_code: std::os::raw::c_int,
        ) {
            let Some(frame) = frame else { return };
            if frame.is_main() == 0 {
                return;
            }
            let url = s(frame.url());
            log(format!("load_end status={http_status_code} url={url}"));
            let stage = {
                let mut st = self.cfg.state.lock().unwrap();
                st.load_ends.push(url.clone());
                st.stage
            };
            // Sequential tour; each step waits so async extension work
            // (storage, service worker, reports) can land first.
            if stage == 0 && url.contains("/page") {
                self.cfg.state.lock().unwrap().stage = 1;
                navigate_later(&self.cfg, "chrome://extensions".into(), 5_000);
            } else if stage == 1 && url.starts_with("chrome://extensions") {
                self.cfg.state.lock().unwrap().stage = 2;
                screenshot("chrome-extensions");
                let ext_id = self.cfg.state.lock().unwrap().ext_id.clone();
                match ext_id {
                    Some(id) => navigate_later(
                        &self.cfg,
                        format!("chrome-extension://{id}/popup.html"),
                        3_000,
                    ),
                    None => {
                        log("no ext id from reports; skipping popup/options".into());
                        quit_later(&self.cfg, 2_000);
                    }
                }
            } else if stage == 2 && url.contains("/popup.html") {
                self.cfg.state.lock().unwrap().stage = 3;
                let ext_id = self.cfg.state.lock().unwrap().ext_id.clone();
                if let Some(id) = ext_id {
                    navigate_later(
                        &self.cfg,
                        format!("chrome-extension://{id}/options.html"),
                        2_500,
                    );
                } else {
                    quit_later(&self.cfg, 1_500);
                }
            } else if stage == 3 && url.contains("/options.html") {
                self.cfg.state.lock().unwrap().stage = 4;
                screenshot("options");
                quit_later(&self.cfg, 2_500);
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
            log(format!(
                "load_error code={error_code:?} text={} url={} main={}",
                error_text.map(|t| t.to_string()).unwrap_or_default(),
                failed_url.map(|t| t.to_string()).unwrap_or_default(),
                frame.map(|f| f.is_main()).unwrap_or(0)
            ));
        }
    }
}

wrap_display_handler! {
    struct DisplayHandlerImpl {
        cfg: Arc<Config>,
    }
    impl DisplayHandler {
        fn on_address_change(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            url: Option<&CefString>,
        ) {
            if frame.map(|f| f.is_main()).unwrap_or(0) != 0 {
                log(format!(
                    "address_change {}",
                    url.map(|u| u.to_string()).unwrap_or_default()
                ));
            }
        }
        fn on_title_change(&self, _browser: Option<&mut Browser>, title: Option<&CefString>) {
            log(format!(
                "title_change {}",
                title.map(|t| t.to_string()).unwrap_or_default()
            ));
        }
        fn on_console_message(
            &self,
            _browser: Option<&mut Browser>,
            level: LogSeverity,
            message: Option<&CefString>,
            source: Option<&CefString>,
            line: std::os::raw::c_int,
        ) -> std::os::raw::c_int {
            let msg = message.map(|m| m.to_string()).unwrap_or_default();
            // Only extension/page marker lines; Chrome UI pages are chatty.
            if msg.contains("OXIDE-EXT") {
                log(format!(
                    "console level={level:?} src={}:{line} {msg}",
                    source.map(|s| s.to_string()).unwrap_or_default()
                ));
                self.cfg.state.lock().unwrap().consoles.push(msg);
            }
            0
        }
    }
}

wrap_client! {
    struct ExtClient {
        cfg: Arc<Config>,
    }
    impl Client {
        fn life_span_handler(&self) -> Option<LifeSpanHandler> {
            Some(LifeHandler::new(self.cfg.clone()))
        }
        fn load_handler(&self) -> Option<LoadHandler> {
            Some(LoadHandlerImpl::new(self.cfg.clone()))
        }
        fn display_handler(&self) -> Option<DisplayHandler> {
            Some(DisplayHandlerImpl::new(self.cfg.clone()))
        }
    }
}

wrap_request_context_handler! {
    struct CtxHandler;
    impl RequestContextHandler {
        fn on_request_context_initialized(
            &self,
            request_context: Option<&mut RequestContext>,
        ) {
            if let Some(ctx) = request_context {
                log(format!(
                    "request_context initialized cache_path={:?} is_global={}",
                    s(ctx.cache_path()),
                    ctx.is_global()
                ));
            }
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
            log(format!(
                "context initialized; creating Chrome-style window profile={} ext={}",
                cfg.profile, cfg.ext_dir
            ));
            let window_info = WindowInfo {
                window_name: CefString::from("Oxide Desktop extensions spike"),
                bounds: Rect { x: 20, y: 20, width: 1280, height: 820 },
                runtime_style: RuntimeStyle::CHROME,
                ..Default::default()
            };
            let mut client = ExtClient::new(cfg.clone());
            // None request context = global context = default Chrome
            // profile (Settings.cache_path). Extensions live there.
            let ok = browser_host_create_browser(
                Some(&window_info),
                Some(&mut client),
                Some(&CefString::from(
                    format!("http://127.0.0.1:{HTTP_PORT}/page").as_str(),
                )),
                Some(&BrowserSettings::default()),
                None,
                None,
            );
            log(format!("create_browser chrome-style -> {ok}"));
        }
        fn on_before_child_process_launch(&self, command_line: Option<&mut CommandLine>) {
            // Route every subprocess back into this mode (see module doc).
            if let Some(cl) = command_line {
                cl.append_switch(Some(&CefString::from(MARKER_SWITCH)));
            }
        }
        fn default_client(&self) -> Option<Client> {
            // Chrome UI creates new windows (popups, extension pages);
            // without a default client they are unmanaged and shutdown
            // blocks until closed manually (cef_browser_process_handler.h).
            Some(ExtClient::new(self.cfg.clone()))
        }
        fn default_request_context_handler(&self) -> Option<RequestContextHandler> {
            Some(CtxHandler::new())
        }
    }
}

wrap_app! {
    struct ExtApp {
        cfg: Arc<Config>,
    }
    impl App {
        fn on_before_command_line_processing(
            &self,
            process_type: Option<&CefString>,
            command_line: Option<&mut CommandLine>,
        ) {
            let ptype = process_type.map(|p| p.to_string()).unwrap_or_default();
            let Some(cl) = command_line else { return };
            if !ptype.is_empty() {
                // Subprocess: touch nothing. In particular never append
                // disable-extensions here (window.rs does; that is why
                // subprocess routing matters).
                log(format!("command_line subprocess type={ptype} (untouched)"));
                return;
            }
            for sw in [
                "no-sandbox",
                "disable-gpu",
                "disable-dev-shm-usage",
                "no-first-run",
                "no-default-browser-check",
                // Same background-traffic hygiene as window.rs, minus
                // disable-extensions. NOTE: disable-component-update /
                // disable-background-networking would also block Web
                // Store extension updates; revisit before shipping.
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
            // Unpacked extension load. Absolute path required.
            cl.append_switch_with_value(
                Some(&CefString::from("load-extension")),
                Some(&CefString::from(self.cfg.ext_dir.as_str())),
            );
            cl.append_switch_with_value(
                Some(&CefString::from("disable-extensions-except")),
                Some(&CefString::from(self.cfg.ext_dir.as_str())),
            );
            log(format!(
                "command_line browser: load-extension={} (no disable-extensions)",
                self.cfg.ext_dir
            ));
        }
        fn browser_process_handler(&self) -> Option<BrowserProcessHandler> {
            Some(BrowserHandler::new(self.cfg.clone()))
        }
    }
}

// ---------- local test server ----------

fn page_html() -> String {
    r#"<!doctype html><title>Oxide extensions spike page</title>
<body style="font-family:sans-serif;background:#171310;color:#f3e9dc">
<h1>Oxide Desktop extensions spike</h1>
<pre id=out>waiting for extension marker…</pre>
<script>
const report = (q) => fetch("/report?" + q).catch(() => {});
(async () => {
  let marker = null;
  for (let i = 0; i < 100 && !marker; i++) {
    marker = document.getElementById("oxide-ext-marker");
    if (!marker || !marker.dataset.counter) {
      marker = null;
      await new Promise(r => setTimeout(r, 100));
    }
  }
  if (marker) {
    document.getElementById("out").textContent =
      "marker=1 counter=" + marker.dataset.counter +
      " prev=" + marker.dataset.prevCounter + " id=" + marker.dataset.extId;
    await report("from=page&marker=1&counter=" + marker.dataset.counter +
                 "&prev=" + marker.dataset.prevCounter + "&id=" + marker.dataset.extId);
  } else {
    document.getElementById("out").textContent = "marker=0 (content script did not run)";
    await report("from=page&marker=0");
  }
})();
</script></body>"#
        .to_string()
}

fn handle_http(mut stream: TcpStream, state: Arc<Mutex<State>>) {
    let mut buf = [0u8; 8192];
    let n = stream.read(&mut buf).unwrap_or(0);
    let req = String::from_utf8_lossy(&buf[..n]).to_string();
    let path = req.split_whitespace().nth(1).unwrap_or("/").to_string();
    let (status, ctype, body): (&str, &str, Vec<u8>) = if path.starts_with("/page") {
        ("200 OK", "text/html", page_html().into_bytes())
    } else if path.starts_with("/report") {
        log(format!("REPORT {path}"));
        let mut st = state.lock().unwrap();
        st.reports.push(path.clone());
        if st.ext_id.is_none() {
            if let Some(id) = path
                .split(['?', '&'])
                .find_map(|kv| kv.strip_prefix("id="))
                .filter(|v| v.len() == 32)
            {
                st.ext_id = Some(id.to_string());
                log(format!("ext_id learned: {id}"));
            }
        }
        ("204 No Content", "text/plain", Vec::new())
    } else {
        ("404 Not Found", "text/plain", b"nope".to_vec())
    };
    if !path.starts_with("/report") {
        log(format!("SERVER GET {path} -> {status}"));
    }
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\n\
         Cache-Control: no-store\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&body);
}

// ---------- entry ----------

pub fn run(profile: String, ext_dir: String) -> i32 {
    let _ = api_hash(sys::CEF_API_VERSION_LAST, 0);
    let argv: Vec<String> = std::env::args().collect();
    let is_subprocess = argv.iter().any(|a| a.starts_with("--type="));
    // Absolute paths: Chromium silently ignores relative --load-extension,
    // and CEF requires absolute cache paths.
    let profile = std::fs::canonicalize(&profile)
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_else(|_| {
            let _ = std::fs::create_dir_all(&profile);
            std::fs::canonicalize(&profile)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or(profile.clone())
        });
    let ext_dir = std::fs::canonicalize(&ext_dir)
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or(ext_dir);
    if is_subprocess {
        let ty = argv
            .iter()
            .find(|a| a.starts_with("--type="))
            .cloned()
            .unwrap_or_default();
        log(format!("subprocess {ty} routed to extensions mode"));
    } else {
        log(format!(
            "browser process profile={profile} ext_dir={ext_dir} manifest_exists={}",
            std::path::Path::new(&ext_dir).join("manifest.json").exists()
        ));
    }

    let cfg = Arc::new(Config {
        profile,
        ext_dir,
        state: Arc::new(Mutex::new(State::default())),
    });
    let mut app = ExtApp::new(cfg.clone());
    let args = args::Args::new();
    let code = execute_process(Some(args.as_main_args()), Some(&mut app), std::ptr::null_mut());
    if code >= 0 {
        return code;
    }

    // Browser process only from here.
    let http = TcpListener::bind(("127.0.0.1", HTTP_PORT)).expect("http bind 18081");
    log(format!("SERVER http=127.0.0.1:{HTTP_PORT}"));
    let state = cfg.state.clone();
    std::thread::spawn(move || {
        for stream in http.incoming().flatten() {
            let state = state.clone();
            std::thread::spawn(move || handle_http(stream, state));
        }
    });

    std::fs::create_dir_all(format!("{}/Default", cfg.profile)).ok();
    let settings = Settings {
        no_sandbox: 1,
        root_cache_path: CefString::from(cfg.profile.as_str()),
        cache_path: CefString::from(format!("{}/Default", cfg.profile).as_str()),
        persist_session_cookies: 1,
        log_severity: LogSeverity::WARNING,
        ..Default::default()
    };
    let ok = initialize(
        Some(args.as_main_args()),
        Some(&settings),
        Some(&mut app),
        std::ptr::null_mut(),
    );
    log(format!("initialize -> {ok}"));
    if ok == 0 {
        return 1;
    }
    // Watchdog: never hang a spike run forever.
    quit_later(&cfg, 30_000);
    run_message_loop();
    shutdown();
    let st = cfg.state.lock().unwrap();
    let has = |needle: &str| st.reports.iter().any(|r| r.contains(needle));
    log(format!(
        "RESULT created={} stage={} ext_id={:?} load_ends={:?}",
        st.created, st.stage, st.ext_id, st.load_ends
    ));
    log(format!(
        "RESULT marker_page={} content={} bg_start={} bg_msg={} bg_tabs={} \
         badge={} popup={} options={} consoles={}",
        has("from=page&marker=1"),
        has("from=content&marker=1"),
        has("from=background-start"),
        has("from=background-message"),
        has("from=background-tabs"),
        has("from=background-badge&ok=1"),
        has("from=popup"),
        has("from=options"),
        st.consoles.len()
    ));
    log(format!("RESULT reports={:?}", st.reports));
    0
}
