#!/usr/bin/env bash
# 8 live tabs RAM/CPU, NO sleeping. Usage: perf8.sh <binary> <label> <port>
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
BIN="${1:-$PWD/target/debug/oxide-app}"; LABEL="${2:-run}"; PORT="${3:-18768}"
PROFILE="$PWD/target/oxide-perf8-$LABEL"
rm -rf "$PROFILE"; mkdir -p "$PROFILE" docs/evidence
export DISPLAY=:96
Xvfb :96 -screen 0 1440x960x24 & XVFB_PID=$!
sleep 1
OXIDE_TEST_PHASE=perf OXIDE_NO_SANDBOX=1 OXIDE_NO_FILTER_UPDATE=1 OXIDE_SLEEP_AFTER_SECS=0 \
LD_LIBRARY_PATH="$PWD/target/debug" timeout 60 "$BIN" \
  --test-mode --port "$PORT" --profile "$PROFILE" --ui-dir "$PWD/ui" \
  > "docs/evidence/perf8-$LABEL.log" 2>&1 &
APP_PID=$!
sleep 17
grep -E "OXIDE-RESULT" "docs/evidence/perf8-$LABEL.log" || true
python3 - "$APP_PID" "$LABEL" <<'PY'
import os, sys, time, json, urllib.request
root, label = int(sys.argv[1]), sys.argv[2]
def tree(pid):
    out=[pid]
    try:
        for c in open(f"/proc/{pid}/task/{pid}/children").read().split():
            out += tree(int(c))
    except Exception: pass
    return out
def snap():
    pss=rss=cpu=n=0; kinds={}
    for pid in tree(root):
        try:
            cmd=open(f"/proc/{pid}/cmdline","rb").read().decode(errors="ignore")
            kind="browser"
            for k in ["renderer","gpu-process","utility","zygote","broker"]:
                if f"--type={k}" in cmd: kind=k
            kinds[kind]=kinds.get(kind,0)+1
            for line in open(f"/proc/{pid}/smaps_rollup"):
                if line.startswith("Pss:"): pss += int(line.split()[1])
                if line.startswith("Rss:"): rss += int(line.split()[1])
            st=open(f"/proc/{pid}/stat").read().split()
            cpu += int(st[13])+int(st[14]); n+=1
        except Exception: pass
    return pss,rss,cpu,n,kinds
p1,r1,c1,n1,k1=snap(); t=time.time(); time.sleep(5)
p2,r2,c2,n2,k2=snap(); dt=time.time()-t; hz=os.sysconf("SC_CLK_TCK")
print(f"PERF8 {label}: procs={n2} {k2} PSS={p2/1024:.1f}MiB RSSsum={r2/1024:.1f}MiB "
      f"CPUidle={(c2-c1)/hz/dt*100:.1f}%of1core")
PY
ffmpeg -y -loglevel error -f x11grab -video_size 1440x960 -i :96 \
  -frames:v 1 "docs/evidence/perf8-$LABEL.png" && echo "shot perf8-$LABEL.png"
kill $APP_PID 2>/dev/null; sleep 2; kill $XVFB_PID 2>/dev/null
