#!/usr/bin/env python3
"""Generates lib/models/settings_json.dart from the SettingsState fields.
Run from the project root: python3 tools/gen_settings_json.py
"""
import re, pathlib

root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "lib/models/settings_model.dart").read_text()

enum_names = set(re.findall(r"^enum (\w+)", src, re.M))
cls = src[src.index("class SettingsState"):]
cls = cls[: cls.index("  const SettingsState(")]
fields = re.findall(r"^  final ([\w<>]+) (\w+);", cls, re.M)  # also matches List<String> (19.1)

# List<String> fields that are per-container-slot styles, mapped to
# the Dart defaults constant used to pad short stored lists.
CONTAINER_STYLE_DEFAULTS = {
    "containerColors": "kDefaultContainerColors",
    "containerIcons": "kDefaultContainerIcons",
}

to_lines, from_lines = [], []
for typ, name in fields:
    if typ == "SearchEngineId":
        # 25 Dec 2026: Brave Search removed. Saved "brave" migrates to DuckDuckGo.
        to_lines.append(f"    '{name}': {name}.name,")
        from_lines.append(f"    {name}: _e({typ}.values, m['{name}']) ?? (m['{name}'] == 'brave' ? {typ}.duckduckgo : null) ?? base.{name},")
    elif typ in enum_names and name == "torActivation":
        # 15 Dec 2026: "disabled" was removed from Tor Routing Mode. Old saved files map to torTabsOnly.
        to_lines.append(f"    '{name}': {name}.name,")
        from_lines.append(f"    {name}: _e({typ}.values, m['{name}']) ?? (m['{name}'] == 'disabled' ? {typ}.torTabsOnly : null) ?? base.{name},")
    elif typ in enum_names:
        to_lines.append(f"    '{name}': {name}.name,")
        from_lines.append(f"    {name}: _e({typ}.values, m['{name}']) ?? base.{name},")
    elif typ == "bool":
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _b(m['{name}']) ?? base.{name},")
    elif typ == "int":
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _i(m['{name}']) ?? base.{name},")
    elif typ == "double":
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _d(m['{name}']) ?? base.{name},")
    elif typ == "String":
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _s(m['{name}']) ?? base.{name},")
    elif typ == "List<String>" and name in CONTAINER_STYLE_DEFAULTS:
        # container colours/icons are length-normalised to exactly
        # kContainerSlots entries (padded with slot defaults), like the names.
        # Emitting plain _strList here would revert that fix on regeneration
        # and reintroduce the RangeError on short stored lists.
        defaults = CONTAINER_STYLE_DEFAULTS[name]
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _containerStyle(m['{name}'], {defaults}, base.{name}),")
    elif typ == "List<String>" and name != "containerNames":
        # 15 Dec 2026: plain string lists (Never Saved Sites). Non-string entries are dropped on load.
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _strList(m['{name}']) ?? base.{name},")
    elif typ == "List<String>" and name == "containerNames":
        # Five container names, cleaned and padded by the helper below (matches the hand-checked version).
        to_lines.append(f"    '{name}': {name},")
        from_lines.append(f"    {name}: _containerNames(m['{name}']) ?? base.{name},")
    else:
        raise SystemExit(f"Unsupported field type {typ} for {name}")

CONTAINER_HELPER = """
/// Container names: always exactly [kContainerSlots] entries, each trimmed and cut to the max length.
List<String>? _containerNames(Object? v) {
  if (v is! List) return null;
  final names = [for (final e in v.take(kContainerSlots)) cleanContainerName(e is String ? e : '')];
  while (names.length < kContainerSlots) {
    names.add('');
  }
  return names;
}
"""
CONTAINER_STYLE_HELPER = """
/// Container colours/icons: exactly [kContainerSlots] entries, like the names.
/// A short, long or partly non-string stored list is padded with the slot
/// defaults / truncated, keeping each value in its own slot, so consumers can
/// index [slot] for slot 0..4 without a RangeError. A value that is not a list
/// at all falls back to [fallback], itself length-normalised the same way.
List<String> _containerStyle(Object? v, List<String> defaults, List<String> fallback) {
  final source = v is List ? v : fallback;
  return [
    for (var slot = 0; slot < kContainerSlots; slot++)
      if (slot < source.length && source[slot] is String && (source[slot] as String).trim().isNotEmpty)
        (source[slot] as String).trim()
      else
        defaults[slot],
  ];
}
"""
has_containers = any(n == "containerNames" for _, n in fields)
has_container_styles = any(n in CONTAINER_STYLE_DEFAULTS for _, n in fields)
has_string_lists = any(
    t == "List<String>" and n != "containerNames" and n not in CONTAINER_STYLE_DEFAULTS
    for t, n in fields
)
STRING_LIST_HELPER = """
/// Plain string list (15 Dec 2026). Non-string entries are dropped.
List<String>? _strList(Object? v) {
  if (v is! List) return null;
  return [for (final e in v) if (e is String) e];
}
"""
out = f"""// GENERATED by tools/gen_settings_json.py — do not edit by hand.
import '../models/settings_model.dart';

extension SettingsStateJson on SettingsState {{
  Map<String, dynamic> toJson() => {{
{chr(10).join(to_lines)}
  }};
}}

SettingsState settingsStateFromJson(Map<String, dynamic> m, SettingsState base) {{
  return base.copyWith(
{chr(10).join(from_lines)}
  );
}}

T? _e<T extends Enum>(List<T> values, Object? v) {{
  if (v is! String) return null;
  for (final x in values) {{
    if (x.name == v) return x;
  }}
  return null;
}}

bool? _b(Object? v) => v is bool ? v : null;
double? _d(Object? v) => v is num ? v.toDouble() : null;
int? _i(Object? v) => v is num ? v.toInt() : null;
String? _s(Object? v) => v is String ? v : null;
{CONTAINER_HELPER if has_containers else ""}{CONTAINER_STYLE_HELPER if has_container_styles else ""}{STRING_LIST_HELPER if has_string_lists else ""}"""
(root / "lib/models/settings_json.dart").write_text(out)
print(f"generated settings_json.dart for {len(fields)} fields")
