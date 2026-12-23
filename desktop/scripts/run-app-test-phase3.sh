#!/usr/bin/env bash
# Phase 3 offline proof under Xvfb + UI polish screenshots.
# No external network, no Tor. Usage: bash scripts/run-app-test-phase3.sh
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="$PWD/target/oxide-app-test-profile-phase3"
PREFIX="$PWD/docs/evidence/ui-after"
PORT=18767
rm -rf "$PROFILE"; mkdir -p "$PROFILE" docs/evidence
cargo build -p oxide-app --features cef -j2 --offline || exit 1
export DISPLAY=:97
Xvfb :97 -screen 0 1440x960x24 & XVFB_PID=$!
sleep 1
OXIDE_TEST_PHASE=3 OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_TEST_EXTENSION="$PWD/spikes/extensions/fixtures/oxide-test-ext" \
OXIDE_SHIELD_EXTRA_RULES="/ad.js\$script,domain=127.0.0.1" \
LD_LIBRARY_PATH="$PWD/target/debug" timeout 55 ./target/debug/oxide-app \
  --test-mode --port "$PORT" --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "$PREFIX.log" 2>&1 &
APP_PID=$!
shot() { sleep "$2"; ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 \
  -i :97 -frames:v 1 "$PREFIX-$1.png" && echo "shot $PREFIX-$1.png"; }
shot home 11
shot reader 4
shot containers 4
shot vault 4
shot extensions 4
shot spaces 4
wait $APP_PID; echo "app exit=$?"
kill $XVFB_PID 2>/dev/null
grep -E "OXIDE-(APP|TEST|RESULT|FEATURE|SLEEP|SHIELD)" "$PREFIX.log" | head -60
ls -lh "$PREFIX"*.png
df -h "$PWD" | tail -1
