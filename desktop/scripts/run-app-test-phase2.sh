#!/usr/bin/env bash
# Phase 2 proof run under Xvfb: tab group + dual-live split view,
# download pause/resume/cancel on a slow loopback file, Shield daily
# filter-list update from a loopback list host (stale manifest seeded),
# then an offline relaunch proving launch survives failed updates.
# No external network, no Tor. Usage: bash scripts/run-app-test-phase2.sh
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="$PWD/target/oxide-app-test-profile-phase2"
PREFIX="$PWD/docs/evidence/phase2"
PORT=18765
rm -rf "$PROFILE"
mkdir -p "$PROFILE/filter-lists" "$(dirname "$PREFIX")"
# Seed one stale list + stale manifest: update must fetch the catalog.
printf '[Adblock Plus 2.0]\n! stale seed\n||old.example.com^\n||older.example.net^\nexample.com##.old\n' \
  > "$PROFILE/filter-lists/easylist.txt"
printf '{"last_attempt_ms":0,"last_attempt_ok":false,"entries":[{"file":"easylist.txt","fetched_ms":1000,"bytes":90}]}' \
  > "$PROFILE/filter-lists/manifest.json"
cargo build -p oxide-app --features cef -j2 --offline || exit 1

export DISPLAY=:99 OXIDE_NO_SANDBOX=1
Xvfb :99 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
OXIDE_TEST_PHASE=2 \
OXIDE_FILTER_LIST_BASE="http://127.0.0.1:$PORT/test/filter-list" \
OXIDE_SHIELD_EXTRA_RULES="/ad.js\$script,domain=127.0.0.1" \
LD_LIBRARY_PATH="$PWD/target/debug" timeout 60 ./target/debug/oxide-app \
  --test-mode --port "$PORT" --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "$PREFIX.log" 2>&1 &
APP_PID=$!
shot() { sleep "$2"; ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 \
  -i :99 -frames:v 1 "$PREFIX-$1.png" && echo "shot $PREFIX-$1.png"; }
shot split 14
shot downloads 13
shot shield 4
wait $APP_PID
echo "app exit=$?"

# Offline relaunch: stale manifest again, list host unreachable.
python3 - "$PROFILE/filter-lists/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]; m = json.load(open(p))
for e in m["entries"]: e["fetched_ms"] = 1000
json.dump(m, open(p, "w"))
PY
OXIDE_FILTER_LIST_BASE="http://127.0.0.1:9/test/filter-list" \
LD_LIBRARY_PATH="$PWD/target/debug" timeout 18 ./target/debug/oxide-app \
  --port "$PORT" --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "$PREFIX-offline.log" 2>&1
echo "offline exit=$? (124 = still running at timeout, launch not broken)"
kill $XVFB_PID 2>/dev/null

echo "--- phase2 log ---"
grep -E "OXIDE-(APP|SHIELD|DOWNLOAD|GROUP|SPLIT|TEST|RESULT|SERVER)" "$PREFIX.log" | head -60
echo "--- offline log ---"
grep -E "OXIDE-(APP|SHIELD)" "$PREFIX-offline.log" | head -10
echo "--- artifacts ---"
ls -lh "$PREFIX"*.png "$PROFILE/Downloads" 2>/dev/null
python3 - "$PROFILE/filter-lists/manifest.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print(f"manifest entries={len(m['entries'])} last_attempt_ok={m['last_attempt_ok']}")
PY
grep -E "^(group|split|session|download)" "$PROFILE/oxide-desktop-state.txt" || true
df -h "$PWD" | tail -1
