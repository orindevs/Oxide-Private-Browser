#!/usr/bin/env bash
# Onboarding screenshots (Xvfb): fresh profile, click through all 6 steps.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p docs/evidence
export DISPLAY=:98
Xvfb :98 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
trap 'kill $XVFB_PID 2>/dev/null' EXIT
PROFILE="$PWD/target/onboarding-profile"
rm -rf "$PROFILE"; mkdir -p "$PROFILE"
printf 'oxide-desktop-state v1\nonboarded\t0\nactive\t0\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\toxide://onboarding\tWelcome\t0\t0\t0\t0\t0\n' \
  > "$PROFILE/oxide-desktop-state.txt"
OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_NO_EXTENSION_ICON_FETCH=1 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 90 ./target/debug/oxide-app --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > docs/evidence/onboarding.log 2>&1 &
PID=$!
sleep 22
shot() { ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :98 \
  -frames:v 1 "docs/evidence/onboarding-$1.png" && echo "shot $1"; }
shot 1-welcome
# Continue button: bottom-right of the centred card; click via keyboard
# focus (ob-next is focused on open) to avoid coordinate guessing.
for step in 2-shield 3-profile 4-translate-sync 5-default-import 6-summary; do
  xdotool key Return; sleep 2; shot "$step"
done
kill $PID 2>/dev/null; wait $PID 2>/dev/null
ls -lh docs/evidence/onboarding-*.png
