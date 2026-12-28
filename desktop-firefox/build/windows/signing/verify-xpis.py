#!/usr/bin/env python3
"""Verify Oxide slice XPIs: manifest id/version + signature presence.

A Mozilla-signed XPI carries META-INF/mozilla.rsa (+ manifest.mf and
mozilla.sf). Unsigned XPIs install only where
xpinstall.signatures.required=false (ESR / Oxide's own fork build);
release Firefox refuses them. This script reports the truth per file
and never calls an unsigned XPI signed.

Usage:
  verify-xpis.py [xpi-or-dir ...] [--require-signed] [--json]
Default: ../../.. /dist/*.xpi (the 17 Oxide slices).
Exit: 0 ok, 1 problems (or unsigned with --require-signed), 2 usage.
"""
import argparse
import glob
import json
import os
import sys
import zipfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))


def inspect(path):
    info = {"file": os.path.basename(path), "path": path, "ok": False,
            "signed": False, "problems": []}
    try:
        z = zipfile.ZipFile(path)
    except Exception as e:
        info["problems"].append(f"not a zip: {e}")
        return info
    names = z.namelist()
    info["files"] = len(names)
    if len(names) > 10000:
        info["problems"].append("too many zip entries")
        return info
    if len(set(names)) != len(names):
        info["problems"].append("duplicate zip entries")
    total = sum(i.file_size for i in z.infolist())
    if total > 512 * 1024 * 1024:
        info["problems"].append("uncompressed size too large")
        return info
    info["signed"] = ("META-INF/mozilla.rsa" in names
                      and "META-INF/manifest.mf" in names)
    if "manifest.json" not in names:
        info["problems"].append("no manifest.json")
        return info
    try:
        raw = z.read("manifest.json")
        if len(raw) > 1024 * 1024:
            raise ValueError("manifest.json too large")
        m = json.loads(raw)
    except Exception as e:
        info["problems"].append(f"manifest.json unreadable: {e}")
        return info
    info["name"] = m.get("name")
    info["version"] = m.get("version")
    gecko = (m.get("browser_specific_settings") or {}).get("gecko") or {}
    info["id"] = gecko.get("id")
    if not info["id"]:
        info["problems"].append("no browser_specific_settings.gecko.id")
    elif info["file"] != info["id"] + ".xpi":
        # distribution/extensions requires filename == extension id.
        info["problems"].append(
            f"filename must be {info['id']}.xpi for distribution/extensions")
    if not info["version"]:
        info["problems"].append("no version in manifest")
    info["ok"] = not info["problems"]
    return info


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--require-signed", action="store_true")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    paths = []
    for p in args.paths or [os.path.join(ROOT, "dist")]:
        if os.path.isdir(p):
            paths.extend(sorted(glob.glob(os.path.join(p, "*.xpi"))))
        else:
            paths.append(p)
    if not paths:
        print("no .xpi files found", file=sys.stderr)
        return 2

    results = [inspect(p) for p in paths]
    ids = [r["id"] for r in results if r.get("id")]
    dupes = sorted({i for i in ids if ids.count(i) > 1})

    if args.json:
        print(json.dumps({"xpis": results, "duplicate_ids": dupes}, indent=2))
    else:
        for r in results:
            state = "SIGNED  " if r["signed"] else "UNSIGNED"
            print(f"{state} {r['file']:<32} {r.get('name') or '?'} "
                  f"{r.get('version') or '?'} id={r.get('id') or '?'} "
                  f"({r.get('files', 0)} files)")
            for prob in r["problems"]:
                print(f"         PROBLEM: {prob}")
        signed = sum(1 for r in results if r["signed"])
        print(f"\n{len(results)} XPIs: {signed} signed, "
              f"{len(results) - signed} unsigned")
        if dupes:
            print("duplicate ids:", ", ".join(dupes))

    bad = any(not r["ok"] for r in results) or bool(dupes)
    if args.require_signed and any(not r["signed"] for r in results):
        bad = True
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
