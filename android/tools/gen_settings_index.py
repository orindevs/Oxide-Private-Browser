#!/usr/bin/env python3
"""Generates the Settings row index into lib/screens/settings_screen.dart.

Each sub-screen class with a no-argument const constructor contributes its SubScreen title (the
section) and every row title (`title: '...'`). The generated block sits between the markers
// BEGIN GENERATED SETTINGS INDEX and // END GENERATED SETTINGS INDEX. Run from the project root:
    python3 tools/gen_settings_index.py
Re-run after adding or renaming rows.
"""
import pathlib
import re

root = pathlib.Path(__file__).resolve().parent.parent
path = root / "lib/screens/settings_screen.dart"
src = path.read_text()

BEGIN = "// BEGIN GENERATED SETTINGS INDEX"
END = "// END GENERATED SETTINGS INDEX"
if BEGIN not in src or END not in src:
    raise SystemExit("markers missing in settings_screen.dart")

# Split the file into class blocks, starting at each top-level class declaration.
starts = [(m.start(), m.group(1)) for m in re.finditer(r"^class (\w+) ", src, re.M)]
blocks = {}
for i, (pos, name) in enumerate(starts):
    end = starts[i + 1][0] if i + 1 < len(starts) else len(src)
    blocks[name] = src[pos:end]

ROW_RE = re.compile(r"\btitle:\s*'([^'$\n]+)'")
SUB_RE = re.compile(r"SubScreen\(\s*title:\s*'([^'$\n]+)'")
entries = []
seen = set()
for name, block in blocks.items():
    if not name.startswith("_") or not name.endswith("Settings"):
        continue
    if not re.search(r"^\s*const " + re.escape(name) + r"\(\);", block, re.M):
        continue  # needs arguments: cannot be opened from the index
    # Consumer state classes carry the build method; include them in the same screen.
    state_block = blocks.get(name + "State", "")
    body = block + state_block
    sub = SUB_RE.search(body)
    if not sub:
        continue
    section = sub.group(1)
    for row in ROW_RE.finditer(body):
        title = row.group(1).strip().lstrip("+").strip()
        if not title or title == section:
            continue
        key = (section, title)
        if key in seen:
            continue
        seen.add(key)
        entries.append((section, title, name))

def dart(s: str) -> str:
    return "'" + s.replace("\\", "\\\\").replace("'", "\\'") + "'"

lines = [BEGIN + " (tools/gen_settings_index.py)", "List<_IndexEntry> _settingsIndex() => ["]
for section, title, cls in entries:
    lines.append(f"  _IndexEntry({dart(section)}, {dart(title)}, () => const {cls}()),")
lines.append("];")
lines.append(END)
generated = "\n".join(lines)

start = src.index(BEGIN)
stop = src.index(END) + len(END)
path.write_text(src[:start] + generated + src[stop:])
print(f"generated {len(entries)} row entries")
