//! Default-browser check/set as pure plans: functions return the
//! command specs to run and parse the output of the check commands.
//! Nothing here executes anything — the shell owns process spawning,
//! user consent, and error reporting, which keeps this layer testable
//! on every OS and honest about what each platform allows:
//!
//! - Linux: `xdg-settings` / `xdg-mime` (freedesktop). Fully settable.
//! - Windows: the per-user `UserChoice` association is hash-protected
//!   since Windows 10 and must never be written directly (Windows
//!   resets it and flags tampering). The plan therefore only
//!   *registers* Oxide under HKCU (Capabilities / StartMenuInternet /
//!   RegisteredApplications, no admin needed) and then opens the
//!   Settings default-apps page for the user to confirm. Status is
//!   read from `UserChoice` via `reg query`.
//! - macOS: setting the default handler is the LaunchServices API
//!   (`LSSetDefaultHandlerForURLScheme`, which prompts the user on
//!   modern macOS), not a CLI. The plan registers the app bundle with
//!   `lsregister` when a path is known and leaves the handler change
//!   as a manual/API step; status is parsed from the `LSHandlers`
//!   defaults dump.

use crate::error::{DataError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Platform {
    Linux,
    Windows,
    MacOs,
    Unsupported,
}

impl Platform {
    pub fn current() -> Platform {
        if cfg!(target_os = "linux") {
            Platform::Linux
        } else if cfg!(target_os = "windows") {
            Platform::Windows
        } else if cfg!(target_os = "macos") {
            Platform::MacOs
        } else {
            Platform::Unsupported
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Platform::Linux => "linux",
            Platform::Windows => "windows",
            Platform::MacOs => "macos",
            Platform::Unsupported => "unsupported",
        }
    }
}

/// How the OS knows this browser. Fields are per-platform; only the
/// one matching the target platform is consulted. `executable_path`
/// (Windows command registration, macOS bundle path) is optional —
/// plans degrade to a manual step without it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BrowserIdentity {
    pub display_name: String,
    /// Linux: desktop file id, e.g. `oxide-desktop.desktop`.
    pub linux_desktop_file: String,
    /// Windows: ProgId registered for http/https/.html, e.g.
    /// `OxideDesktop.html` (packaging/windows/oxide-desktop.iss).
    pub windows_prog_id: String,
    /// macOS bundle id, once the .app packaging defines one.
    pub macos_bundle_id: Option<String>,
    pub executable_path: Option<String>,
}

impl BrowserIdentity {
    /// Oxide Desktop's identity as packaged today. The macOS bundle id
    /// is not defined yet (no .app packaging), so it stays `None` and
    /// macOS plans report a manual step instead of guessing one.
    pub fn oxide() -> Self {
        BrowserIdentity {
            display_name: "Oxide Desktop".to_string(),
            linux_desktop_file: "oxide-desktop.desktop".to_string(),
            windows_prog_id: "OxideDesktop.html".to_string(),
            macos_bundle_id: None,
            executable_path: None,
        }
    }

    fn validate(&self, platform: Platform) -> Result<()> {
        let bad = |what: &str| DataError::Invalid(format!("default-browser identity: {what}"));
        if self.display_name.trim().is_empty() {
            return Err(bad("display_name is empty"));
        }
        match platform {
            Platform::Linux => {
                let f = &self.linux_desktop_file;
                if !f.ends_with(".desktop")
                    || f.contains(['/', '\\'])
                    || f.chars().any(|c| c.is_whitespace() || c.is_control())
                {
                    return Err(bad("linux_desktop_file must be a bare *.desktop id"));
                }
            }
            Platform::Windows => {
                let p = &self.windows_prog_id;
                if p.is_empty()
                    || p.contains(['\\', '/', '"'])
                    || p.chars().any(|c| c.is_whitespace() || c.is_control())
                {
                    return Err(bad("windows_prog_id must be a bare ProgId"));
                }
            }
            Platform::MacOs => {
                if let Some(b) = &self.macos_bundle_id {
                    if b.is_empty()
                        || !b.chars().all(|c| c.is_ascii_alphanumeric() || ".-".contains(c))
                    {
                        return Err(bad("macos_bundle_id is not a bundle id"));
                    }
                }
            }
            Platform::Unsupported => {}
        }
        Ok(())
    }
}

