#!/usr/bin/env python3
"""Stage / verify the Oxide payload that must ship beside the binary.

One scripted route (CRIT-01) instead of the manual copy list that
used to live in build/README.md -- a fresh install must equal the
shipped build, so every piece is copied from source here and
verified by hash, never hand-copied:

  autoconfig/native/onboarding  oxide.cfg, oxide-native.js,
                                oxide-onboarding.js beside the binary
  fonts + wallpapers            fonts/, wallpapers/ beside the binary
  engine/browser logos          engine-logos/, browser-logos/ beside
                                the binary (original favicons; the
                                0.1.0 zip carried them only by manual
                                copy -- omitting them here was a
                                staging gap, defect 18/25)
  autoconfig loader             defaults/pref/autoconfig.js +
                                defaults/pref/oxide-signing-prefs.js
                                (was hand-copied in 0.1.0; apply-
                                branding staged it under distribution/
                                where nothing loads it)
  profile template              defaults/profile/user.js + chrome/
  distribution                  distribution/policies.json +
                                distribution/extensions/<id>.xpi for
                                exactly the bundled-extensions list,
                                rebuilt fresh from slice source
  Tor / vault native hosts      tor/ + vault/ host files (installer
                                registers them HKCU via the .nsh
                                macros; a zip package carries the
                                files, registration is installer-side)

Usage:
  stage-package.py --package DIR [--require-tor-bundle]
      Rebuild XPIs, stage payload into DIR (a mach-package output
      dir / extracted zip), then verify.
  stage-package.py --verify DIR [--require-tor-bundle]
      Verify DIR already carries the exact payload (hashes vs
      source, exact XPI set). Exit 1 listing every mismatch.
  stage-package.py --payload DIR
      Stage payload into DIR only (apply-branding.sh uses this to
      feed the NSIS installer payload).
"""
import argparse
import hashlib
import json
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"

# (source relative to repo root, destination relative to package)
FILES = [
    ("build/autoconfig/oxide.cfg", "oxide.cfg"),
    ("build/autoconfig/oxide-native.js", "oxide-native.js"),
    ("build/autoconfig/oxide-onboarding.js", "oxide-onboarding.js"),
    ("build/autoconfig/autoconfig.js", "defaults/pref/autoconfig.js"),
    ("packaging/oxide-signing-prefs.js",
     "defaults/pref/oxide-signing-prefs.js"),
    ("profile/user.js", "defaults/profile/user.js"),
    ("build/distribution/policies.json", "distribution/policies.json"),
    ("private-tor/native-host/oxide-tor-host.py", "tor/oxide-tor-host.py"),
    ("build/windows/tor/oxide-tor-host.cmd", "tor/oxide-tor-host.cmd"),
    ("build/windows/vault-keychain/oxide_vault_keychain.py",
     "vault/oxide_vault_keychain.py"),
    ("build/windows/vault-keychain/oxide_vault_keychain.bat",
     "vault/oxide_vault_keychain.bat"),
]
TREES = [
    ("build/autoconfig/fonts", "fonts"),
    ("build/autoconfig/wallpapers", "wallpapers"),
    ("build/autoconfig/engine-logos", "engine-logos"),
    ("build/autoconfig/browser-logos", "browser-logos"),
    ("profile/chrome", "defaults/profile/chrome"),
]


def bundled_ids():
    data = json.loads((ROOT / "packaging/bundled-extensions.json")
                      .read_text())
    ids = []
    for row in data:
        ext_id = row.get("id", "") if isinstance(row, dict) else ""
        if not re.fullmatch(r"[A-Za-z0-9._-]+@[A-Za-z0-9._-]+",
                            ext_id) or ".." in ext_id:
            raise SystemExit(f"error: bad bundled extension id "
                             f"{ext_id!r}")
        if ext_id in ids:
            raise SystemExit(f"error: duplicate bundled id {ext_id!r}")
        ids.append(ext_id)
    return ids


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def rebuild_xpis():
    """Always rebuild: stale dist/ must never ship silently."""
    r = subprocess.run([sys.executable, str(ROOT / "build-xpis.py")],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout[-3000:], r.stderr[-3000:], file=sys.stderr)
        raise SystemExit("error: build-xpis.py failed; not staging")
    # Encrypted-store copies must stay verbatim (duplicate-engine
    # guard): shared/ is canonical, library/ carries the copy its
    # XPI loads. Drift = two engines, fail here.
    if sha(ROOT / "shared/oxide-encrypted-store.js") != \
            sha(ROOT / "library/oxide-encrypted-store.js"):
        raise SystemExit("error: library/oxide-encrypted-store.js "
                         "drifted from shared/ copy")


