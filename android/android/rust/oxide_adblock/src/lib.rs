//! Oxide Browser JNI bridge to Brave's adblock-rust engine.
//!
//! Kotlin side: `org.oxide.browser.AdblockRust`, library name `oxide_adblock`
//! (`System.loadLibrary("oxide_adblock")` -> `liboxide_adblock.so`).
//! Full contract, semantics and licensing: `docs/ADBLOCK_RUST.md`.
//!
//! Threading: the `adblock` crate is built WITHOUT its default
//! `single-thread` feature, so `Engine` is `Send + Sync`. Each handle wraps
//! the engine in an `RwLock`: checks/cosmetics/serialize take the read lock
//! (concurrent, from Gecko request threads), `nativeUseResources` takes the
//! write lock. `nativeFree` must not race any other call on the same handle;
//! the Kotlin owner is responsible for that (free exactly once, after all
//! in-flight calls have returned).
//!
//! Failure model: fail open. Every entry point is wrapped in `catch_unwind`
//! so a Rust panic never unwinds across the FFI boundary; failures return
//! `0` / `null` / `false` / an "allow" JSON verdict, never a crash.

use std::collections::HashSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::RwLock;

use adblock::lists::ParseOptions;
use adblock::request::Request;
use adblock::resources::Resource;
use adblock::{Engine, FilterSet};

use jni::objects::{JByteArray, JClass, JString};
use jni::sys::{jboolean, jbyteArray, jlong, jstring, JNI_FALSE, JNI_TRUE};
use jni::JNIEnv;

/// Version string returned by `nativeVersion`. The adblock version must match
/// `Cargo.lock`; bump both together.
pub const VERSION: &str = concat!(
    "oxide_adblock ",
    env!("CARGO_PKG_VERSION"),
    " (adblock-rust 0.13.9, MPL-2.0)"
);

/// One engine instance behind an opaque `jlong` handle.
pub struct OxideEngine {
    inner: RwLock<Engine>,
}

impl OxideEngine {
    /// Build an engine from raw filter-list text (ABP/uBO/hosts syntax;
    /// unparseable lines are ignored by the upstream parser).
    pub fn from_rules(rules: &str) -> Self {
        let mut set = FilterSet::new(false);
        set.add_filter_list(rules.to_owned(), ParseOptions::default());
        Self {
            inner: RwLock::new(Engine::new_with_filter_set(set)),
        }
    }

    /// Restore an engine from bytes produced by [`Self::serialize`].
    /// Returns `None` for corrupt/truncated/incompatible data (the format is
    /// a cache, not a stable interchange format; rebuild from rules then).
    /// Note: resources are NOT part of the serialized form — re-apply them
    /// with [`Self::use_resources_json`] after restoring.
    pub fn from_serialized(bytes: &[u8]) -> Option<Self> {
        let mut engine = Engine::default();
        engine.deserialize(bytes).ok()?;
        Some(Self {
            inner: RwLock::new(engine),
        })
    }

    pub fn serialize(&self) -> Vec<u8> {
        self.inner
            .read()
            .map(|e| e.serialize())
            .unwrap_or_default()
    }

