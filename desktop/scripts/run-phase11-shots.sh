#!/usr/bin/env bash
# Phase 11 screenshots: 3-dot menu, share/QR popover, settings
# (translate default). Xvfb only.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p docs/evidence

shot_case() { # name width height url title disp
  local name="$1" width="$2" height="$3" url="$4" title="$5" disp="$6"
  local profile="$PWD/target/phase11-$name-profile"
  rm -rf "$profile"; mkdir -p "$profile"
  printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\t%s\t%s\t0\t0\t0\t0\t0\n' \
    "$url" "$title" > "$profile/oxide-desktop-state.txt"
  Xvfb "$disp" -screen 0 "${width}x${height}x24" &
  local xvfb_pid=$!
  sleep 1
  DISPLAY="$disp" OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
    OXIDE_WINDOW_WIDTH="$width" OXIDE_WINDOW_HEIGHT="$height" \
    LD_LIBRARY_PATH="$PWD/target/debug" \
    timeout 40 ./target/debug/oxide-app \
    --profile "$profile" --ui-dir "$PWD/ui" \
    > "docs/evidence/phase11-$name.log" 2>&1 &
  local app_pid=$!
  sleep 25
  DISPLAY="$disp" ffmpeg -y -loglevel error -f x11grab \
    -video_size "${width}x${height}" -i "$disp" -frames:v 1 \
    "docs/evidence/phase11-$name.png" && echo "shot phase11-$name.png"
  wait $app_pid 2>/dev/null
  kill $xvfb_pid 2>/dev/null
  grep -E "OXIDE-(APP|CEF|NAV)" "docs/evidence/phase11-$name.log" | head -8
  ls -lh "docs/evidence/phase11-$name.png"
}

shot_case menu 1440 960 "oxide://menu" "Menu" :93
shot_case share-qr 1440 960 "oxide://share" "Share" :92
shot_case settings 1440 960 "oxide://settings" "Settings" :91
