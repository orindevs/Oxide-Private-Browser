#!/usr/bin/env bash
# Phase 1 MVP test run under Xvfb: onboarding -> home -> Shield test page
# -> bookmark+download -> private tab -> history panel, with screenshots.
# Usage: bash scripts/run-app-test.sh [profile-dir] [evidence-prefix]
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="${1:-$PWD/target/oxide-app-test-profile}"
PREFIX="${2:-$PWD/docs/evidence/phase1}"
mkdir -p "$(dirname "$PREFIX")"
rm -rf "$PROFILE"
cargo build -p oxide-app --features cef -j2 --offline || exit 1

export DISPLAY=:99
Xvfb :99 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_SHIELD_EXTRA_RULES="/ad.js\$script,domain=127.0.0.1" LD_LIBRARY_PATH="$PWD/target/debug" timeout 40 ./target/debug/oxide-app \
  --test-mode --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "$PREFIX.log" 2>&1 &
APP_PID=$!
shot() { # name delay
  sleep "$2"
  ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :99 \
    -frames:v 1 "$PREFIX-$1.png" && echo "shot $PREFIX-$1.png"
}
shot onboarding 9
shot home 6
shot shield-test 3.5
shot private 5.5
shot history 3.5
wait $APP_PID
echo "app exit=$?"
kill $XVFB_PID 2>/dev/null
grep -E "OXIDE-(APP|CEF|CTX|SHIELD|DOWNLOAD|TEST|RESULT|REPORT|SERVER|ACT)" "$PREFIX.log" | head -80
ls -lh "$PREFIX"*.png "$PROFILE/Downloads" 2>/dev/null
df -h "$PWD" | tail -1