def check_dest(dest):
    # Check the UNRESOLVED absolute path for symlinks: resolve()
    # first would hide every link it followed.
    absolute = dest if dest.is_absolute() else pathlib.Path.cwd() / dest
    cur = pathlib.Path(absolute.anchor)
    for part in absolute.parts[1:]:
        cur = cur / part
        if cur.is_symlink():
            raise SystemExit(f"error: destination contains a symlink: {cur}")
    resolved = dest.resolve()
    forbidden = {pathlib.Path("/").resolve(),
                 pathlib.Path.home().resolve(), ROOT.resolve(),
                 ROOT.parent.resolve()}
    if resolved in forbidden or len(resolved.parts) < 3:
        raise SystemExit(f"error: refusing to stage into {resolved}")
    # Staging deletes/replaces trees: never inside the source
    # tree, and never a parent of it.
    root = ROOT.resolve()
    if root in resolved.parents or resolved in root.parents:
        raise SystemExit(f"error: refusing to stage into {resolved} "
                         "(inside or containing the source tree)")
    return resolved


def stage(dest, require_tor_bundle=False):
    dest = check_dest(dest)
    dest.mkdir(parents=True, exist_ok=True)
    for src_rel, dst_rel in FILES:
        src = ROOT / src_rel
        if not src.is_file():
            raise SystemExit(f"error: payload source missing: {src_rel}")
        dst = dest / dst_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
    for src_rel, dst_rel in TREES:
        src = ROOT / src_rel
        if not src.is_dir():
            raise SystemExit(f"error: payload tree missing: {src_rel}")
        dst = dest / dst_rel
        if dst.is_symlink():
            raise SystemExit(f"error: staged tree is a symlink: {dst}")
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(src, dst,
                        ignore=shutil.ignore_patterns("__pycache__"))
    # Exact XPI set: clear staged extensions first so a retired
    # slice cannot linger in the package.
    ext_dir = dest / "distribution/extensions"
    ext_dir.mkdir(parents=True, exist_ok=True)
    for old in ext_dir.glob("*.xpi"):
        old.unlink()
    for ext_id in bundled_ids():
        xpi = ROOT / "dist" / f"{ext_id}.xpi"
        if not xpi.is_file():
            raise SystemExit(f"error: bundled XPI missing after "
                             f"rebuild: {xpi.name}")
        shutil.copyfile(xpi, ext_dir / xpi.name)
    # Tor bundle is fetched+verified on Windows (not in repo).
    bundle = BUILD / "windows/tor/bundle"
    if bundle.is_dir():
        dst = dest / "tor"
        for item in bundle.iterdir():
            target = dst / item.name
            if item.is_symlink() or target.is_symlink():
                raise SystemExit("error: Tor bundle contains a symlink")
            if item.is_dir():
                for nested in item.rglob("*"):
                    if nested.is_symlink():
                        raise SystemExit(
                            "error: Tor bundle contains a symlink: "
                            f"{nested}")
                if target.exists():
                    shutil.rmtree(target)
                shutil.copytree(item, target)
            else:
                shutil.copyfile(item, target)
    elif require_tor_bundle:
        raise SystemExit("error: Tor bundle missing "
                         "(build/windows/tor/bundle) -- fetch it with "
                         "Fetch-TorExpertBundle.ps1 before packaging; "
                         "refusing to stage a Tor-less package")
    else:
        print("warning: Tor bundle not staged (not fetched); "
              "installer build will fail loudly until it is",
              file=sys.stderr)
    # Embeddable Python for the Tor + Vault native hosts. Neither
    # host can run on a PC without Python unless this ships; the
    # 0.1.0 zip had tor/python only by manual copy and no vault/
    # at all (Vault unavailable, defect 19). Stage the same runtime
    # into both host dirs from build/windows/python-embed/python
    # (python.org embeddable zip, unpacked at packaging time; not
    # in repo). --require-tor-bundle makes its absence fatal.
    embed = BUILD / "windows/python-embed/python"
    if (embed / "python.exe").is_file():
        for host in ("tor", "vault"):
            dst = dest / host / "python"
            if dst.exists():
                shutil.rmtree(dst)
            shutil.copytree(embed, dst)
    elif require_tor_bundle:
        raise SystemExit("error: embeddable Python missing "
                         "(build/windows/python-embed/python/"
                         "python.exe) -- Tor/Vault hosts cannot run "
                         "on a PC without Python; refusing to stage")
    else:
        print("warning: embeddable Python not staged "
              "(build/windows/python-embed/python) -- Tor/Vault "
              "hosts will only work where py/python exists",
              file=sys.stderr)


