//! Windows: embed the Oxide icon + version info into oxide-app.exe so
//! Explorer, the taskbar, shortcuts and Alt-Tab show the real logo
//! (previously the exe had no icon resource at all). No extra crates:
//! rc.exe from the Windows SDK compiles oxide.rc, link.exe picks it up.
//! Non-Windows targets: no-op. Missing rc.exe: warn, never fail the build.

use std::path::PathBuf;
use std::process::Command;

fn find_rc() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("RC") {
        let p = PathBuf::from(p);
        if p.exists() {
            return Some(p);
        }
    }
    // Windows Kits: C:\Program Files (x86)\Windows Kits\10\bin\<ver>\x64\rc.exe
    for base in [
        r"C:\Program Files (x86)\Windows Kits\10\bin",
        r"C:\Program Files\Windows Kits\10\bin",
    ] {
        let mut versions: Vec<PathBuf> = std::fs::read_dir(base)
            .map(|rd| rd.flatten().map(|e| e.path()).collect())
            .unwrap_or_default();
        versions.sort();
        for v in versions.iter().rev() {
            for arch in ["x64", "x86"] {
                let rc = v.join(arch).join("rc.exe");
                if rc.exists() {
                    return Some(rc);
                }
            }
        }
        let rc = PathBuf::from(base).join("x64").join("rc.exe");
        if rc.exists() {
            return Some(rc);
        }
    }
    None
}

fn main() {
    println!("cargo:rerun-if-changed=oxide.rc");
    println!("cargo:rerun-if-changed=../../packaging/windows/oxide-desktop.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap());
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap());
    let res = out.join("oxide.res");
    let Some(rc) = find_rc() else {
        println!("cargo:warning=rc.exe not found; oxide-app.exe will have no embedded icon");
        return;
    };
    let status = Command::new(&rc)
        .arg("/nologo")
        .arg(format!("/fo{}", res.display()))
        .arg(manifest.join("oxide.rc"))
        .status();
    match status {
        Ok(s) if s.success() && res.exists() => {
            println!("cargo:rustc-link-arg-bins={}", res.display());
        }
        other => {
            println!("cargo:warning=rc.exe failed ({other:?}); exe will have no embedded icon");
        }
    }
}
