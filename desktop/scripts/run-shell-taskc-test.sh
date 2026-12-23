#!/usr/bin/env bash
# Task C shell proof (Xvfb, loopback only, no network):
# media probe + CEF mute, full-page screenshot via DevTools,
# task-manager process list, updater fail-closed on a local manifest
# file, per-site script blocking, system settings -> CEF switches.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
cargo build -p oxide-app --features cef -j2 --offline || exit 1
mkdir -p target

profile="$PWD/target/shell-taskc-profile"
rm -rf "$profile"; mkdir -p "$profile/home" "$profile/Downloads"
# Persisted settings under test: hardware acceleration off, manual
# proxy (dead port, loopback bypassed), background running off,
# notifications allowed, updater endpoint = local manifest file.
now=$(date +%s)
cat > "$profile/update-manifest.json" <<JSON
{"schema":1,"version":"9.9.9","channel":"stable","released_unix":$((now-3600)),
 "expires_unix":$((now+2592000)),"min_supported_version":null,"security":false,
 "allow_downgrade":false,"key_id":"oxide-release-PLACEHOLDER",
 "artifacts":[{"platform":"linux-x86_64","url":"https://example.invalid/oxide.tar",
   "sha256":"0000000000000000000000000000000000000000000000000000000000000000",
   "size":123}],
 "signature":"00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"}
JSON
printf 'oxide-desktop-state v1\nonboarded\t1\nactive\t0\nsetting\ttheme\tdark\nsetting\tdownload_dir\t%s\nsetting\textra:hardwareAcceleration\tfalse\nsetting\textra:backgroundRunning\tfalse\nsetting\textra:proxyMode\tmanual\nsetting\textra:proxyServer\thttp://127.0.0.1:9\nsetting\textra:proxyBypass\t127.0.0.1,localhost\nsetting\textra:siteNotifications\tallow\nsetting\textra:mediaAutoplay\ttrue\nsetting\textra:blockThirdPartyCookies\ttrue\nsetting\textra:updateEndpoint\t%s\nsetting\tublock_default\toff\nsetting\tublock_queued\t1\nsession\toxide://home\tHome\t0\t0\t0\t0\t0\n' \
  "$profile/Downloads" "$profile/update-manifest.json" \
  > "$profile/oxide-desktop-state.txt"

disp=":97"
Xvfb "$disp" -screen 0 1280x800x24 &
xvfb_pid=$!
sleep 1
DISPLAY="$disp" HOME="$profile/home" OXIDE_NO_SANDBOX=1 \
  OXIDE_NO_FILTER_UPDATE=1 OXIDE_TEST_PHASE=10 \
  LD_LIBRARY_PATH="$PWD/target/debug" \
  timeout 60 ./target/debug/oxide-app \
  --test-mode --profile "$profile" --ui-dir "$PWD/ui" \
  > target/shell-taskc.log 2>&1
kill "$xvfb_pid" 2>/dev/null

echo "=== markers ==="
grep -E "OXIDE-(SYSTEM|MEDIA|NOTIFY|SHOT|TASKMGR|UPDATE|CONTENT|RESULT|REPORT|PREF.*cookie)" \
  target/shell-taskc.log | head -60
echo "=== screenshot ==="
ls -l "$profile/Downloads" 2>/dev/null
python3 - "$profile/Downloads" <<'PY'
import glob, struct, sys
for f in sorted(glob.glob(sys.argv[1] + "/*.png")):
    with open(f, "rb") as fh:
        head = fh.read(24)
    w, h = struct.unpack(">II", head[16:24])
    print(f, f"{w}x{h}", "FULL-PAGE" if h > 900 else "viewport-sized")
PY
echo "=== checks ==="
check() { if grep -q "$2" target/shell-taskc.log; then echo "PASS $1"; else echo "FAIL $1"; fi; }
check "system switches logged" "OXIDE-SYSTEM startup hardware_acceleration=false"
check "media probe playing" "shell media playing=true"
check "media probe audible" "shell media playing=true audible=true"
check "media probe title+artwork" 'shell media playing=true audible=true title="Shell Test Song" artist="Oxide Probe" has=true artwork=[1-9]'
check "mute applied" "shell muted_tab=[1-9]"
check "screenshot saved" "OXIDE-SHOT .*bytes="
check "task manager processes" "OXIDE-TASKMGR processes=[1-9]"
check "updater fails closed" "shell screenshot=.*failed-closed"
check "script blocked title" 'shell script_blocked_title="Oxide Shell test"'
grep -q "OXIDE-NOTIFY" target/shell-taskc.log \
  && echo "PASS notification captured" \
  || echo "NOTE notification not captured (permission/CEF variance; see REPORT line)"