/// One command the shell may run: argv form only, never a shell string.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandSpec {
    pub program: String,
    pub args: Vec<String>,
    /// Why this step exists, for UI/logs.
    pub purpose: String,
}

impl CommandSpec {
    fn new(program: &str, args: &[&str], purpose: &str) -> Self {
        CommandSpec {
            program: program.to_string(),
            args: args.iter().map(|a| a.to_string()).collect(),
            purpose: purpose.to_string(),
        }
    }
    /// Human-readable form for logs/UI. Display only — run the argv,
    /// never this string through a shell.
    pub fn display(&self) -> String {
        let mut out = quote_arg(&self.program);
        for arg in &self.args {
            out.push(' ');
            out.push_str(&quote_arg(arg));
        }
        out
    }
}

fn quote_arg(arg: &str) -> String {
    if !arg.is_empty() && !arg.chars().any(|c| c.is_whitespace() || c == '"') {
        arg.to_string()
    } else {
        format!("\"{}\"", arg.replace('"', "\\\""))
    }
}

/// Ordered steps to make this browser the default, plus anything only
/// the user (or an OS API in the shell) can do.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DefaultBrowserPlan {
    pub platform: Platform,
    pub steps: Vec<CommandSpec>,
    /// Steps with no command form (user confirmation, OS API calls).
    pub manual_steps: Vec<String>,
}