def verify(dest, require_tor_bundle=False):
    dest = check_dest(dest)
    problems = []
    for src_rel, dst_rel in FILES:
        src, dst = ROOT / src_rel, dest / dst_rel
        if not dst.is_file():
            problems.append(f"missing {dst_rel}")
        elif sha(src) != sha(dst):
            problems.append(f"stale/different {dst_rel} "
                            f"(not the source {src_rel})")
    for src_rel, dst_rel in TREES:
        src = ROOT / src_rel
        for f in sorted(src.rglob("*")):
            if not f.is_file() or "__pycache__" in f.parts:
                continue
            dst = dest / dst_rel / f.relative_to(src)
            if not dst.is_file():
                problems.append(f"missing {dst_rel}/"
                                f"{f.relative_to(src)}")
            elif sha(f) != sha(dst):
                problems.append(f"stale/different {dst_rel}/"
                                f"{f.relative_to(src)}")
        # Exact tree set: a planted extra file must not verify.
        src_files = {str(f.relative_to(src)) for f in src.rglob("*")
                     if f.is_file() and "__pycache__" not in f.parts}
        dst_root = dest / dst_rel
        dst_files = {str(f.relative_to(dst_root))
                     for f in dst_root.rglob("*") if f.is_file()} \
            if dst_root.is_dir() else set()
        for extra in sorted(dst_files - src_files):
            problems.append(f"unexpected extra {dst_rel}/{extra}")
    ext_dir = dest / "distribution/extensions"
    staged = sorted(p.name for p in ext_dir.glob("*.xpi")) \
        if ext_dir.is_dir() else []
    expected = sorted(f"{i}.xpi" for i in bundled_ids())
    if staged != expected:
        problems.append(f"distribution/extensions set mismatch: "
                        f"staged={staged} expected={expected}")
    else:
        for name in expected:
            if sha(ROOT / "dist" / name) != sha(ext_dir / name):
                problems.append(f"stale XPI {name} (differs from "
                                f"fresh dist/ build)")
    if require_tor_bundle and not (dest / "tor/tor/tor.exe").is_file():
        problems.append("missing tor/tor/tor.exe (Tor bundle)")
    if require_tor_bundle:
        for host in ("tor", "vault"):
            if not (dest / host / "python/python.exe").is_file():
                problems.append(f"missing {host}/python/python.exe "
                                "(embeddable Python for native host)")
    # Search-engine favicons (defect 18): policy IconURLs must decode
    # to the exact original engine-logos files, names unique, and
    # RemoveAll set -- otherwise stock built-ins duplicate the Add
    # set (Google/DuckDuckGo/... listed twice) or show generic icons.
    try:
        import base64 as _b64
        pol = json.loads((dest / "distribution/policies.json")
                         .read_text())
        se = pol["policies"]["SearchEngines"]
        names = [e["Name"] for e in se["Add"]]
        if len(names) != len(set(names)):
            problems.append(f"duplicate policy search engines: {names}")
        if se.get("RemoveAll") is not True:
            problems.append("SearchEngines.RemoveAll not true "
                            "(stock engines duplicate the Add set)")
        logo_files = {f.stem: f for f in
                      (BUILD / "autoconfig/engine-logos").iterdir()
                      if f.suffix in (".png", ".jpg")}
        for e in se["Add"]:
            icon = e.get("IconURL", "")
            src = logo_files.get(e["Name"].lower())
            if src is None or not icon.startswith("data:image/"):
                problems.append(f"engine {e['Name']}: no bundled "
                                "original favicon IconURL")
            elif _b64.b64decode(icon.split(",", 1)[1]) != \
                    src.read_bytes():
                problems.append(f"engine {e['Name']}: IconURL is not "
                                f"the original {src.name}")
    except Exception as exc:  # unreadable policies = failed verify
        problems.append(f"policies search-engine check failed: {exc}")
    return problems


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--package", metavar="DIR")
    ap.add_argument("--payload", metavar="DIR")
    ap.add_argument("--verify", metavar="DIR")
    ap.add_argument("--require-tor-bundle", action="store_true")
    args = ap.parse_args(argv)
    if sum(bool(x) for x in (args.package, args.payload,
                             args.verify)) != 1:
        ap.error("exactly one of --package/--payload/--verify")
    dest = pathlib.Path(args.package or args.payload or args.verify)
    if not args.verify:
        rebuild_xpis()
        stage(dest, args.require_tor_bundle)
        print(f"staged Oxide payload into {dest}")
    problems = verify(dest, args.require_tor_bundle)
    if problems:
        print("payload verification FAILED:", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1
    print(f"payload verified: {dest} carries autoconfig/native/"
          f"onboarding, fonts, wallpapers, profile template, "
          f"policies, {len(bundled_ids())} fresh XPIs, engine/browser "
          f"logos, Tor+vault hosts")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
