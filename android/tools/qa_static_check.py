#!/usr/bin/env python3
"""Oxide Browser static QA. No Flutter/Gradle build is run (APK builds are out of scope).

Checks:
  1. No Material icons (Icons.*, Icon(, CupertinoIcons) in lib/
  2. Every OxideIcon / iconName reference resolves to OxideIcon.lucide (or the brand shield)
  3. Font families are Google Sans Flex (decision D8), JetBrains Mono and Inter only
  4. Relative Dart imports resolve to files
  5. pubspec asset + font paths exist
  6. Kotlin: balanced braces/parens; package matches folder; R.drawable refs exist
  7. No APK/AAB build commands in project code (docs may mention the ban)
  8. Zero-telemetry: no analytics/crash SDK identifiers
  9. settings_json.dart is in sync with settings_model.dart
 10. Generated settings JSON covers every SettingsState field
"""
import pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
errors, warnings = [], []

def files(pattern, base=ROOT):
    return sorted(p for p in base.rglob(pattern) if "build" not in p.parts and ".dart_tool" not in p.parts)

dart = files("*.dart", ROOT / "lib")
kotlin = files("*.kt", ROOT / "android")

# 1. Material / generic icons
for f in dart:
    t = f.read_text()
    for pat in [r"\bIcons\.", r"\bCupertinoIcons\b", r"\bIcon\("]:
        if f.name == "oxide_icon.dart" and pat == r"\bIcon\(":
            continue  # the single sanctioned wrapper: Icon(LucideIcons.x) lives only in OxideIcon
        if re.search(pat, t):
            errors.append(f"[icons] {f.relative_to(ROOT)} uses generic icon pattern {pat}")
    # IconButton is allowed only as a tap container around an OxideIcon glyph.
    lines = t.splitlines()
    for i, line in enumerate(lines):
        if re.search(r"\bIconButton\(", line):
            window = "\n".join(lines[i:i + 8])
            if "OxideIcon(" not in window:
                errors.append(f"[icons] {f.relative_to(ROOT)}:{i+1} IconButton without an OxideIcon glyph")

# 2. Icon references
icon_dir = ROOT / "assets/icons"
# Icon names are the keys of OxideIcon.lucide. Since 15 Dec 2026 the shield is a Lucide glyph too; only the logo is SVG.
oxide_icon_src = (ROOT / "lib/widgets/oxide_icon.dart").read_text()
map_body = re.search(r"static const Map<String, IconData> lucide = \{(.*?)\};", oxide_icon_src, re.S)
icon_names = set(re.findall(r"'([a-z0-9_]+)':\s*LucideIcons\.", map_body.group(1))) if map_body else set()
if "oxide_shield" not in icon_names:
    errors.append("[icons] OxideIcon.lucide has no 'oxide_shield' entry")
if len(icon_names) < 40:
    errors.append("[icons] OxideIcon.lucide map is empty or unreadable")
# Only the brand logo may remain in assets/icons; every other glyph is Lucide.
for svg in icon_dir.glob("ic_*.svg"):
    if svg.name != "ic_oxide_logo.svg":
        errors.append(f"[icons] non-brand SVG {svg.name} should be replaced by a Lucide icon and deleted")
refs = set()
for f in dart:
    t = f.read_text()
    for m in re.finditer(r"OxideIcon\(([^;]*?)(?:,\s*(?:size|color)|\))", t, re.S):
        for name in re.findall(r"'([a-z0-9_]+)'", m.group(1)):
            refs.add((name, f.relative_to(ROOT)))
    for m in re.finditer(r"iconName:\s*'([a-z0-9_]+)'", t):
        refs.add((m.group(1), f.relative_to(ROOT)))
    for m in re.finditer(r"SvgPicture\.asset\('([^']+)'", t):
        if not (ROOT / m.group(1)).exists():
            errors.append(f"[svg] {f.relative_to(ROOT)} missing asset {m.group(1)}")
for name, where in sorted(refs, key=lambda x: x[0]):
    if name not in icon_names:
        errors.append(f"[icons] {where}: OxideIcon('{name}') is not in OxideIcon.lucide")
print(f"icons: {len(icon_names)} icon names, {len(refs)} references checked")

# 3. Fonts
allowed_families = {"OxideTypography.ui", "OxideTypography.mono", "Inter", "JetBrainsMono", "GoogleSansFlex"}
for f in dart:
    if f.name == "oxide_typography.dart":
        continue  # defines the Inter / JetBrains Mono constants themselves
    for m in re.finditer(r"fontFamily:\s*([^,\)\n]+)", f.read_text()):
        fam = m.group(1).strip()
        if fam not in allowed_families:
            errors.append(f"[fonts] {f.relative_to(ROOT)} uses fontFamily {fam}")
typo = (ROOT / "lib/theme/oxide_typography.dart").read_text()
for fam in re.findall(r"static const String (?:ui|mono)\s*=\s*'([^']+)'", typo):
    if fam not in {"Inter", "JetBrainsMono", "GoogleSansFlex"}:
        errors.append(f"[fonts] OxideTypography family '{fam}' is not Google Sans Flex / JetBrains Mono / Inter")

# 4. Relative imports
for f in dart:
    for m in re.finditer(r"^import '(\.[^']+)';", f.read_text(), re.M):
        target = (f.parent / m.group(1)).resolve()
        if not target.exists():
            errors.append(f"[imports] {f.relative_to(ROOT)} imports missing {m.group(1)}")

# 5a. Font files are real TrueType/OpenType (an HTML error page once shipped as a .ttf)
for ttf in sorted((ROOT / "assets/fonts").glob("*.ttf")):
    head = ttf.read_bytes()[:4]
    if head not in (b"\x00\x01\x00\x00", b"OTTO", b"true"):
        errors.append(f"[fonts] {ttf.relative_to(ROOT)} is not a TrueType/OpenType file (magic {head!r})")

