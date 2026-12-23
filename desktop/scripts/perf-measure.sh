#!/usr/bin/env bash
# Oxide Desktop perf proof (Linux/Xvfb): 8 loopback tabs, measure
# process-tree PSS + CPU, sleep 7 inactive tabs via IPC, re-measure,
# wake one. No external network, no Tor. Debug build numbers are
# labelled as such; release would be leaner.
# Usage: bash scripts/perf-measure.sh
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="$PWD/target/oxide-perf-profile"
PREFIX="$PWD/docs/evidence/perf"
PORT=18766
rm -rf "$PROFILE"; mkdir -p "$PROFILE" docs/evidence
cargo build -p oxide-app --features cef -j2 --offline || exit 1
export DISPLAY=:98
Xvfb :98 -screen 0 1440x960x24 & XVFB_PID=$!
sleep 1
OXIDE_TEST_PHASE=perf OXIDE_NO_FILTER_UPDATE=1 OXIDE_SLEEP_AFTER_SECS=0 \
LD_LIBRARY_PATH="$PWD/target/debug" timeout 100 ./target/debug/oxide-app \
  --test-mode --port "$PORT" --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "$PREFIX.log" 2>&1 &
APP_PID=$!

measure() { # label
  python3 - "$APP_PID" "$1" <<'PY'
import os, sys, time
root, label = int(sys.argv[1]), sys.argv[2]
def tree(pid):
    out=[pid]
    try:
        for c in open(f"/proc/{pid}/task/{pid}/children").read().split():
            out += tree(int(c))
    except Exception: pass
    return out
def snap():
    pss=rss=0; cpu=0; n=0
    for pid in tree(root):
        try:
            for line in open(f"/proc/{pid}/smaps_rollup"):
                if line.startswith("Pss:"): pss += int(line.split()[1])
                if line.startswith("Rss:"): rss += int(line.split()[1])
            st=open(f"/proc/{pid}/stat").read().split()
            cpu += int(st[13])+int(st[14]); n+=1
        except Exception: pass
    return pss, rss, cpu, n
p1,r1,c1,n1 = snap(); t1=time.time(); time.sleep(5)
p2,r2,c2,n2 = snap(); dt=time.time()-t1
hz=os.sysconf("SC_CLK_TCK")
print(f"PERF {label}: procs={n2} PSS={p2/1024:.1f}MiB RSSsum={r2/1024:.1f}MiB "
      f"CPUidle5s={(c2-c1)/hz/dt*100:.1f}%of1core")
PY
}
# Wait for 8 tabs ready (step 202 at ~9s + settle)
sleep 16
grep -E "OXIDE-(RESULT|PERF)" "$PREFIX.log" || true
measure "8-tabs-live"
# Sleep every inactive tab via the real IPC endpoint.
python3 - "$PORT" <<'PY'
import json, sys, urllib.request
port=sys.argv[1]
state=json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/api/state"))
print("tabs", [(t["id"],t["sleeping"]) for t in state["tabs"]], "active", state["activeId"])
for t in state["tabs"]:
    if t["id"] != state["activeId"]:
        req=urllib.request.Request(f"http://127.0.0.1:{port}/api/action",
            data=json.dumps({"action":"sleepTab","tabId":t["id"]}).encode(),
            headers={"Content-Type":"application/json"})
        urllib.request.urlopen(req).read()
PY
sleep 6
measure "1-live-7-sleeping"
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :98 \
  -frames:v 1 "$PREFIX-sleeping.png" && echo "shot $PREFIX-sleeping.png"
# Wake one sleeping tab (activate) and confirm renderer returns.
python3 - "$PORT" <<'PY'
import json, sys, urllib.request
port=sys.argv[1]
state=json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/api/state"))
sleeping=[t["id"] for t in state["tabs"] if t["sleeping"]]
print("sleeping before wake:", sleeping)
if sleeping:
    req=urllib.request.Request(f"http://127.0.0.1:{port}/api/action",
        data=json.dumps({"action":"activateTab","tabId":sleeping[0]}).encode(),
        headers={"Content-Type":"application/json"})
    urllib.request.urlopen(req).read()
PY
sleep 5
measure "after-wake-1"
grep -E "OXIDE-(SLEEP|RESULT)" "$PREFIX.log" | tail -20
kill $APP_PID 2>/dev/null; sleep 2; kill $XVFB_PID 2>/dev/null
ls -lh target/debug/oxide-app docs/evidence/perf-sleeping.png
df -h "$PWD" | tail -1
