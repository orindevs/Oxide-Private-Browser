#!/usr/bin/env bash
# Phase 0 window spike under Xvfb, twice with the same profile:
# run 2 must show standard cookie persisted, private/Tor still none.
set -u
cd "$(dirname "$0")/.."
. scripts/env.sh
PROFILE="${1:-$PWD/target/oxide-profile}"
rm -rf "$PROFILE"
cargo build -p oxide-cef-spike --features cef || exit 1
for run in 1 2; do
  echo "===== SPIKE RUN $run profile=$PROFILE ====="
  LD_LIBRARY_PATH="$PWD/target/debug" OXIDE_MEDIA="$PWD/spikes/media/test.webm" \
    timeout 70 xvfb-run -a -s "-screen 0 1400x900x24" \
    ./target/debug/oxide-cef-spike --window --profile "$PROFILE" 2>&1 \
    | grep -E "OXIDE-|ERROR|FATAL" | grep -v "GPU process\|gpu_process\|SharedImage\|Vulkan\|dbus\|DBus"
  echo "===== run $run exit=${PIPESTATUS[0]} ====="
done
df -h "$PWD" | tail -1