# 5. pubspec assets/fonts
pub = (ROOT / "pubspec.yaml").read_text()
for path in re.findall(r"asset:\s*(\S+)", pub) + re.findall(r"^\s+-\s+(assets/\S+)", pub, re.M):
    if not (ROOT / path).exists():
        errors.append(f"[pubspec] missing {path}")

# 6. Kotlin checks
for f in kotlin:
    t = f.read_text()
    code = re.sub(r'"(?:\\.|[^"\\])*"', '""', t)
    code = re.sub(r"//.*", "", code)
    code = re.sub(r"/\*.*?\*/", "", code, flags=re.S)
    for o, c in [("{", "}"), ("(", ")"), ("[", "]")]:
        if code.count(o) != code.count(c):
            errors.append(f"[kotlin] {f.relative_to(ROOT)} unbalanced '{o}{c}' ({code.count(o)} vs {code.count(c)})")
    pkg = re.search(r"^package\s+([\w.]+)", t, re.M)
    expected = "org.oxide.browser"
    if not pkg or pkg.group(1) != expected:
        errors.append(f"[kotlin] {f.relative_to(ROOT)} package mismatch")
for m in re.finditer(r"R\.drawable\.(\w+)", "\n".join(f.read_text() for f in kotlin)):
    # A drawable can be a .xml or a .png, and may live in any drawable* folder (e.g. drawable-xxhdpi).
    if not [p for p in (ROOT / "android/app/src/main/res").rglob(f"{m.group(1)}.*") if p.parent.name.startswith("drawable")]:
        errors.append(f"[kotlin] R.drawable.{m.group(1)} has no resource")

# 7. Forbidden build commands in code (docs may describe the ban)
forbidden = re.compile(r"flutter\s+build\s+(apk|appbundle)|gradlew\s+assemble|assembleRelease|assembleDebug|bundleRelease", re.I)
for f in list(ROOT.rglob("*")):
    if f.is_relative_to(ROOT / "tools"):
        continue  # the checker itself holds the pattern
    if not f.is_file() or f.suffix not in {".dart", ".kt", ".gradle", ".yaml", ".xml", ".sh", ".py", ".kts"}:
        continue
    if any(part in {"build", ".dart_tool"} for part in f.parts):
        continue
    if forbidden.search(f.read_text(errors="ignore")):
        errors.append(f"[build-ban] {f.relative_to(ROOT)} contains an APK/AAB build command")

# 8. Zero telemetry
telemetry = re.compile(r"firebase|crashlytics|sentry|mixpanel|amplitude|google-analytics|appcenter|bugsnag", re.I)
# Only SDK coordinates / imports matter; mock tracker names in UI data are not SDKs.
for f in dart + kotlin:
    for line in f.read_text().splitlines():
        if re.match(r"\s*(import|package)\s", line) and telemetry.search(line):
            errors.append(f"[telemetry] {f.relative_to(ROOT)} imports '{line.strip()}'")
for f in [ROOT / "pubspec.yaml", *ROOT.glob("android/**/*.gradle")]:
    for m in telemetry.finditer(f.read_text()):
        errors.append(f"[telemetry] {f.relative_to(ROOT)} depends on '{m.group(0)}'")

# 9/10. Settings JSON sync
gen = ROOT / "tools/gen_settings_json.py"
before = (ROOT / "lib/models/settings_json.dart").read_text()
subprocess.run([sys.executable, str(gen)], check=True, capture_output=True)
after = (ROOT / "lib/models/settings_json.dart").read_text()
if before != after:
    warnings.append("[settings] settings_json.dart was out of date; regenerated")
src = (ROOT / "lib/models/settings_model.dart").read_text()
cls = src[src.index("class SettingsState"):]
cls = cls[: cls.index("  const SettingsState(")]
fields = re.findall(r"^  final \w+ (\w+);", cls, re.M)
for name in fields:
    if f"'{name}':" not in after:
        errors.append(f"[settings] field {name} missing from toJson")
print(f"settings: {len(fields)} fields serialized")

# 11. Placeholder text must not reach users
placeholder = re.compile(r"'[^'\n]*(\(Phase \d\)|\(mock\)|\bprototype\b|\bmock\b)[^'\n]*'", re.I)
# 15 Dec 2026: "Mock Location" is the approved product name for the location spoofing feature (owner request).
# Only that exact name is exempt. Any other use of the word still fails.
approved_product_name = re.compile(r"Mock Location( \(Spoof\))?", re.I)
for f in dart:
    if f.name == "settings_json.dart":
        continue
    for i, line in enumerate(f.read_text().splitlines()):
        code = approved_product_name.sub("Location", line.split("//", 1)[0])
        if placeholder.search(code):
            errors.append(f"[placeholder] {f.relative_to(ROOT)}:{i+1} user-visible placeholder text")

# 12. Feedback should use the shared toast (prototype .toast), not Material SnackBar
for f in dart:
    for i, line in enumerate(f.read_text().splitlines()):
        if "SnackBar" in line.split("//", 1)[0]:
            warnings.append(f"[toast] {f.relative_to(ROOT)}:{i+1} uses SnackBar (prefer OxideToast)")

print(f"dart files: {len(dart)}, kotlin files: {len(kotlin)}")
for w in warnings:
    print("WARN", w)
if errors:
    print(f"\n{len(errors)} ERROR(S):")
    for e in errors:
        print(" -", e)
    sys.exit(1)
print("\nQA PASSED: 0 errors")