    /// Network verdict as JSON:
    /// `{matched, important, redirect, csp, exception, removeparam}`.
    ///
    /// - `matched`: block this request (upstream `should_block()`:
    ///   an `$important` match, or a blocking match with no exception).
    /// - `important`: an `$important` rule matched; exceptions do not apply.
    /// - `redirect`: a ready-to-use `data:` URL (e.g.
    ///   `data:application/javascript;base64,...`) for a
    ///   `$redirect`/`$redirect-rule` resource, or `null`. Presence alone
    ///   does not imply blocking (`redirect-rule` only applies if another
    ///   rule blocks).
    /// - `csp`: extra Content-Security-Policy directives for document /
    ///   subdocument requests, or `null`.
    /// - `exception`: an exception (`@@`) rule matched.
    /// - `removeparam`: the full rewritten URL after `$removeparam`
    ///   processing (upstream `rewritten_url`), or `null` if unchanged.
    ///   Apply only when the request is not blocked.
    ///
    /// `request_type` accepts webRequest type strings (`main_frame`,
    /// `sub_frame`, `script`, `image`, `stylesheet`, `xmlhttprequest`,
    /// `font`, `media`, `websocket`, `ping`, ...) as well as ABP names
    /// (`document`, `subdocument`, ...); unknown values are treated as
    /// `other`. The contract carries no HTTP method, so `GET` is assumed
    /// (only affects `$method=` rules).
    pub fn check_json(&self, url: &str, source_url: &str, request_type: &str) -> String {
        let allow = serde_json::json!({
            "matched": false,
            "important": false,
            "redirect": null,
            "csp": null,
            "exception": false,
            "removeparam": null,
        });
        let request = match Request::new(url, source_url, request_type, "get") {
            Ok(r) => r,
            Err(_) => return allow.to_string(),
        };
        let engine = match self.inner.read() {
            Ok(e) => e,
            Err(_) => return allow.to_string(),
        };
        let result = engine.check_network_request(&request);
        let csp = match request_type {
            "document" | "subdocument" | "main_frame" | "sub_frame" => {
                engine.get_csp_directives(&request)
            }
            _ => None,
        };
        serde_json::json!({
            "matched": result.should_block(),
            "important": result.important,
            "redirect": result.redirect,
            "csp": csp,
            "exception": result.exception.is_some(),
            "removeparam": result.rewritten_url,
        })
        .to_string()
    }

    /// Cosmetic resources for a page URL as JSON:
    /// `{hide, style, injectedScript, generichide, exceptions, procedural}`.
    ///
    /// - `hide`: selectors to hide (`display: none !important`), sorted.
    /// - `style`: always `null` with adblock-rust 0.13 — this API version
    ///   has no plain style-selector set; `:style()` and other procedural
    ///   actions are returned in `procedural` instead.
    /// - `procedural`: JSON-encoded procedural/action filters
    ///   (`:has-text()`, `:upward()`, `:style()`, `:remove()`, ...), sorted.
    ///   Additive field beyond the original contract; ignore if unused.
    /// - `injectedScript`: concatenated scriptlet code for `##+js(...)`
    ///   rules (requires resources via `nativeUseResources`), or `null`.
    /// - `generichide`: a `$generichide` exception applies; skip generic
    ///   class/id lookups for this page.
    /// - `exceptions`: class/id selectors excepted from generic rules; pass
    ///   back into `nativeHiddenSelectors`.
    pub fn cosmetic_json(&self, url: &str) -> String {
        let empty = serde_json::json!({
            "hide": [],
            "style": null,
            "injectedScript": null,
            "generichide": false,
            "exceptions": [],
            "procedural": [],
        });
        let engine = match self.inner.read() {
            Ok(e) => e,
            Err(_) => return empty.to_string(),
        };
        let res = engine.url_cosmetic_resources(url);
        let mut hide: Vec<&String> = res.hide_selectors.iter().collect();
        hide.sort();
        let mut exceptions: Vec<&String> = res.exceptions.iter().collect();
        exceptions.sort();
        let mut procedural: Vec<&String> = res.procedural_actions.iter().collect();
        procedural.sort();
        serde_json::json!({
            "hide": hide,
            "style": null,
            "injectedScript": if res.injected_script.is_empty() {
                serde_json::Value::Null
            } else {
                serde_json::Value::String(res.injected_script)
            },
            "generichide": res.generichide,
            "exceptions": exceptions,
            "procedural": procedural,
        })
        .to_string()
    }

    /// Generic hide selectors for the classes/ids present on a page.
    /// Inputs are JSON arrays of strings; `exceptions_json` is the
    /// `exceptions` array from [`Self::cosmetic_json`]. Returns a JSON
    /// array of selectors (sorted, de-duplicated), `[]` on bad input.
    pub fn hidden_selectors_json(
        &self,
        classes_json: &str,
        ids_json: &str,
        exceptions_json: &str,
    ) -> String {
        let parse = |s: &str| -> Vec<String> {
            serde_json::from_str::<Vec<String>>(s).unwrap_or_default()
        };
        let classes = parse(classes_json);
        let ids = parse(ids_json);
        let exceptions: HashSet<String> = parse(exceptions_json).into_iter().collect();
        let engine = match self.inner.read() {
            Ok(e) => e,
            Err(_) => return "[]".to_owned(),
        };
        let mut selectors = engine.hidden_class_id_selectors(classes, ids, &exceptions);
        selectors.sort();
        selectors.dedup();
        serde_json::to_string(&selectors).unwrap_or_else(|_| "[]".to_owned())
    }

