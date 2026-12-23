//! Local safety checkup: score the current configuration and list
//! what to fix, computed entirely on-device from settings + counts the
//! shell already has. No network, no telemetry, no account — the score
//! never leaves the profile (Oxide rules).
//!
//! Scoring is deliberately transparent: start at 100, each finding
//! deducts a fixed amount, every deduction is listed with a stable
//! `code` the UI can map to a settings deep-link. Guardrail defaults
//! (Shield on, HTTPS-only, 3p cookies blocked, GPC on, fingerprint
//! protection on) score 100 before extras are counted.

use crate::settings::{Settings, ShieldLevel, WebRtcPolicy};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Severity {
    Info,
    Low,
    Medium,
    High,
}

impl Severity {
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Info => "info",
            Severity::Low => "low",
            Severity::Medium => "medium",
            Severity::High => "high",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafetyFinding {
    /// Stable machine code, e.g. `shield_off` (UI deep-link key).
    pub code: &'static str,
    pub severity: Severity,
    pub message: String,
    pub deduction: u32,
}

/// Counts from other stores that a settings-only view cannot see.
/// All zero = "nothing known wrong" (the shell fills what it has).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct SafetyExtras {
    pub weak_passwords: usize,
    pub reused_passwords: usize,
    /// Sites where Shield is explicitly off.
    pub shield_off_sites: usize,
    /// Permission grants unused long enough to auto-revoke.
    pub stale_permissions: usize,
    /// Sites allowed camera/mic/location (sensitive grants).
    pub sensitive_permission_grants: usize,
    pub extensions_installed: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafetyCheckup {
    pub score: u32, // 0..=100
    pub findings: Vec<SafetyFinding>,
}

impl SafetyCheckup {
    pub fn grade(&self) -> &'static str {
        match self.score {
            90..=100 => "strong",
            75..=89 => "good",
            50..=74 => "fair",
            _ => "at_risk",
        }
    }
    pub fn high_severity(&self) -> Vec<&SafetyFinding> {
        self.findings.iter().filter(|f| f.severity == Severity::High).collect()
    }
}