impl DefaultBrowserPlan {
    /// True when running `steps` alone fully sets the default
    /// (Linux). Windows/macOS always need the manual confirmation.
    pub fn is_fully_automated(&self) -> bool {
        !self.steps.is_empty() && self.manual_steps.is_empty()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DefaultStatus {
    IsDefault,
    /// Another browser (or an unknown one) currently holds it.
    NotDefault { current: Option<String> },
    /// Output was missing/unparseable; do not prompt on this alone.
    Unknown,
}

/// Commands that report the current default browser. Run them and
/// feed each stdout to [`parse_status`], then [`combine_statuses`].
pub fn check_plan(platform: Platform, identity: &BrowserIdentity) -> Result<Vec<CommandSpec>> {
    identity.validate(platform)?;
    Ok(match platform {
        Platform::Linux => vec![
            CommandSpec::new("xdg-settings", &["get", "default-web-browser"],
                             "current default web browser (desktop file id)"),
            CommandSpec::new("xdg-mime", &["query", "default", "x-scheme-handler/http"],
                             "current http handler"),
            CommandSpec::new("xdg-mime", &["query", "default", "x-scheme-handler/https"],
                             "current https handler"),
        ],
        Platform::Windows => ["http", "https"]
            .iter()
            .map(|scheme| {
                CommandSpec::new(
                    "reg",
                    &[
                        "query",
                        &format!(
                            "HKCU\\Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\{scheme}\\UserChoice"
                        ),
                        "/v",
                        "ProgId",
                    ],
                    &format!("current {scheme} handler ProgId (UserChoice, read-only)"),
                )
            })
            .collect(),
        Platform::MacOs => vec![CommandSpec::new(
            "defaults",
            &[
                "read",
                "com.apple.LaunchServices/com.apple.launchservices.secure",
                "LSHandlers",
            ],
            "LaunchServices handler list (http/https role handlers)",
        )],
        Platform::Unsupported => Vec::new(),
    })
}

/// Plan to become the default browser. See module docs for why the
/// Windows/macOS plans end in a manual confirmation step.
pub fn set_plan(platform: Platform, identity: &BrowserIdentity) -> Result<DefaultBrowserPlan> {
    identity.validate(platform)?;
    let plan = match platform {
        Platform::Linux => {
            let desktop = identity.linux_desktop_file.as_str();
            let mut steps = vec![CommandSpec::new(
                "xdg-settings",
                &["set", "default-web-browser", desktop],
                "set default web browser",
            )];
            for mime in [
                "x-scheme-handler/http",
                "x-scheme-handler/https",
                "text/html",
                "application/xhtml+xml",
            ] {
                steps.push(CommandSpec::new(
                    "xdg-mime",
                    &["default", desktop, mime],
                    &format!("set default handler for {mime}"),
                ));
            }
            DefaultBrowserPlan { platform, steps, manual_steps: Vec::new() }
        }
        Platform::Windows => windows_set_plan(identity),
        Platform::MacOs => macos_set_plan(identity),
        Platform::Unsupported => DefaultBrowserPlan {
            platform,
            steps: Vec::new(),
            manual_steps: vec![
                "This platform has no supported default-browser mechanism; \
                 set it in the system settings."
                    .to_string(),
            ],
        },
    };
    Ok(plan)
}

fn windows_set_plan(identity: &BrowserIdentity) -> DefaultBrowserPlan {
    let name = identity.display_name.as_str();
    let prog_id = identity.windows_prog_id.as_str();
    let capabilities = format!("HKCU\\Software\\Clients\\StartMenuInternet\\{name}\\Capabilities");
    let mut steps = Vec::new();
    let mut reg_add = |key: String, value_name: &str, data: &str, purpose: &str| {
        steps.push(CommandSpec::new(
            "reg",
            &["add", &key, "/v", value_name, "/t", "REG_SZ", "/d", data, "/f"],
            purpose,
        ));
    };
    reg_add(capabilities.clone(), "ApplicationName", name, "register application name");
    reg_add(
        capabilities.clone(),
        "ApplicationDescription",
        "Oxide Desktop - private, local-first web browser",
        "register application description",
    );
    for scheme in ["http", "https"] {
        reg_add(
            format!("{capabilities}\\URLAssociations"),
            scheme,
            prog_id,
            &format!("declare {scheme} URL association"),
        );
    }
    for ext in [".html", ".htm"] {
        reg_add(
            format!("{capabilities}\\FileAssociations"),
            ext,
            prog_id,
            &format!("declare {ext} file association"),
        );
    }
    reg_add(
        "HKCU\\Software\\RegisteredApplications".to_string(),
        name,
        &format!("Software\\Clients\\StartMenuInternet\\{name}\\Capabilities"),
        "list in Settings > Default apps",
    );
    if let Some(exe) = &identity.executable_path {
        reg_add(
            format!("HKCU\\Software\\Classes\\{prog_id}\\shell\\open\\command"),
            "",
            &format!("\"{exe}\" \"%1\""),
            "open command for the ProgId",
        );
        reg_add(
            format!("HKCU\\Software\\Classes\\{prog_id}"),
            "",
            "HTML Document",
            "ProgId display name",
        );
    }
    // UserChoice is hash-protected: registration above only makes
    // Oxide *choosable*. The user confirms in Settings; never write
    // UserChoice or its Hash value.
    steps.push(CommandSpec::new(
        "cmd",
        &["/c", "start", "", "ms-settings:defaultapps"],
        "open Settings > Default apps for user confirmation",
    ));
    DefaultBrowserPlan {
        platform: Platform::Windows,
        steps,
        manual_steps: vec![format!(
            "In Settings > Default apps, choose {name} for http/https \
             (Windows requires the user to confirm; UserChoice cannot \
             be set programmatically)."
        )],
    }
}

fn macos_set_plan(identity: &BrowserIdentity) -> DefaultBrowserPlan {
    let mut steps = Vec::new();
    let mut manual_steps = Vec::new();
    if let Some(app_path) = &identity.executable_path {
        steps.push(CommandSpec::new(
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
            &["-f", app_path],
            "register the app bundle with LaunchServices",
        ));
    }
    match &identity.macos_bundle_id {
        Some(bundle_id) => manual_steps.push(format!(
            "Call LSSetDefaultHandlerForURLScheme for \"http\" and \"https\" \
             with bundle id {bundle_id} from the shell (macOS prompts the \
             user to confirm); there is no supported CLI for this."
        )),
        None => manual_steps.push(
            "No macOS bundle id is defined yet; once the .app packaging \
             sets one, the shell calls LSSetDefaultHandlerForURLScheme \
             for http/https (user confirms), or the user picks Oxide in \
             System Settings > Desktop & Dock > Default web browser."
                .to_string(),
        ),
    }
    DefaultBrowserPlan { platform: Platform::MacOs, steps, manual_steps }
}

/// Parse the stdout of one check command for `platform`.
/// - Linux: `xdg-settings get` / `xdg-mime query` print a desktop id.
/// - Windows: `reg query ... /v ProgId` output.
/// - macOS: the `LSHandlers` defaults dump (http/https entries).
pub fn parse_status(
    platform: Platform,
    output: &str,
    identity: &BrowserIdentity,
) -> DefaultStatus {
    match platform {
        Platform::Linux => parse_linux_status(output, identity),
        Platform::Windows => parse_windows_status(output, identity),
        Platform::MacOs => parse_macos_status(output, identity),
        Platform::Unsupported => DefaultStatus::Unknown,
    }
}

/// Combine per-scheme results: default only if every check says so;
/// any definite "someone else" wins over unknown.
pub fn combine_statuses(statuses: &[DefaultStatus]) -> DefaultStatus {
    if statuses.is_empty() {
        return DefaultStatus::Unknown;
    }
    if statuses.iter().all(|s| *s == DefaultStatus::IsDefault) {
        return DefaultStatus::IsDefault;
    }
    for s in statuses {
        if let DefaultStatus::NotDefault { current } = s {
            return DefaultStatus::NotDefault { current: current.clone() };
        }
    }
    DefaultStatus::Unknown
}

fn parse_linux_status(output: &str, identity: &BrowserIdentity) -> DefaultStatus {
    let current = output.trim();
    if current.is_empty() {
        return DefaultStatus::Unknown;
    }
    // xdg tools print just the id; take the first token defensively.
    let current = current.split_whitespace().next().unwrap_or("");
    if current == identity.linux_desktop_file {
        DefaultStatus::IsDefault
    } else {
        DefaultStatus::NotDefault { current: Some(current.to_string()) }
    }
}

fn parse_windows_status(output: &str, identity: &BrowserIdentity) -> DefaultStatus {
    // reg query output:
    //   HKEY_CURRENT_USER\...\UserChoice
    //       ProgId    REG_SZ    OxideDesktop.html
    for line in output.lines() {
        let mut parts = line.split_whitespace();
        if let (Some(name), Some(kind), Some(value)) = (parts.next(), parts.next(), parts.next()) {
            if name.eq_ignore_ascii_case("ProgId") && kind.eq_ignore_ascii_case("REG_SZ") {
                return if value.eq_ignore_ascii_case(&identity.windows_prog_id) {
                    DefaultStatus::IsDefault
                } else {
                    DefaultStatus::NotDefault { current: Some(value.to_string()) }
                };
            }
        }
    }
    DefaultStatus::Unknown
}

fn parse_macos_status(output: &str, identity: &BrowserIdentity) -> DefaultStatus {
    let Some(bundle_id) = &identity.macos_bundle_id else {
        return DefaultStatus::Unknown;
    };
    let mut found: Vec<DefaultStatus> = Vec::new();
    for dict in top_level_dicts(output) {
        let Some(scheme) = plist_value(&dict, "LSHandlerURLScheme") else {
            continue;
        };
        if scheme != "http" && scheme != "https" {
            continue;
        }
        match plist_value(&dict, "LSHandlerRoleAll") {
            Some(role) if role == *bundle_id => found.push(DefaultStatus::IsDefault),
            Some(role) => found.push(DefaultStatus::NotDefault { current: Some(role) }),
            None => {}
        }
    }
    combine_statuses(&found)
}

/// Split a `defaults read` array dump into its top-level `{ ... }`
/// dicts (brace-depth aware; nested dicts stay inside their parent).
fn top_level_dicts(output: &str) -> Vec<String> {
    let mut dicts = Vec::new();
    let mut depth = 0usize;
    let mut start: Option<usize> = None;
    for (i, c) in output.char_indices() {
        match c {
            '{' => {
                if depth == 0 {
                    start = Some(i);
                }
                depth += 1;
            }
            '}' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    if let Some(s) = start.take() {
                        dicts.push(output[s..=i].to_string());
                    }
                }
            }
            _ => {}
        }
    }
    dicts
}

