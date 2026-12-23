#!/usr/bin/env bash
# Home wallpaper + Customize screenshots (Xvfb only; no Windows build,
# no release, no publish): non-default inbuilt wallpaper (Misty Lake,
# seeded through the real homeWallpaper profile setting) applied on
# Home, then the Customize picker open over it. Fresh profile, no
# fake/demo home values; Now Playing shows its honest empty state.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p docs/evidence
export DISPLAY=:97
Xvfb :97 -screen 0 1440x960x24 &
XVFB_PID=$!
sleep 1
trap 'kill $XVFB_PID 2>/dev/null' EXIT

profile="$PWD/target/home-wallpaper-profile"
rm -rf "$profile"; mkdir -p "$profile"
{
  printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\n'
  printf 'setting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\n'
  printf 'setting\textra:homeWallpaper\tmisty-lake\n'
  printf 'session\toxide://home\tNew Tab\t0\t0\t0\t0\t0\n'
} > "$profile/oxide-desktop-state.txt"

OXIDE_WINDOW_WIDTH=1440 OXIDE_WINDOW_HEIGHT=900 OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_NO_EXTENSION_ICON_FETCH=1 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 60 ./target/debug/oxide-app \
  --profile "$profile" --ui-dir "$PWD/ui" \
  > "docs/evidence/home-wallpaper-desktop.log" 2>&1 &
pid=$!
sleep 26
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :97 -vf crop=1440:900:0:0 \
  -frames:v 1 "docs/evidence/home-wallpaper-misty-lake.png" && echo "shot home-wallpaper-misty-lake"
# Open Customize from the Home dock (rightmost dock button).
xdotool mousemove 945 859 click 1
sleep 3
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :97 -vf crop=1440:900:0:0 \
  -frames:v 1 "docs/evidence/home-customize-wallpaper-picker.png" && echo "shot home-customize-wallpaper-picker"
kill $pid 2>/dev/null
wait $pid 2>/dev/null
ls -lh docs/evidence/home-wallpaper-misty-lake.png docs/evidence/home-customize-wallpaper-picker.png
grep -i "panic\|error" docs/evidence/home-wallpaper-desktop.log | head -5 || true
