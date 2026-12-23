#!/usr/bin/env bash
# Favicon proof screenshots (Xvfb only, no Windows build):
#  1. home       — tab strip + bookmarks bar + Top Sites icons
#                  (cache seeded by fetching each site's own
#                  /favicon.ico, exactly what the shell fetches)
#  2. extensions — bundled Getrix with its real manifest icon
#  3. history    — history rows with site icons + letter fallback
#  4. live       — local page declaring an icon; the shell must fetch
#                  + cache it itself (log + favicons.json checked)
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p docs/evidence

seed_profile() { # profile active_url active_title
  local profile="$1" active_url="$2" active_title="$3"
  rm -rf "$profile"; mkdir -p "$profile"
  python3 - "$profile" <<'PY'
import base64, json, subprocess, sys, time
profile = sys.argv[1]
sites = {
    "github.com": "https://github.com/favicon.ico",
    "www.wikipedia.org": "https://www.wikipedia.org/static/favicon/wikipedia.ico",
    "www.youtube.com": "https://www.youtube.com/favicon.ico",
    "duckduckgo.com": "https://duckduckgo.com/favicon.ico",
}
now = int(time.time() * 1000)
data = {}
for host, url in sites.items():
    raw = subprocess.run(["curl", "-fsSL", "--max-time", "15", url],
                         capture_output=True).stdout
    if raw:
        data[host] = {"icon": "data:image/x-icon;base64,"
                      + base64.b64encode(raw).decode(), "ts": now}
        print("seeded", host, len(raw), "bytes")
with open(f"{profile}/favicons.json", "w") as f:
    json.dump({"version": 1, "data": data}, f)
PY
  local now_s; now_s=$(date +%s)
  {
    printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\n'
    printf 'setting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\n'
    printf 'history\thttps://github.com/\tGitHub\t%s\n' "$now_s"
    printf 'history\thttps://github.com/orindevs\torindevs · GitHub\t%s\n' "$now_s"
    printf 'history\thttps://www.wikipedia.org/\tWikipedia\t%s\n' "$now_s"
    printf 'history\thttps://www.youtube.com/\tYouTube\t%s\n' "$now_s"
    printf 'history\thttps://duckduckgo.com/\tDuckDuckGo\t%s\n' "$now_s"
    printf 'history\thttps://example.org/no-icon\tNo Icon Site\t%s\n' "$now_s"
    printf 'bookmark\thttps://github.com/\tGitHub\t%s\n' "$now_s"
    printf 'bookmark\thttps://www.wikipedia.org/\tWikipedia\t%s\n' "$now_s"
    printf 'bookmark\thttps://www.youtube.com/\tYouTube\t%s\n' "$now_s"
    printf 'session\t%s\t%s\t0\t0\t0\t0\t0\n' "$active_url" "$active_title"
    printf 'session\thttps://github.com/\tGitHub\t0\t0\t0\t0\t0\n'
    printf 'session\thttps://www.wikipedia.org/\tWikipedia\t0\t0\t0\t0\t0\n'
    printf 'session\thttps://www.youtube.com/\tYouTube\t0\t0\t0\t0\t0\n'
    printf 'session\thttps://duckduckgo.com/\tDuckDuckGo\t0\t0\t0\t0\t0\n'
  } > "$profile/oxide-desktop-state.txt"
}

shot_case() { # name active_url active_title disp [wait]
  local name="$1" url="$2" title="$3" disp="$4" wait_s="${5:-18}"
  local profile="$PWD/target/favicon-$name-profile"
  seed_profile "$profile" "$url" "$title"
  Xvfb "$disp" -screen 0 "1440x960x24" &
  local xvfb_pid=$!
  sleep 1
  DISPLAY="$disp" OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
    OXIDE_WINDOW_WIDTH=1440 OXIDE_WINDOW_HEIGHT=960 \
    LD_LIBRARY_PATH="$PWD/target/debug" \
    timeout 45 ./target/debug/oxide-app \
    --profile "$profile" --ui-dir "$PWD/ui" \
    > "docs/evidence/favicon-$name.log" 2>&1 &
  local app_pid=$!
  sleep "$wait_s"
  DISPLAY="$disp" ffmpeg -y -loglevel error -f x11grab \
    -video_size "1440x960" -i "$disp" -frames:v 1 \
    "docs/evidence/favicon-$name.png" && echo "shot favicon-$name.png"
  wait $app_pid 2>/dev/null
  kill $xvfb_pid 2>/dev/null
  ls -lh "docs/evidence/favicon-$name.png"
}

if [ "${1:-}" != "live" ]; then
  shot_case home "oxide://home" "Home" :89
  shot_case extensions "oxide://extensions" "Extensions" :88
  shot_case history "oxide://history" "History" :87
fi

# Live fetch: local page declaring a 64px icon.
www="$PWD/target/favicon-test-www"
rm -rf "$www"; mkdir -p "$www"
python3 - "$www" <<'PY'
import sys
from PIL import Image, ImageDraw
www = sys.argv[1]
img = Image.new("RGBA", (64, 64), (240, 120, 60, 255))
d = ImageDraw.Draw(img)
d.ellipse([10, 10, 54, 54], fill=(30, 18, 10, 255))
d.ellipse([22, 22, 42, 42], fill=(255, 190, 90, 255))
img.save(f"{www}/icon-64.png")
open(f"{www}/index.html", "w").write(
    '<!doctype html><title>Icon Test Site</title>'
    '<link rel="icon" type="image/png" sizes="64x64" href="/icon-64.png">'
    '<body style="font-family:sans-serif;background:#181008;color:#f5e6d0">'
    '<h1>Icon Test Site</h1><p>The tab icon above was declared by '
    'this page and fetched + cached locally by Oxide.</p></body>')
PY
python3 -m http.server 8931 --directory "$www" >/dev/null 2>&1 &
server_pid=$!
sleep 1
profile="$PWD/target/favicon-live-profile"
rm -rf "$profile"; mkdir -p "$profile"
printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\thttp://127.0.0.1:8931/\tIcon Test Site\t0\t0\t0\t0\t0\nsession\toxide://home\tHome\t0\t0\t0\t0\t0\n' \
  > "$profile/oxide-desktop-state.txt"
Xvfb :86 -screen 0 "1440x960x24" &
xvfb_pid=$!
sleep 1
DISPLAY=:86 OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 \
  OXIDE_WINDOW_WIDTH=1440 OXIDE_WINDOW_HEIGHT=960 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 45 ./target/debug/oxide-app \
  --profile "$profile" --ui-dir "$PWD/ui" \
  > "docs/evidence/favicon-live.log" 2>&1 &
app_pid=$!
sleep 20
DISPLAY=:86 ffmpeg -y -loglevel error -f x11grab \
  -video_size "1440x960" -i :86 -frames:v 1 \
  "docs/evidence/favicon-live.png" && echo "shot favicon-live.png"
wait $app_pid 2>/dev/null
kill $xvfb_pid $server_pid 2>/dev/null
echo "--- live fetch evidence ---"
grep -E "FAVICON" docs/evidence/favicon-live.log || echo "NO FAVICON LOG"
python3 -c "
import json
d = json.load(open('$profile/favicons.json'))['data']
print('cached hosts:', {h: len(v['icon']) for h, v in d.items()})"
ls -lh docs/evidence/favicon-live.png