    /// Replace the engine's scriptlet/redirect resources. Input is the
    /// adblock-rust resources JSON format: an array of
    /// `{"name": "...", "aliases": ["..."], "kind": {"mime": "application/javascript"}, "content": "<base64>"}`
    /// (`kind` may also be `"template"` for `{{1}}`-style scriptlets).
    /// Returns `false` (leaving previous resources untouched) on bad JSON.
    pub fn use_resources_json(&self, resources_json: &str) -> bool {
        let resources: Vec<Resource> = match serde_json::from_str(resources_json) {
            Ok(r) => r,
            Err(_) => return false,
        };
        match self.inner.write() {
            Ok(mut engine) => {
                engine.use_resources(resources);
                true
            }
            Err(_) => false,
        }
    }
}

// ---------------------------------------------------------------------------
// JNI surface: org.oxide.browser.AdblockRust
// ---------------------------------------------------------------------------

fn into_handle(engine: OxideEngine) -> jlong {
    Box::into_raw(Box::new(engine)) as jlong
}

/// # Safety
/// `handle` must be a live handle from `nativeCreate` /
/// `nativeCreateFromSerialized` that has not been freed, and the caller must
/// guarantee it stays alive for the duration of the call.
unsafe fn engine_ref<'a>(handle: jlong) -> Option<&'a OxideEngine> {
    if handle == 0 {
        None
    } else {
        Some(&*(handle as *const OxideEngine))
    }
}

fn jstring_to_string(env: &mut JNIEnv, s: &JString) -> Option<String> {
    env.get_string(s).ok().map(String::from)
}

fn string_to_jstring(env: &JNIEnv, s: &str) -> jstring {
    match env.new_string(s) {
        Ok(js) => js.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// `nativeCreate(rules: String): Long` — 0 on failure.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeCreate(
    mut env: JNIEnv,
    _class: JClass,
    rules: JString,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        let rules = match jstring_to_string(&mut env, &rules) {
            Some(r) => r,
            None => return 0,
        };
        into_handle(OxideEngine::from_rules(&rules))
    }))
    .unwrap_or(0)
}

/// `nativeCreateFromSerialized(bytes: ByteArray): Long` — 0 on failure.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeCreateFromSerialized(
    env: JNIEnv,
    _class: JClass,
    bytes: JByteArray,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        let bytes = match env.convert_byte_array(&bytes) {
            Ok(b) => b,
            Err(_) => return 0,
        };
        match OxideEngine::from_serialized(&bytes) {
            Some(engine) => into_handle(engine),
            None => 0,
        }
    }))
    .unwrap_or(0)
}

/// `nativeSerialize(handle: Long): ByteArray?` — null on failure.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeSerialize(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let engine = match unsafe { engine_ref(handle) } {
            Some(e) => e,
            None => return std::ptr::null_mut(),
        };
        let bytes = engine.serialize();
        if bytes.is_empty() {
            return std::ptr::null_mut();
        }
        match env.byte_array_from_slice(&bytes) {
            Ok(array) => array.into_raw(),
            Err(_) => std::ptr::null_mut(),
        }
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// `nativeFree(handle: Long)` — frees the engine. Call exactly once per
/// handle, with no other call in flight on it. `0` is a no-op.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeFree(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if handle != 0 {
            // SAFETY: per the contract above, this handle came from
            // into_handle and is freed exactly once.
            drop(unsafe { Box::from_raw(handle as *mut OxideEngine) });
        }
    }));
}