/// `Key = value;` / `Key = "value";` lookup inside one dict's text,
/// ignoring nested dicts (e.g. LSHandlerPreferredVersions, whose
/// LSHandlerRoleAll is the placeholder "-").
fn plist_value(dict: &str, key: &str) -> Option<String> {
    // Blank out nested { ... } spans so only top-level keys match.
    let mut flat = String::with_capacity(dict.len());
    let mut depth = 0usize;
    for c in dict.chars() {
        match c {
            '{' => {
                depth += 1;
                if depth > 1 {
                    continue;
                }
                flat.push(c);
            }
            '}' => {
                if depth > 1 {
                    depth -= 1;
                    continue;
                }
                depth = depth.saturating_sub(1);
                flat.push(c);
            }
            _ if depth > 1 => {}
            _ => flat.push(c),
        }
    }
    for part in flat.split(';') {
        let Some((k, v)) = part.split_once('=') else { continue };
        if k.trim().trim_start_matches('{').trim() == key {
            let v = v.trim().trim_matches('"').trim();
            if !v.is_empty() && v != "-" {
                return Some(v.to_string());
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn identity() -> BrowserIdentity {
        BrowserIdentity {
            executable_path: Some("C:\\Users\\q\\AppData\\Local\\Programs\\Oxide Desktop\\oxide-app.exe".into()),
            macos_bundle_id: Some("com.oxide.desktop".into()),
            ..BrowserIdentity::oxide()
        }
    }

    #[test]
    fn linux_plan_and_status() {
        let id = identity();
        let check = check_plan(Platform::Linux, &id).unwrap();
        assert_eq!(check[0].display(), "xdg-settings get default-web-browser");
        let plan = set_plan(Platform::Linux, &id).unwrap();
        assert!(plan.is_fully_automated());
        assert_eq!(plan.steps.len(), 5);
        assert_eq!(plan.steps[0].display(),
                   "xdg-settings set default-web-browser oxide-desktop.desktop");
        assert!(plan.steps.iter().any(|s| s.args.iter().any(|a| a == "x-scheme-handler/https")));

        assert_eq!(parse_status(Platform::Linux, "oxide-desktop.desktop\n", &id),
                   DefaultStatus::IsDefault);
        assert_eq!(parse_status(Platform::Linux, "firefox.desktop\n", &id),
                   DefaultStatus::NotDefault { current: Some("firefox.desktop".into()) });
        assert_eq!(parse_status(Platform::Linux, "  \n", &id), DefaultStatus::Unknown);
    }

    #[test]
    fn windows_plan_registers_but_never_writes_userchoice() {
        let id = identity();
        let check = check_plan(Platform::Windows, &id).unwrap();
        assert_eq!(check.len(), 2);
        assert!(check[0].args[1].ends_with("http\\UserChoice"));

        let plan = set_plan(Platform::Windows, &id).unwrap();
        assert!(!plan.is_fully_automated(), "user must confirm in Settings");
        assert_eq!(plan.manual_steps.len(), 1);
        for step in &plan.steps {
            let joined = step.args.join(" ");
            assert!(!joined.contains("UserChoice"), "must not write UserChoice: {}", step.display());
            assert!(!joined.contains("Hash"), "must not forge the UserChoice hash");
        }
        assert!(plan.steps.iter().any(|s| s.args.iter().any(|a| a.contains("RegisteredApplications"))));
        assert!(plan.steps.iter().any(|s| s.args.iter().any(|a| a == "ms-settings:defaultapps")));
        assert!(plan.steps.iter().any(|s| s.args.iter().any(|a| a.contains("oxide-app.exe"))));

        let ours = "\r\nHKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\http\\UserChoice\r\n    ProgId    REG_SZ    OxideDesktop.html\r\n";
        assert_eq!(parse_status(Platform::Windows, ours, &id), DefaultStatus::IsDefault);
        let theirs = "    ProgId    REG_SZ    ChromeHTML\r\n";
        assert_eq!(parse_status(Platform::Windows, theirs, &id),
                   DefaultStatus::NotDefault { current: Some("ChromeHTML".into()) });
        assert_eq!(parse_status(Platform::Windows, "ERROR: The system was unable to find the specified registry key", &id),
                   DefaultStatus::Unknown);
    }

    #[test]
    fn macos_plan_and_ls_handlers_parsing() {
        let mut id = identity();
        id.executable_path = Some("/Applications/Oxide Desktop.app".into());
        let plan = set_plan(Platform::MacOs, &id).unwrap();
        assert!(!plan.is_fully_automated());
        assert_eq!(plan.steps.len(), 1);
        assert!(plan.steps[0].program.ends_with("lsregister"));
        assert!(plan.manual_steps[0].contains("LSSetDefaultHandlerForURLScheme"));

        // No bundle id defined yet: manual step, unknown status.
        let bare = BrowserIdentity::oxide();
        let plan = set_plan(Platform::MacOs, &bare).unwrap();
        assert!(plan.steps.is_empty() && plan.manual_steps[0].contains("bundle id"));
        assert_eq!(parse_status(Platform::MacOs, "()", &bare), DefaultStatus::Unknown);

        let dump = r#"(
    {
        LSHandlerContentType = "public.html";
        LSHandlerRoleAll = "com.apple.Safari";
    },
    {
        LSHandlerPreferredVersions =     {
            LSHandlerRoleAll = "-";
        };
        LSHandlerRoleAll = "com.oxide.desktop";
        LSHandlerURLScheme = http;
    },
    {
        LSHandlerRoleAll = "com.oxide.desktop";
        LSHandlerURLScheme = https;
    },
    {
        LSHandlerRoleAll = "com.apple.mail";
        LSHandlerURLScheme = mailto;
    }
)"#;
        assert_eq!(parse_status(Platform::MacOs, dump, &id), DefaultStatus::IsDefault);
        let safari = dump.replace("com.oxide.desktop", "com.apple.Safari");
        assert_eq!(parse_status(Platform::MacOs, &safari, &id),
                   DefaultStatus::NotDefault { current: Some("com.apple.Safari".into()) });
        assert_eq!(parse_status(Platform::MacOs, "()", &id), DefaultStatus::Unknown);
    }

    #[test]
    fn combine_and_validation_and_display() {
        use DefaultStatus::*;
        assert_eq!(combine_statuses(&[IsDefault, IsDefault]), IsDefault);
        assert_eq!(combine_statuses(&[IsDefault, Unknown]), Unknown);
        assert_eq!(combine_statuses(&[Unknown, NotDefault { current: None }]),
                   NotDefault { current: None });
        assert_eq!(combine_statuses(&[]), Unknown);

        let mut bad = identity();
        bad.linux_desktop_file = "../evil.desktop".into();
        assert!(set_plan(Platform::Linux, &bad).is_err());
        bad = identity();
        bad.windows_prog_id = "Bad ProgId".into();
        assert!(check_plan(Platform::Windows, &bad).is_err());

        let spec = CommandSpec::new("reg", &["add", "HKCU\\Software\\Oxide Desktop", "/d", "a \"b\""], "x");
        assert_eq!(spec.display(), "reg add \"HKCU\\Software\\Oxide Desktop\" /d \"a \\\"b\\\"\"");

        let plan = set_plan(Platform::Unsupported, &identity()).unwrap();
        assert!(plan.steps.is_empty() && !plan.manual_steps.is_empty());
        assert_eq!(parse_status(Platform::Unsupported, "anything", &identity()), Unknown);
    }
}
