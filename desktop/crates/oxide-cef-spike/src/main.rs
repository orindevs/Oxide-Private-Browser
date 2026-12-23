//! Phase 0 CEF spike.
//! Default: hello/link proof. `--window [--profile DIR]`: window +
//! Shield interception + private/Tor contexts + media (see window.rs).
//! `--extensions [--profile DIR] [--ext-dir DIR]`: Chrome-runtime
//! window + unpacked MV3 extension (see extensions.rs).

#[cfg(feature = "cef")]
mod extensions;
#[cfg(feature = "cef")]
mod window;

fn main() {
    let argv: Vec<String> = std::env::args().collect();
    #[cfg(feature = "cef")]
    {
        let arg_value = |name: &str| {
            argv.windows(2)
                .find(|w| w[0] == name)
                .map(|w| w[1].clone())
        };
        // Extensions mode first: its subprocesses carry the
        // --oxide-extensions marker (appended in
        // OnBeforeChildProcessLaunch) and must NOT fall into window
        // mode, which appends --disable-extensions.
        if argv.iter().any(|a| {
            a == "--extensions" || a == "--oxide-extensions" || a.starts_with("--load-extension")
        }) {
            let profile =
                arg_value("--profile").unwrap_or_else(|| "target/oxide-ext-profile".into());
            let ext_dir = arg_value("--ext-dir")
                .or_else(|| std::env::var("OXIDE_EXT_DIR").ok())
                .unwrap_or_else(|| "spikes/extensions/fixtures/oxide-test-ext".into());
            std::process::exit(extensions::run(profile, ext_dir));
        }
        // CEF subprocesses (renderer/GPU/network) re-exec this binary with
        // --type=... and do NOT inherit --window; they must reach
        // execute_process or every subprocess exits as "hello".
        if argv.iter().any(|a| a == "--window" || a.starts_with("--type=")) {
            let profile =
                arg_value("--profile").unwrap_or_else(|| "target/oxide-profile".into());
            std::process::exit(window::run(profile));
        }
    }
    println!("Oxide Desktop CEF spike");
    println!("CEF_PATH={:?}", std::env::var("CEF_PATH").ok());
    println!("DISPLAY={:?}", std::env::var("DISPLAY").ok());
    let shield = oxide_shield::Shield::from_rules("||ads.example.com^\n");
    println!(
        "shield smoke: {:?}",
        shield.check("https://ads.example.com/x.js", "https://example.com/", "script")
    );
    #[cfg(feature = "cef")]
    {
        let hash = cef::api_hash(cef::sys::CEF_API_VERSION_LAST, 0);
        println!("cef api_hash(CEF_API_VERSION_LAST) = {hash:?}");
        println!("CEF link OK");
    }
    #[cfg(not(feature = "cef"))]
    println!("built without cef feature; rerun: cargo run -p oxide-cef-spike --features cef");
}
