#!/bin/bash
# Prove native split view + updater verify in the compiled ESR 153.9:
# real oxide.cfg + oxide-native.js + split-driver.js under Xvfb.
# Usage: OXIDE_HARNESS_USER=root run-split-harness.sh [workdir]
# (root mode is for this sandbox, where nobody cannot traverse the
# workspace; on a normal machine the default nobody mode works if the
# workdir is world-traversable.)
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
WORK="${1:-$HERE/.run}"
mkdir -p "$WORK"
cat "$ROOT/build/autoconfig/oxide.cfg" "$HERE/split-driver.js" > "$WORK/harness.cfg"
OXIDE_HARNESS_EXTRA="$ROOT/build/autoconfig/oxide-native.js $ROOT/build/autoconfig/oxide-onboarding.js" \
  "$HERE/run-firefox-harness.sh" "$WORK" "$WORK/harness.cfg" \
  "$WORK/result.txt" "about:blank"
if grep -q "^FAIL" "$WORK/result.txt"; then
  echo "HARNESS FAILURES above"; exit 1
fi
echo "HARNESS ALL PASS"
