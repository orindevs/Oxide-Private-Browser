#!/usr/bin/env bash
# Chrome-style Settings/Extensions/Home screenshots (Xvfb only;
# no Windows build, no release). Seeded profile: developer mode on,
# two profiles, history with page titles for Top Sites.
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

seed() { # profile url title
  local profile="$1" url="$2" title="$3"
  rm -rf "$profile"; mkdir -p "$profile"
  local now_s; now_s=$(date +%s)
  {
    printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\n'
    printf 'setting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\n'
    printf 'setting\textra:developerMode\ttrue\n'
    printf 'setting\textra:profiles\tDefault,Work\n'
    printf 'setting\textra:profileName\tDefault\n'
    printf 'history\thttps://github.com/orindevs/Getrix\torindevs/Getrix: download manager\t%s\n' "$now_s"
    printf 'history\thttps://github.com/\tGitHub: Build and ship software\t%s\n' "$now_s"
    printf 'history\thttps://www.wikipedia.org/\tWikipedia, the free encyclopedia\t%s\n' "$now_s"
    printf 'history\thttps://www.youtube.com/\tYouTube\t%s\n' "$now_s"
    printf 'bookmark\thttps://github.com/\tGitHub\t%s\n' "$now_s"
    printf 'session\t%s\t%s\t0\t0\t0\t0\t0\n' "$url" "$title"
  } > "$profile/oxide-desktop-state.txt"
  cat > "$profile/extensions.json" <<'JSON'
{"extensions":[
 {"id":"ddkjiahejlhfcafbddmgiahcphecmpfh","enabled":true,"installed_ms":0,
  "site_access":{"mode":"all"},
  "manifest":{"name":"uBlock Origin Lite","version":"2025.1.1","manifest_version":3,
   "description":"Content blocker. Blocks ads, trackers, miners and more.",
   "permissions":["declarativeNetRequest","storage"],
   "host_permissions":["<all_urls>"],"content_script_matches":[]}},
 {"id":"demo-dark-reader","enabled":false,"installed_ms":0,
  "site_access":{"mode":"click"},
  "manifest":{"name":"Dark Reader","version":"4.9.96","manifest_version":3,
   "description":"Dark mode for every website. Take care of your eyes.",
   "permissions":["tabs","storage"],
   "host_permissions":["<all_urls>"],"content_script_matches":[]}}
]}
JSON
  # Real extension icons in the places Oxide must find them:
  # uBlock in Chromium's profile copy (128 declared but missing,
  # 48 present -> candidate fallback), Dark Reader unpacked via
  # extension-paths.json. Icons fetched from the projects; offline
  # fallback is the bundled Getrix icon (still a real icon file).
  local ubo_dir="$profile/standard/Default/Extensions/ddkjiahejlhfcafbddmgiahcphecmpfh/2025.1.1_0"
  mkdir -p "$ubo_dir/icons"
  cat > "$ubo_dir/manifest.json" <<'MJSON'
{"manifest_version":3,"name":"uBlock Origin Lite","version":"2025.1.1",
 "icons":{"16":"icons/16.png","48":"icons/48.png","128":"icons/128.png"}}
MJSON
  curl -fsSL --max-time 30 -o "$ubo_dir/icons/48.png" \
    https://raw.githubusercontent.com/gorhill/uBlock/master/src/img/icon_128.png \
    || cp extensions/getrix/icons/icon-48.png "$ubo_dir/icons/48.png"
  local dr_dir="$profile/unpacked/dark-reader"
  mkdir -p "$dr_dir/icons"
  cat > "$dr_dir/manifest.json" <<'MJSON'
{"manifest_version":3,"name":"Dark Reader","version":"4.9.96",
 "icons":{"128":"/icons/128.png"}}
MJSON
  curl -fsSL --max-time 30 -o "$dr_dir/icons/128.png" \
    https://darkreader.org/images/darkreader-icon-256x256.png \
    || cp extensions/getrix/icons/icon-128.png "$dr_dir/icons/128.png"
  printf '{"demo-dark-reader":"%s"}' "$dr_dir" > "$profile/extension-paths.json"
}

shot() { # name profile
  OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_NO_EXTENSION_ICON_FETCH=1 \
    LD_LIBRARY_PATH="$PWD/target/debug" \
    timeout 22 ./target/debug/oxide-app \
    --profile "$2" --ui-dir "$PWD/ui" \
    > "docs/evidence/chrome-style-$1.log" 2>&1 &
  local pid=$!
  sleep 13
  ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :97 \
    -frames:v 1 "docs/evidence/chrome-style-$1.png" && echo "shot $1"
  wait $pid
}

seed "$PWD/target/chrome-settings-profile" "oxide://settings" "Settings"
shot settings "$PWD/target/chrome-settings-profile"
seed "$PWD/target/chrome-extensions-profile" "oxide://extensions" "Extensions"
shot extensions "$PWD/target/chrome-extensions-profile"
seed "$PWD/target/chrome-home-profile" "oxide://home" "Home"
shot home "$PWD/target/chrome-home-profile"
ls -lh docs/evidence/chrome-style-*.png
