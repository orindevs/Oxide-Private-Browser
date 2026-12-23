#!/usr/bin/env bash
# Phase 8: expanded settings screenshot under Xvfb (seeded profile
# restoring an oxide://settings tab, dark theme).
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="$PWD/target/phase8-settings-profile"
rm -rf "$PROFILE"; mkdir -p "$PROFILE"
printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\textra:dohProvider\tquad9\nsetting\textra:httpsOnly\ttrue\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\toxide://settings\tSettings\t0\t0\t0\t0\t0\n' \
  > "$PROFILE/oxide-desktop-state.txt"
export DISPLAY=:98
Xvfb :98 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 20 ./target/debug/oxide-app \
  --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > docs/evidence/phase8-settings.log 2>&1 &
APP_PID=$!
sleep 13
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :98 \
  -frames:v 1 docs/evidence/phase8-settings.png && echo "shot phase8-settings.png"
wait $APP_PID
kill $XVFB_PID 2>/dev/null
grep -E "OXIDE-(APP|CEF|NAV)" docs/evidence/phase8-settings.log | head -20
ls -lh docs/evidence/phase8-settings.png
