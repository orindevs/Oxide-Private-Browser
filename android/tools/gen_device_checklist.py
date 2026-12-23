#!/usr/bin/env python3
"""Builds docs/DEVICE_TEST_CHECKLIST.md from the status column of FEATURE_PLAN.md (10.11).

Every row whose status says "device-untested" (or "Available, device-untested") becomes a checkbox,
grouped by phase. Re-run after the plan changes:  python3 tools/gen_device_checklist.py
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLAN = ROOT / "FEATURE_PLAN.md"
OUT = ROOT / "docs" / "DEVICE_TEST_CHECKLIST.md"

HEADER = """# Device test checklist (Oxide Browser)

Device testing is the last step of the project, as agreed. Work through this list on a real Android phone.
Generated from `FEATURE_PLAN.md` by `tools/gen_device_checklist.py`. Do not edit by hand.

## Before you start

- Use an Android phone running Android 8.0 or newer, with Wi-Fi and mobile data.
- Install the release build. Keep a second phone or a second Wi-Fi network for the sync tests (7.12).
- For Tor tests (6.x, 7.x onion), allow the phone to reach the Tor network. Bridges need a bridge line.
- For fingerprint and face tests (7.x vault), enrol at least one biometric on the phone.
- Record each result as Pass, Fail or Not tested, with a short note. A Fail gets a note with the steps to reproduce it.

## How to mark results

Tick the box when the item works as the plan describes. Leave it empty when it fails or was not tested,
and write the reason under the item.

"""

ROW = re.compile(r"^\|\s*(\d+\.\d+)\s*\|\s*(.+?)\s*\|\s*(.+?)\s*\|\s*$")
PHASE = re.compile(r"^## (Phase \d+ .*?)\s*$")


def main() -> None:
    sections: list[tuple[str, list[tuple[str, str]]]] = []
    current = None
    for line in PLAN.read_text(encoding="utf-8").splitlines():
        m = PHASE.match(line)
        if m:
            current = (m.group(1), [])
            sections.append(current)
            continue
        if current is None:
            continue
        r = ROW.match(line)
        if not r:
            continue
        num, feature, status = r.group(1), r.group(2), r.group(3)
        if "device-untested" in status:
            current[1].append((num, feature))

    lines = [HEADER]
    total = 0
    for title, items in sections:
        if not items:
            continue
        lines.append(f"## {title}\n")
        for num, feature in items:
            total += 1
            feature = feature.replace("|", "/")
            lines.append(f"- [ ] **{num}** {feature}")
            lines.append("  - Result:  Notes:")
        lines.append("")
    lines.insert(1, f"Total items to test: {total}.\n")
    OUT.write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8")
    print(f"wrote {OUT} with {total} items")


if __name__ == "__main__":
    main()