/// `nativeCheck(handle, url, sourceUrl, requestType): String` — verdict JSON
/// (see [`OxideEngine::check_json`]). Fail-open "allow" JSON on any failure.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeCheck(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    url: JString,
    source_url: JString,
    request_type: JString,
) -> jstring {
    let allow = r#"{"matched":false,"important":false,"redirect":null,"csp":null,"exception":false,"removeparam":null}"#;
    let json = catch_unwind(AssertUnwindSafe(|| {
        let engine = unsafe { engine_ref(handle) }?;
        let url = jstring_to_string(&mut env, &url)?;
        let source_url = jstring_to_string(&mut env, &source_url).unwrap_or_default();
        let request_type =
            jstring_to_string(&mut env, &request_type).unwrap_or_else(|| "other".to_owned());
        Some(engine.check_json(&url, &source_url, &request_type))
    }))
    .ok()
    .flatten()
    .unwrap_or_else(|| allow.to_owned());
    string_to_jstring(&env, &json)
}

/// `nativeCosmetic(handle, url): String` — cosmetic JSON
/// (see [`OxideEngine::cosmetic_json`]).
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeCosmetic(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    url: JString,
) -> jstring {
    let empty =
        r#"{"hide":[],"style":null,"injectedScript":null,"generichide":false,"exceptions":[],"procedural":[]}"#;
    let json = catch_unwind(AssertUnwindSafe(|| {
        let engine = unsafe { engine_ref(handle) }?;
        let url = jstring_to_string(&mut env, &url)?;
        Some(engine.cosmetic_json(&url))
    }))
    .ok()
    .flatten()
    .unwrap_or_else(|| empty.to_owned());
    string_to_jstring(&env, &json)
}

/// `nativeHiddenSelectors(handle, classesJson, idsJson, exceptionsJson): String`
/// — JSON array of selectors.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeHiddenSelectors(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    classes_json: JString,
    ids_json: JString,
    exceptions_json: JString,
) -> jstring {
    let json = catch_unwind(AssertUnwindSafe(|| {
        let engine = unsafe { engine_ref(handle) }?;
        let classes = jstring_to_string(&mut env, &classes_json).unwrap_or_default();
        let ids = jstring_to_string(&mut env, &ids_json).unwrap_or_default();
        let exceptions = jstring_to_string(&mut env, &exceptions_json).unwrap_or_default();
        Some(engine.hidden_selectors_json(&classes, &ids, &exceptions))
    }))
    .ok()
    .flatten()
    .unwrap_or_else(|| "[]".to_owned());
    string_to_jstring(&env, &json)
}

