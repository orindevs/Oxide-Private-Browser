#!/usr/bin/env python3
"""Build unsigned Oxide Firefox XPIs into dist/ and verify them.

Deterministic zips (sorted entries, fixed 1980-01-01 timestamp, deflate).
Excludes README.md (docs) and reader/prefs.js (profile prefs, not extension code).
Unsigned: loadable in ESR/dev builds with xpinstall.signatures.required=false,
NOT installable in release Firefox. See TEST-REPORT.md.
"""
import hashlib, json, pathlib, re, subprocess, sys, zipfile

ROOT = pathlib.Path(__file__).resolve().parent
DIST = ROOT / "dist"
SLICES = ["burn", "downloads", "home", "identity", "library",
          "onboarding", "private-tor", "profiles", "reader", "settings",
          "shield", "site", "spaces", "sync", "tabs", "tools", "vault"]
EXCLUDE = {"README.md", "prefs.js", ".DS_Store"}
EXCLUDE_DIRS = {"tests", "native-host", "__pycache__"}
SECRET_RE = re.compile(
    r"(^|\.)(env|key|pem|p12|pfx|keystore|jks)$|"
    r"credential|secret|private[-_]?key|id_rsa|id_ed25519|\.env",
    re.I)
def excluded(p):
    return p.name in EXCLUDE or p.name.endswith(".test.js") or bool(EXCLUDE_DIRS & set(p.parts))
FIXED_DATE = (1980, 1, 1, 0, 0, 0)

def manifest_refs(m):
    refs = []
    if "options_ui" in m: refs.append(m["options_ui"]["page"])
    for k in ("browser_action", "sidebar_action"):
        if k in m:
            for f in ("default_popup", "default_panel", "default_icon"):
                v = m[k].get(f)
                if isinstance(v, str): refs.append(v)
                elif isinstance(v, dict): refs += list(v.values())
    refs += m.get("background", {}).get("scripts", [])
    refs += list(m.get("chrome_url_overrides", {}).values())
    if isinstance(m.get("icons"), dict): refs += list(m["icons"].values())
    return refs

def local_refs(slice_dir):
    """Local src/href/url() refs in html/css; must resolve inside the slice."""
    bad = []
    for f in sorted(slice_dir.rglob("*")):
        if not f.is_file() or f.suffix not in (".html", ".css"):
            continue
        text = f.read_text(errors="ignore")
        refs = re.findall(r'(?:src|href)="([^"#]+)"', text)
        refs += re.findall(r'url\((?!data:)([^)]+)\)', text)
        for r in refs:
            r = r.strip("\"' ")
            if not r or r.startswith(("${",)):
                continue
            if r.startswith(("http://", "https://", "//")):
                bad.append(f"{f.name}: remote resource in extension page: {r}")
                continue
            if r.startswith("data:"):
                continue
            target = (f.parent / r.split("?")[0]).resolve()
            if slice_dir.resolve() not in target.parents and target != slice_dir.resolve():
                bad.append(f"{f.name}: escapes slice: {r}")
            elif not target.exists():
                bad.append(f"{f.name}: missing: {r}")
    return bad

def main():
    DIST.mkdir(exist_ok=True)
    errors, rows = [], []
    seen_gids = {}
    for slug in SLICES:
        slice_error_start = len(errors)
        d = ROOT / slug
        mpath = d / "manifest.json"
        if not mpath.exists():
            errors.append(f"{slug}: no manifest.json"); continue
        try:
            m = json.loads(mpath.read_text())
        except Exception as e:
            errors.append(f"{slug}: manifest JSON invalid: {e}"); continue
        for field in ("manifest_version", "name", "version"):
            if field not in m: errors.append(f"{slug}: manifest missing {field}")
        gid = m.get("browser_specific_settings", {}).get("gecko", {}).get("id", "")
        if not re.fullmatch(r"[A-Za-z0-9._-]+@[A-Za-z0-9._-]+", gid or "") \
                or ".." in (gid or ""):
            errors.append(f"{slug}: bad/missing gecko id {gid!r}")
        elif gid in seen_gids:
            errors.append(f"{slug}: duplicate gecko id {gid!r} "
                          f"(also {seen_gids[gid]})")
        else:
            seen_gids[gid] = slug
        for ref in manifest_refs(m):
            if not (d / ref).exists():
                errors.append(f"{slug}: manifest ref missing: {ref}")
        errors += [f"{slug}: {b}" for b in local_refs(d)]
        for js in sorted(d.rglob("*.js")):
            if js.name in EXCLUDE: continue
            r = subprocess.run(["node", "--check", str(js)],
                               capture_output=True, text=True)
            if r.returncode != 0:
                errors.append(f"{slug}: JS syntax {js.name}: {r.stderr.strip()[:200]}")
        files = []
        for p in sorted(d.rglob("*")):
            rel = p.relative_to(d)
            if excluded(rel):
                continue
            if p.is_symlink() or any(
                    (d / part).is_symlink()
                    for part in [pathlib.Path(*rel.parts[:i + 1])
                                 for i in range(len(rel.parts))]):
                errors.append(f"{slug}: symlink in slice: {rel}")
                continue
            if not p.is_file():
                continue
            if SECRET_RE.search(p.name):
                errors.append(f"{slug}: secret-like file in slice: {rel}")
                continue
            if d.resolve() not in p.resolve().parents:
                errors.append(f"{slug}: file escapes slice: {rel}")
                continue
            files.append(p)
        if len(errors) > slice_error_start:
            print(f"{slug:12s} SKIPPED (errors above)")
            continue
        out = DIST / f"{gid}.xpi"
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for p in files:
                info = zipfile.ZipInfo(str(p.relative_to(d)), FIXED_DATE)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                z.writestr(info, p.read_bytes())
        # verify the zip we just wrote
        with zipfile.ZipFile(out) as z:
            bad = z.testzip()
            names = z.namelist()
            if bad: errors.append(f"{slug}: zip CRC bad: {bad}")
            if "manifest.json" not in names:
                errors.append(f"{slug}: manifest.json not at zip root")
            else:
                zm = json.loads(z.read("manifest.json"))
                if zm != m: errors.append(f"{slug}: zipped manifest != source")
            if any(n.startswith("/") or ".." in pathlib.PurePosixPath(n).parts
                   for n in names):
                errors.append(f"{slug}: unsafe zip entry")
        sha = hashlib.sha256(out.read_bytes()).hexdigest()
        rows.append((slug, gid, m.get("version", "?"), out.name, out.stat().st_size,
                     len(names), sha))
        print(f"{slug:12s} {out.name:32s} {out.stat().st_size:7d} B  "
              f"{len(names):2d} files  sha256 {sha}")
    (DIST / "SHA256SUMS").write_text(
        "".join(f"{r[6]}  {r[3]}\n" for r in rows))
    if errors:
        print("\nERRORS:", *errors, sep="\n  "); return 1
    print(f"\nOK: {len(rows)} XPIs in {DIST} (unsigned)")
    return 0

if __name__ == "__main__":
    sys.exit(main())
