#!/usr/bin/env bash
# Phase 9 Xvfb proof: permissions/media/cosmetic/reader/settings/
# vault/shield-list toggle + narrow/wide/font-scaled screenshots.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p docs/evidence

run_case() { # name width height fontsize display
  local name="$1" width="$2" height="$3" fontsize="$4" disp="$5"
  local profile="$PWD/target/phase9-$name-profile"
  rm -rf "$profile"; mkdir -p "$profile/home"
  printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\textra:fontSize\t%s\nsetting\textra:dohProvider\tquad9\nsetting\textra:webrtcPolicy\tdefault_public_only\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\toxide://home\tHome\t0\t0\t0\t0\t0\n' \
    "$fontsize" > "$profile/oxide-desktop-state.txt"
  Xvfb "$disp" -screen 0 "${width}x${height}x24" &
  local xvfb_pid=$!
  sleep 1
  DISPLAY="$disp" HOME="$profile/home" XDG_DATA_HOME="$profile/home/.local/share" XDG_CONFIG_HOME="$profile/home/.config" OXIDE_TEST_DEFAULT=1 OXIDE_TEST_BERGAMOT="${OXIDE_TEST_BERGAMOT:-0}" OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
    OXIDE_TEST_PHASE=9 OXIDE_WINDOW_WIDTH="$width" \
    OXIDE_WINDOW_HEIGHT="$height" \
    OXIDE_SHIELD_EXTRA_RULES=$'127.0.0.1##.ad-banner\n127.0.0.1##+js(set-constant, __oxideScriptlet, true)' \
    LD_LIBRARY_PATH="$PWD/target/debug" \
    timeout 95 ./target/debug/oxide-app \
    --test-mode --profile "$profile" --ui-dir "$PWD/ui" \
    > "docs/evidence/phase9-$name.log" 2>&1 &
  local app_pid=$!
  shot() { # suffix delay
    sleep "$2"
    DISPLAY="$disp" ffmpeg -y -loglevel error -f x11grab \
      -video_size "${width}x${height}" -i "$disp" -frames:v 1 \
      "docs/evidence/phase9-$name-$1.png" \
      && echo "shot phase9-$name-$1.png"
  }
  # Wait for log markers so screenshots land on the right surface
  # regardless of shield-build / vault-KDF time.
  wait_marker() { # pattern timeout
    local i=0
    while [ "$i" -lt "$2" ]; do
      grep -q "$1" "docs/evidence/phase9-$name.log" 2>/dev/null && return 0
      sleep 1; i=$((i+1))
    done
  }
  wait_marker "OXIDE-PERM prompt" 30; shot permission-media 1
  wait_marker "reader DOM" 20; sleep 6; shot reader 1
  wait_marker "step 904" 20; sleep 2; shot settings-sync 1
  wait_marker "vault login added" 40; sleep 2; shot vault 1
  wait_marker "step 906" 20; sleep 2; shot media 1
  wait_marker "step 907" 20; sleep 4; shot shield 1
  wait_marker "BERGAMOT translated" 35 || wait_marker "translation failed" 2
  shot bergamot 1
  wait "$app_pid"
  echo "case $name exit=$?"
  kill "$xvfb_pid" 2>/dev/null
  grep -E "OXIDE-(RESULT|TEST|PERM|MEDIA|SHIELD|PREF|FEATURE|BERGAMOT|SYNC|DEFAULT|VAULT)" \
    "docs/evidence/phase9-$name.log" | head -80
}

case "${OXIDE_PHASE9_CASE:-all}" in
  wide) run_case wide 1440 960 16 :97 ;;
  narrow) run_case narrow 800 600 16 :96 ;;
  font20) run_case font20 1024 768 20 :95 ;;
  *) run_case wide 1440 960 16 :97
     run_case narrow 800 600 16 :96
     run_case font20 1024 768 20 :95 ;;
esac
ls -lh docs/evidence/phase9-*.png
