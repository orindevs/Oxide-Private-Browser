#!/usr/bin/env bash
# Identity Shield settings + self-test screenshots under Xvfb.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="$PWD/target/identity-profile"
rm -rf "$PROFILE"; mkdir -p "$PROFILE"
printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsetting\textra:identityPreset\tbalanced\nsetting\textra:identityDeviceId\twindows_laptop\nsession\toxide://settings\tSettings\t0\t0\t0\t0\t0\n' \
  > "$PROFILE/oxide-desktop-state.txt"
export DISPLAY=:95
Xvfb :95 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 75 ./target/debug/oxide-app \
  --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > docs/evidence/identity-shield.log 2>&1 &
APP_PID=$!
sleep 35
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :95 \
  -frames:v 1 docs/evidence/identity-settings-top.png && echo "shot top"
# Click "Identity Shield" in the settings side rail (coordinates
# verified against identity-settings-top.png).
xdotool mousemove 700 220 click 1 type --delay 60 "Identity Shield"
sleep 2
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :95 \
  -frames:v 1 docs/evidence/identity-shield-settings.png && echo "shot identity"
wait $APP_PID
kill $XVFB_PID 2>/dev/null
grep -E "OXIDE-(APP|CEF|NAV|PRIVACY)" docs/evidence/identity-shield.log | head -20
ls -lh docs/evidence/identity-*.png

# --- self-test proof: Maximum + Pixel 8 + fake Dubai location ---
printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsetting\textra:identityPreset\tmaximum\nsetting\textra:identityDeviceId\tpixel_8\nsetting\textra:fpLanguage\ttrue\nsetting\textra:identityLanguage\tar-AE\nsetting\textra:fpTimezoneUtc\ttrue\nsetting\textra:locationMode\tfake\nsetting\textra:mockLatitude\t25.2048\nsetting\textra:mockLongitude\t55.2708\n' \
  > "$PROFILE/oxide-desktop-state.txt"
export DISPLAY=:94
Xvfb :94 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 60 ./target/debug/oxide-app \
  --profile "$PROFILE" --ui-dir "$PWD/ui" --port 45678 \
  "http://127.0.0.1:45678/identity-test" \
  > docs/evidence/identity-selftest.log 2>&1 &
APP_PID=$!
sleep 30
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :94 \
  -frames:v 1 docs/evidence/identity-selftest.png && echo "shot selftest"
wait $APP_PID
kill $XVFB_PID 2>/dev/null
ls -lh docs/evidence/identity-selftest.png