/// `nativeUseResources(handle, resourcesJson): Boolean`.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeUseResources(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    resources_json: JString,
) -> jboolean {
    let ok = catch_unwind(AssertUnwindSafe(|| {
        let engine = unsafe { engine_ref(handle) }?;
        let json = jstring_to_string(&mut env, &resources_json)?;
        Some(engine.use_resources_json(&json))
    }))
    .ok()
    .flatten()
    .unwrap_or(false);
    if ok {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

/// `nativeVersion(): String`.
#[no_mangle]
pub extern "system" fn Java_org_oxide_browser_AdblockRust_nativeVersion(
    env: JNIEnv,
    _class: JClass,
) -> jstring {
    string_to_jstring(&env, VERSION)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn check(engine: &OxideEngine, url: &str, source: &str, ty: &str) -> Value {
        serde_json::from_str(&engine.check_json(url, source, ty)).unwrap()
    }

    #[test]
    fn network_block_and_allow() {
        let engine = OxideEngine::from_rules("||ads.example.com^\n");
        let blocked = check(
            &engine,
            "https://ads.example.com/banner.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(blocked["matched"], true);
        assert_eq!(blocked["exception"], false);
        let allowed = check(
            &engine,
            "https://cdn.example.org/app.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(allowed["matched"], false);
    }

    #[test]
    fn exception_unblocks() {
        let engine =
            OxideEngine::from_rules("||ads.example.com^\n@@||ads.example.com/allowed.js\n");
        let v = check(
            &engine,
            "https://ads.example.com/allowed.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(v["matched"], false);
        assert_eq!(v["exception"], true);
    }

    #[test]
    fn important_overrides_exception() {
        let engine =
            OxideEngine::from_rules("||ads.example.com^$important\n@@||ads.example.com^\n");
        let v = check(
            &engine,
            "https://ads.example.com/banner.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(v["matched"], true);
        assert_eq!(v["important"], true);
    }

    #[test]
    fn removeparam_rewrites_url() {
        let engine = OxideEngine::from_rules("||example.com^$removeparam=utm_source\n");
        let v = check(
            &engine,
            "https://example.com/page?utm_source=newsletter&a=1",
            "https://example.com/",
            "document",
        );
        assert_eq!(v["matched"], false);
        let rewritten = v["removeparam"].as_str().expect("rewritten url");
        assert!(!rewritten.contains("utm_source"), "got {rewritten}");
        assert!(rewritten.contains("a=1"), "got {rewritten}");
    }

    #[test]
    fn csp_directives_for_document() {
        let engine = OxideEngine::from_rules("||example.com^$csp=script-src 'none'\n");
        let v = check(
            &engine,
            "https://example.com/",
            "https://example.com/",
            "main_frame",
        );
        let csp = v["csp"].as_str().expect("csp directives");
        assert!(csp.contains("script-src"), "got {csp}");
        // Not reported for subresource requests.
        let img = check(
            &engine,
            "https://example.com/logo.png",
            "https://example.com/",
            "image",
        );
        assert!(img["csp"].is_null());
    }

    #[test]
    fn cosmetic_hide_and_generic_selectors() {
        let engine = OxideEngine::from_rules(
            "example.com##.ad-banner\n##.generic-ad\nexample.com#@#.generic-ad\n",
        );
        let v: Value =
            serde_json::from_str(&engine.cosmetic_json("https://example.com/page")).unwrap();
        let hide: Vec<&str> = v["hide"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s.as_str().unwrap())
            .collect();
        assert!(hide.contains(&".ad-banner"), "hide={hide:?}");
        assert_eq!(v["generichide"], false);
        assert!(v["injectedScript"].is_null());

        // Generic rule applies on a site without the exception...
        let other: Value =
            serde_json::from_str(&engine.cosmetic_json("https://other.example.org/")).unwrap();
        let hidden: Value = serde_json::from_str(&engine.hidden_selectors_json(
            r#"["generic-ad","content"]"#,
            "[]",
            &other["exceptions"].to_string(),
        ))
        .unwrap();
        assert_eq!(hidden, serde_json::json!([".generic-ad"]));

        // ...but not where the exception from cosmetic_json applies.
        let hidden_excepted: Value = serde_json::from_str(&engine.hidden_selectors_json(
            r#"["generic-ad"]"#,
            "[]",
            &v["exceptions"].to_string(),
        ))
        .unwrap();
        assert_eq!(hidden_excepted, serde_json::json!([]));
    }

    #[test]
    fn generichide_exception() {
        let engine = OxideEngine::from_rules("@@||example.com^$generichide\n##.generic-ad\n");
        let v: Value =
            serde_json::from_str(&engine.cosmetic_json("https://example.com/")).unwrap();
        assert_eq!(v["generichide"], true);
    }

    // "(function() { window.__oxideTest = '{{1}}'; })();" base64-encoded.
    const SCRIPTLET_B64: &str =
        "KGZ1bmN0aW9uKCkgeyB3aW5kb3cuX19veGlkZVRlc3QgPSAne3sxfX0nOyB9KSgpOw==";
    // "void 0;" base64-encoded.
    const NOOP_B64: &str = "dm9pZCAwOw==";

    fn resources_json() -> String {
        format!(
            r#"[
              {{"name":"oxide-test.js","aliases":["oxide-test"],
                "kind":{{"mime":"application/javascript"}},"content":"{SCRIPTLET_B64}"}},
              {{"name":"noop.js","aliases":[],
                "kind":{{"mime":"application/javascript"}},"content":"{NOOP_B64}"}}
            ]"#
        )
    }

    #[test]
    fn scriptlet_injection_with_resources() {
        let engine = OxideEngine::from_rules("example.com##+js(oxide-test, hello)\n");
        // Without resources there is nothing to inject.
        let before: Value =
            serde_json::from_str(&engine.cosmetic_json("https://example.com/")).unwrap();
        assert!(before["injectedScript"].is_null());

        assert!(engine.use_resources_json(&resources_json()));
        let after: Value =
            serde_json::from_str(&engine.cosmetic_json("https://example.com/")).unwrap();
        let script = after["injectedScript"].as_str().expect("injected script");
        assert!(script.contains("__oxideTest"), "got {script}");
        assert!(script.contains("hello"), "got {script}");
    }

    #[test]
    fn youtube_json_prune_rule_resolves_with_oxide_resource() {
        // The shape of the YouTube rule in uBlock Origin's quick-fixes
        // list, which Oxide enables by default. Brave's downloaded
        // resources.json has no json-prune in it (only Brave extras), so
        // without Oxide's own resource (ShieldScriptletResources.kt)
        // this rule injects nothing and in-video ads survive.
        let engine = OxideEngine::from_rules(
            "youtube.com##+js(json-prune, playerResponse.adPlacements playerAds)\n",
        );
        let before: Value =
            serde_json::from_str(&engine.cosmetic_json("https://www.youtube.com/watch?v=x"))
                .unwrap();
        assert!(before["injectedScript"].is_null());

        // Function-style resource, as ShieldScriptletResources emits.
        let resources = r#"[{"name":"json-prune.js","aliases":["json-prune"],
              "kind":{"mime":"application/javascript"},"content":"ZnVuY3Rpb24gb3hpZGVKc29uUHJ1bmUocGF0aHMpIHsgd2luZG93Ll9fcHJ1bmVkID0gcGF0aHM7IH0="}]"#;
        assert!(engine.use_resources_json(&resources));
        let after: Value =
            serde_json::from_str(&engine.cosmetic_json("https://www.youtube.com/watch?v=x"))
                .unwrap();
        let script = after["injectedScript"].as_str().expect("injected script");
        assert!(script.contains("oxideJsonPrune"), "got {script}");
        assert!(
            script.contains("playerResponse.adPlacements playerAds"),
            "got {script}"
        );
    }

    #[test]
    fn redirect_resource_body() {
        let engine = OxideEngine::from_rules("||ads.example.com^$redirect=noop.js\n");
        assert!(engine.use_resources_json(&resources_json()));
        let v = check(
            &engine,
            "https://ads.example.com/tracker.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(v["matched"], true);
        // Upstream returns a data: URL wrapping the resource body
        // ("void 0;" base64-encoded), ready for webRequest redirectUrl.
        let redirect = v["redirect"].as_str().expect("redirect data url");
        assert_eq!(redirect, format!("data:application/javascript;base64,{NOOP_B64}"));
    }

    #[test]
    fn serialize_roundtrip_and_corruption() {
        let engine = OxideEngine::from_rules("||ads.example.com^\nexample.com##.ad-banner\n");
        let bytes = engine.serialize();
        assert!(!bytes.is_empty());

        let restored = OxideEngine::from_serialized(&bytes).expect("deserialize");
        let v = check(
            &restored,
            "https://ads.example.com/banner.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(v["matched"], true);
        let cosmetic: Value =
            serde_json::from_str(&restored.cosmetic_json("https://example.com/")).unwrap();
        assert!(cosmetic["hide"]
            .as_array()
            .unwrap()
            .iter()
            .any(|s| s == ".ad-banner"));

        assert!(OxideEngine::from_serialized(b"not a serialized engine").is_none());
        assert!(OxideEngine::from_serialized(&bytes[..bytes.len() / 2]).is_none());
    }

    #[test]
    fn bad_inputs_fail_open() {
        let engine = OxideEngine::from_rules("||ads.example.com^\n");
        let v = check(&engine, "not a url", "", "script");
        assert_eq!(v["matched"], false);
        assert!(!engine.use_resources_json("not json"));
        assert!(!engine.use_resources_json(r#"[{"name": 1}]"#));
        assert_eq!(engine.hidden_selectors_json("junk", "junk", "junk"), "[]");
        // Empty rules still produce a working (allow-all) engine.
        let empty = OxideEngine::from_rules("");
        let v = check(
            &empty,
            "https://ads.example.com/banner.js",
            "https://news.example.org/",
            "script",
        );
        assert_eq!(v["matched"], false);
    }

    #[test]
    fn engine_is_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<OxideEngine>();
        assert_send_sync::<Engine>();
    }
}
