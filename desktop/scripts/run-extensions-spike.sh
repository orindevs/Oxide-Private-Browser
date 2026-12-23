#!/usr/bin/env bash
# Phase 0 extensions spike under Xvfb, twice with the same profile:
# run 2 must show the extension storage counter incremented vs run 1
# (chrome.storage persistence across restart; --load-extension itself
# is re-applied each run and proves nothing about install persistence).
# Evidence is tee'd to docs/evidence/extensions-2026-12-20.txt.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
PROFILE="${1:-$PWD/target/oxide-ext-profile}"
EXT_DIR="$PWD/spikes/extensions/fixtures/oxide-test-ext"
EVIDENCE="$PWD/docs/evidence/extensions-2026-12-20.txt"
mkdir -p docs/evidence
rm -rf "$PROFILE"
{
  echo "Oxide Desktop extensions spike evidence"
  echo "date: $(date -Is) host: $(uname -srm)"
  echo "cef archive: $(cat cef/158.0.7/cef_linux_x86_64/archive.json | tr -d '\n ')"
  echo "profile: $PROFILE"
  echo "ext_dir: $EXT_DIR"
  echo "manifest: $(python3 -c "import json;m=json.load(open('$EXT_DIR/manifest.json'));print(m['name'],m['version'],'mv',m['manifest_version'],m['permissions'],m['host_permissions'])")"
} > "$EVIDENCE"
cargo build -p oxide-cef-spike --features cef 2>&1 | tail -5 | tee -a "$EVIDENCE"
for run in 1 2; do
  echo "===== EXTENSIONS SPIKE RUN $run profile=$PROFILE =====" | tee -a "$EVIDENCE"
  LD_LIBRARY_PATH="$PWD/target/debug" \
  OXIDE_EXT_SCREENSHOT="$PWD/docs/evidence/extensions-run$run" \
    timeout 60 xvfb-run -a -s "-screen 0 1400x900x24" \
    ./target/debug/oxide-cef-spike --extensions \
      --profile "$PROFILE" --ext-dir "$EXT_DIR" 2>&1 \
    | grep --line-buffered -E "OXIDE-EXT|ERROR|FATAL" \
    | grep --line-buffered -v "GPU process\|gpu_process\|SharedImage\|Vulkan\|dbus\|DBus" \
    | tee -a "$EVIDENCE"
  echo "===== run $run exit=${PIPESTATUS[0]} =====" | tee -a "$EVIDENCE"
done
{
  echo "===== profile extension state on disk ====="
  find "$PROFILE" -maxdepth 4 \( -iname "*extension*" -o -name "Preferences" -o -name "Secure Preferences" \) 2>/dev/null | sort
  echo "----- Secure Preferences extension settings (ids/state) -----"
  python3 - "$PROFILE" <<'PY' 2>/dev/null || echo "(no parseable Secure Preferences)"
import glob, json, sys
for path in glob.glob(sys.argv[1] + "/**/Secure Preferences", recursive=True):
    print(path)
    try:
        data = json.load(open(path))
    except Exception as e:
        print("  parse error:", e); continue
    settings = data.get("extensions", {}).get("settings", {})
    for ext_id, s in settings.items():
        print(f"  {ext_id} state={s.get('state')} from_webstore={s.get('from_webstore')} "
              f"path={s.get('path')} manifest_name={(s.get('manifest') or {}).get('name')}")
    if not settings:
        print("  (no extensions.settings entries)")
PY
  df -h "$PWD" | tail -1
} | tee -a "$EVIDENCE"
echo "evidence: $EVIDENCE"