pub fn run_checkup(settings: &Settings, extras: SafetyExtras) -> SafetyCheckup {
    let mut findings: Vec<SafetyFinding> = Vec::new();
    let mut add = |code, severity, message: String, deduction| {
        findings.push(SafetyFinding { code, severity, message, deduction });
    };

    if !settings.shield_enabled {
        add("shield_off", Severity::High,
            "Shield is off: ads and trackers are not blocked.".into(), 25);
    } else if settings.shield_level == ShieldLevel::Standard {
        add("shield_standard", Severity::Info,
            "Shield is on (standard). Aggressive blocks more, may break some sites.".into(), 0);
    }
    if !settings.https_only {
        add("https_only_off", Severity::High,
            "HTTPS-only mode is off: sites may load over plaintext HTTP.".into(), 15);
    }
    if !settings.block_third_party_cookies {
        add("third_party_cookies_allowed", Severity::Medium,
            "Third-party cookies are allowed: cross-site tracking is easier.".into(), 10);
    }
    if !settings.fingerprint_protection {
        add("fingerprint_protection_off", Severity::Medium,
            "Fingerprint protection is off.".into(), 8);
    }
    if !settings.global_privacy_control {
        add("gpc_off", Severity::Low,
            "Global Privacy Control is off: sites are not told not to sell/share data.".into(), 4);
    }
    if !settings.phishing_protection {
        add("phishing_protection_off", Severity::Medium,
            "Phishing/malware protection is off.".into(), 10);
    }
    match settings.webrtc_policy {
        WebRtcPolicy::AllowAll => add("webrtc_allow_all", Severity::Medium,
            "WebRTC can expose all network interfaces, including local IPs.".into(), 8),
        WebRtcPolicy::DefaultPublicInterfaceOnly | WebRtcPolicy::Disabled => {}
    }
    if settings.doh_provider == "off" {
        add("doh_off", Severity::Low,
            "DNS-over-HTTPS is off: DNS queries are visible to the network.".into(), 5);
    }
    if settings.extensions_in_private {
        add("extensions_in_private", Severity::Medium,
            "Extensions run in private windows and can see private browsing.".into(), 8);
    }
    if settings.site_popups == "allow" {
        add("popups_allowed", Severity::Low, "Pop-ups are allowed by default.".into(), 3);
    }
    for (field, value) in [
        ("notifications", &settings.site_notifications),
        ("camera", &settings.site_camera),
        ("microphone", &settings.site_microphone),
        ("location", &settings.site_location),
    ] {
        if value == "allow" {
            add("site_permission_default_allow", Severity::Medium,
                format!("{field} is allowed by default for every site."), 6);
        }
    }
    if extras.shield_off_sites > 0 {
        let n = extras.shield_off_sites;
        add("shield_site_exceptions", Severity::Low,
            format!("Shield is off for {n} site(s). Review per-site exceptions."),
            (n as u32).min(5));
    }
    if extras.weak_passwords > 0 {
        let n = extras.weak_passwords;
        add("weak_passwords", Severity::High,
            format!("{n} saved password(s) are weak. Change them."), (4 * n as u32).min(16));
    }
    if extras.reused_passwords > 0 {
        let n = extras.reused_passwords;
        add("reused_passwords", Severity::High,
            format!("{n} saved password(s) are reused across sites."), (4 * n as u32).min(16));
    }
    if extras.stale_permissions > 0 {
        let n = extras.stale_permissions;
        add("stale_permissions", Severity::Low,
            format!("{n} site permission(s) have not been used in a long time."),
            (n as u32).min(5));
    }
    if extras.sensitive_permission_grants > 0 {
        let n = extras.sensitive_permission_grants;
        add("sensitive_permission_grants", Severity::Info,
            format!("{n} site(s) can use camera/microphone/location."), 0);
    }
    // Highest severity first, then biggest deduction: the UI list order.
    findings.sort_by(|a, b| {
        b.severity.cmp(&a.severity).then(b.deduction.cmp(&a.deduction)).then(a.code.cmp(b.code))
    });
    let total_deduction: u32 = findings.iter().map(|f| f.deduction).sum();
    SafetyCheckup { score: 100u32.saturating_sub(total_deduction), findings }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guardrail_defaults_score_strong() {
        let checkup = run_checkup(&Settings::default(), SafetyExtras::default());
        assert_eq!(checkup.score, 100);
        assert_eq!(checkup.grade(), "strong");
        assert!(checkup.high_severity().is_empty());
    }

    #[test]
    fn risky_settings_deduct_and_sort() {
        let mut s = Settings::default();
        s.shield_enabled = false;
        s.https_only = false;
        s.block_third_party_cookies = false;
        s.site_camera = "allow".into();
        s.doh_provider = "off".into();
        let checkup = run_checkup(&s, SafetyExtras {
            weak_passwords: 2,
            reused_passwords: 1,
            shield_off_sites: 3,
            stale_permissions: 2,
            ..Default::default()
        });
        // 25+15+10+6+5 + weak 8 + reused 4 + exceptions 3 + stale 2 = 78
        assert_eq!(checkup.score, 22);
        assert_eq!(checkup.grade(), "at_risk");
        assert_eq!(checkup.findings[0].severity, Severity::High);
        let codes: Vec<_> = checkup.findings.iter().map(|f| f.code).collect();
        for expected in ["shield_off", "https_only_off", "weak_passwords", "reused_passwords"] {
            assert!(codes.contains(&expected), "{expected} in {codes:?}");
        }
        // Deductions always sum to 100 - score (transparent scoring).
        let sum: u32 = checkup.findings.iter().map(|f| f.deduction).sum();
        assert_eq!(100 - checkup.score, sum);
    }

    #[test]
    fn deductions_are_capped_per_category() {
        let checkup = run_checkup(&Settings::default(), SafetyExtras {
            weak_passwords: 100,
            shield_off_sites: 100,
            ..Default::default()
        });
        assert_eq!(checkup.score, 100 - 16 - 5);
        assert_eq!(checkup.grade(), "good");
    }
}
