#!/usr/bin/env python3
"""Sign the Oxide slices via AMO (unlisted / self-distribution).

Route (i) of build/patches/extension-signing.md: each slice is
submitted to addons.mozilla.org as an *unlisted* add-on with
`web-ext sign --channel=unlisted`; AMO returns a signed XPI that
installs on release Firefox too. The slices are never listed publicly.

Needs Qasim's AMO API credentials (addons.mozilla.org -> Developer Hub
-> Manage API Keys). They are read from the environment only
(AMO_JWT_ISSUER / AMO_JWT_SECRET, or WEB_EXT_API_KEY /
WEB_EXT_API_SECRET), passed to web-ext through its own env vars, and
never printed, logged, or written to disk by this script.

Default is a dry run: prints the exact plan with secrets redacted and
checks prerequisites, without any network call.
  sign-amo.py                 # dry run
  sign-amo.py --execute       # real signing (network + AMO account)
  sign-amo.py --only shield,home
Signed XPIs land in build/windows/signing/signed/ (gitignored output;
copy them into distribution/extensions for packaging).
"""
import argparse
import os
import shutil
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
OUT = os.path.join(os.path.dirname(__file__), "signed")


def slices():
    """Slice source dirs: every top-level dir with a manifest.json whose
    gecko id ends in @oxide.orin."""
    import json
    found = []
    for name in sorted(os.listdir(ROOT)):
        manifest = os.path.join(ROOT, name, "manifest.json")
        if not os.path.isfile(manifest):
            continue
        try:
            m = json.load(open(manifest))
        except Exception:
            continue
        gid = ((m.get("browser_specific_settings") or {}).get("gecko") or {}).get("id", "")
        if gid.endswith("@oxide.orin"):
            found.append({"dir": name, "id": gid, "version": m.get("version")})
    return found


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--execute", action="store_true",
                    help="actually sign (default: dry run, no network)")
    ap.add_argument("--only", default="", help="comma list of slice dir names")
    args = ap.parse_args(argv)

    issuer = os.environ.get("AMO_JWT_ISSUER") or os.environ.get("WEB_EXT_API_KEY", "")
    secret = os.environ.get("AMO_JWT_SECRET") or os.environ.get("WEB_EXT_API_SECRET", "")
    web_ext = shutil.which("web-ext")

    todo = slices()
    if args.only:
        wanted = {s.strip() for s in args.only.split(",") if s.strip()}
        todo = [s for s in todo if s["dir"] in wanted]
    if not todo:
        print("no matching slices", file=sys.stderr)
        return 2

    print(f"{'SIGNING' if args.execute else 'DRY RUN'}: {len(todo)} slice(s), "
          f"channel=unlisted, output={OUT}")
    print(f"AMO issuer: {'set (redacted)' if issuer else 'NOT SET'}; "
          f"AMO secret: {'set (redacted)' if secret else 'NOT SET'}; "
          f"web-ext: {web_ext or 'NOT FOUND (npm i -g web-ext)'}")
    for s in todo:
        print(f"  {s['id']:<28} v{s['version']}  source={s['dir']}/")

    if not args.execute:
        print("\nDry run only. To sign for real, Qasim provides AMO keys:")
        print("  AMO_JWT_ISSUER=... AMO_JWT_SECRET=... "
              "python3 build/windows/signing/sign-amo.py --execute")
        print("Each slice version can be signed once; bump manifest "
              "version before re-signing a changed slice.")
        return 0

    if not issuer or not secret:
        print("refusing: AMO credentials not in environment", file=sys.stderr)
        return 2
    if not web_ext:
        print("refusing: web-ext not installed", file=sys.stderr)
        return 2

    os.makedirs(OUT, exist_ok=True)
    # Minimal env: web-ext/npm subprocesses must not inherit every
    # other secret in the release shell.
    env = {k: os.environ[k] for k in
           ("PATH", "HOME", "TMPDIR", "SystemRoot", "APPDATA",
            "LOCALAPPDATA", "USERPROFILE") if k in os.environ}
    env["WEB_EXT_API_KEY"] = issuer
    env["WEB_EXT_API_SECRET"] = secret
    failures = []
    for s in todo:
        cmd = [web_ext, "sign", "--channel=unlisted",
               "--source-dir", os.path.join(ROOT, s["dir"]),
               "--artifacts-dir", OUT,
               "--ignore-files", "tests/**", "native-host/**",
               "README.md", "*.test.js", "__pycache__/**"]
        print(f"signing {s['id']} ...")
        # Credentials travel via env only, never argv (visible in ps).
        r = subprocess.run(cmd, env=env)
        if r.returncode != 0:
            failures.append(s["id"])
    if failures:
        print("failed:", ", ".join(failures), file=sys.stderr)
        return 1
    print(f"done; verify with: python3 build/windows/signing/verify-xpis.py "
          f"{OUT} --require-signed")
    print("AMO names signed files by slug/version; rename each to "
          "<id>.xpi before distribution/extensions (verify-xpis checks).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
