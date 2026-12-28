#!/usr/bin/env python3
"""Fork route (ii): bundled slices as distribution extensions.

Converts dist/*.xpi into the install-tree layout the branded Oxide
build ships:

  <out>/distribution/extensions/<id>.xpi   (filename == extension id)
  <out>/distribution/policies.json         (copied from build/)
  <out>/oxide-signing-prefs.js             (default prefs snippet)

With xpinstall.signatures.required=false (allowed on ESR and in
Oxide's own fork; NOT on release Firefox) the unsigned slices install
from distribution/extensions into every new profile and start enabled
via extensions.autoDisableScopes=0 / enabledScopes=15 (already in
profile/user.js). This is the preferred route for bundled slices: no
AMO account, no per-release signing round-trip. AMO signing
(sign-amo.py) remains the route if Oxide ever ships on stock release
Firefox. True built-in system add-ons (omni.ja) need the fork patch
sketched in build/patches/extension-signing.md.

Usage: make-distribution.py [--out DIR] [--signed-dir DIR]
  --signed-dir: take XPIs from there instead of dist/ (AMO output,
  already renamed to <id>.xpi).
"""
import argparse
import glob
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
import importlib.util
_spec = importlib.util.spec_from_file_location(
    "verify_xpis", os.path.join(HERE, "verify-xpis.py"))
_verify = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_verify)
inspect = _verify.inspect


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--out", default=os.path.join(HERE, "distribution-out"))
    ap.add_argument("--signed-dir", default="")
    args = ap.parse_args(argv)

    src = args.signed_dir or os.path.join(ROOT, "dist")
    xpis = sorted(glob.glob(os.path.join(src, "*.xpi")))
    if not xpis:
        print(f"no XPIs in {src}", file=sys.stderr)
        return 2

    ext_dir = os.path.join(args.out, "distribution", "extensions")
    os.makedirs(ext_dir, exist_ok=True)
    manifest_rows = []
    problems = []
    for path in xpis:
        info = inspect(path)
        if not info["ok"]:
            problems.append((info["file"], info["problems"]))
            continue
        dest = os.path.join(ext_dir, info["id"] + ".xpi")
        shutil.copyfile(path, dest)
        manifest_rows.append({"id": info["id"], "name": info["name"],
                              "version": info["version"],
                              "signed": info["signed"]})
        print(f"{'SIGNED  ' if info['signed'] else 'UNSIGNED'} "
              f"distribution/extensions/{info['id']}.xpi v{info['version']}")

    policies_src = os.path.join(ROOT, "build", "distribution", "policies.json")
    if os.path.isfile(policies_src):
        shutil.copyfile(policies_src,
                        os.path.join(args.out, "distribution", "policies.json"))
        print("distribution/policies.json (from build/distribution)")

    prefs = """\
// Oxide bundled-extension prefs (branded fork / ESR only).
// Unsigned bundled slices install because signature enforcement is
// off in Oxide's own build; release Firefox ignores this pref.
// See build/patches/extension-signing.md before changing.
pref("xpinstall.signatures.required", false);
pref("extensions.autoDisableScopes", 0);
pref("extensions.enabledScopes", 15);
pref("extensions.installDistroAddons", true);
pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
"""
    with open(os.path.join(args.out, "oxide-signing-prefs.js"), "w") as f:
        f.write(prefs)
    with open(os.path.join(args.out, "bundled-extensions.json"), "w") as f:
        json.dump(manifest_rows, f, indent=2)
        f.write("\n")
    print(f"{len(manifest_rows)} extensions -> {ext_dir}")
    if problems:
        for name, probs in problems:
            print(f"SKIPPED {name}: {'; '.join(probs)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
