#!/usr/bin/env python3
"""Restore binary assets (icons, fonts, wallpapers, native libraries).

Binary files are stored base64-encoded under binary-assets/ so this
repository could be published through a text-only route. Run once after
cloning, from the repository root:

    python3 tools/restore-binary-assets.py
"""
import base64
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "binary-assets")

def main() -> int:
    restored = 0
    entries = {}
    for dirpath, _dirs, files in os.walk(SRC):
        for name in files:
            if ".b64" not in name:
                continue
            src = os.path.join(dirpath, name)
            rel = os.path.relpath(src, SRC)
            base = rel.split(".b64")[0]
            entries.setdefault(base, []).append(src)
    for rel, parts in sorted(entries.items()):
        if True:
            dst = os.path.join(ROOT, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            blob = b"".join(open(p, "rb").read() for p in sorted(parts))
            data = base64.b64decode(blob)
            with open(dst, "wb") as fh:
                fh.write(data)
            restored += 1
    print(f"Restored {restored} binary assets.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
