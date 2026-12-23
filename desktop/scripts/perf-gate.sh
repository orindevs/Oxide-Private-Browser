#!/usr/bin/env bash
# Performance gate: 8 live tabs, no sleeping (scripts/perf8.sh).
# Fails (exit 1) when PSS / idle CPU / process count breach thresholds;
# exit 2 when no PERF8 metrics line can be parsed. Always ends with a
# one-line JSON summary on stdout.
#
# Usage:
#   bash scripts/perf-gate.sh [binary] [label] [port]   # run perf8, gate it
#   bash scripts/perf-gate.sh --log <file>              # gate a saved run
#     (file must contain the "PERF8 <label>: procs=.. PSS=..MiB
#      CPUidle=..%of1core" line perf8.sh prints; the app log alone,
#      e.g. docs/evidence/perf8-after.log, has no metrics and exits 2)
#
# Thresholds (debug build, 8 loopback tabs; see docs/PERFORMANCE.md —
# after-optimisation baseline 375.9MiB / 1.2% / 11 procs):
#   OXIDE_PERF_MAX_PSS_MIB   default 420
#   OXIDE_PERF_MAX_CPU_PCT   default 2.5   (idle, % of 1 core, 5s window)
#   OXIDE_PERF_MAX_PROCS     default 13
set -u
cd "$(dirname "$0")/.."

MAX_PSS="${OXIDE_PERF_MAX_PSS_MIB:-420}"
MAX_CPU="${OXIDE_PERF_MAX_CPU_PCT:-2.5}"
MAX_PROCS="${OXIDE_PERF_MAX_PROCS:-13}"

LOG_FILE=""
if [ "${1:-}" = "--log" ]; then
  LOG_FILE="${2:-}"
  if [ -z "$LOG_FILE" ] || [ ! -f "$LOG_FILE" ]; then
    echo "perf-gate: --log needs an existing file" >&2
    echo "{\"gate\":\"perf8\",\"pass\":false,\"error\":\"log_not_found\"}"
    exit 2
  fi
  INPUT="$(cat "$LOG_FILE")"
  SOURCE="$LOG_FILE"
else
  BIN="${1:-$PWD/target/debug/oxide-app}"
  LABEL="${2:-gate}"
  PORT="${3:-18768}"
  if [ ! -x "$BIN" ]; then
    echo "perf-gate: binary not found/executable: $BIN" >&2
    echo "{\"gate\":\"perf8\",\"pass\":false,\"error\":\"binary_not_found\"}"
    exit 2
  fi
  # perf8.sh prints the PERF8 metrics line to stdout (its app log and
  # screenshot land in docs/evidence/perf8-<label>.{log,png}).
  INPUT="$(bash scripts/perf8.sh "$BIN" "$LABEL" "$PORT" 2>&1)"
  PERF8_RC=$?
  printf '%s\n' "$INPUT"
  SOURCE="perf8:$LABEL"
  if [ "$PERF8_RC" -ne 0 ]; then
    echo "perf-gate: perf8.sh exited $PERF8_RC" >&2
  fi
fi

PERF_GATE_INPUT="$INPUT" python3 - "$MAX_PSS" "$MAX_CPU" "$MAX_PROCS" "$SOURCE" <<'PY'
import json, os, re, sys
max_pss, max_cpu, max_procs = float(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3])
source = sys.argv[4]
text = os.environ.get("PERF_GATE_INPUT", "")
# Last PERF8/PERF line wins (a log may contain several runs).
matches = re.findall(
    r"PERF8?\s+(\S+):\s+procs=(\d+).*?PSS=([\d.]+)MiB.*?CPUidle=([\d.]+)%",
    text)
if not matches:
    print(json.dumps({"gate": "perf8", "source": source, "pass": False,
                      "error": "no_perf8_metrics_line",
                      "thresholds": {"pss_mib": max_pss, "cpu_idle_pct": max_cpu,
                                     "procs": max_procs}}))
    sys.exit(2)
label, procs, pss, cpu = matches[-1]
procs, pss, cpu = int(procs), float(pss), float(cpu)
breaches = []
if pss > max_pss: breaches.append(f"pss {pss}MiB > {max_pss}MiB")
if cpu > max_cpu: breaches.append(f"cpu_idle {cpu}% > {max_cpu}%")
if procs > max_procs: breaches.append(f"procs {procs} > {max_procs}")
print(json.dumps({"gate": "perf8", "source": source, "label": label,
                  "pss_mib": pss, "cpu_idle_pct": cpu, "procs": procs,
                  "thresholds": {"pss_mib": max_pss, "cpu_idle_pct": max_cpu,
                                 "procs": max_procs},
                  "pass": not breaches, "breaches": breaches}))
sys.exit(0 if not breaches else 1)
PY
