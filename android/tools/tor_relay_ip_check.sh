#!/bin/bash
# Compiles the real TorRelayIp.kt with tools/tor_relay_ip_check.kt and runs it. Needs the Kotlin 2.2.0 toolchain
# from tools/kotlin_compile_check.sh (under /var/tmp/oxide-tools/kt/kc22). Prints ALL PASSED and exits 0 on success.
set -u
ROOT="${OXIDE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
KT="${OXIDE_KT:-/var/tmp/oxide-tools/kt}"
KOTLINC="$KT/kc22/kotlinc/bin/kotlinc"
WORK="${TMPDIR:-/tmp}/oxide_relay_ip_check"
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
mkdir -p "$WORK"
"$KOTLINC" "$ROOT/android/app/src/main/kotlin/org/oxide/browser/TorRelayIp.kt" "$ROOT/tools/tor_relay_ip_check.kt" \
  -include-runtime -d "$WORK/check.jar" 2> "$WORK/compile.log"
RC=$?
if [ $RC -ne 0 ]; then echo "KOTLINC_FAILED rc=$RC"; cat "$WORK/compile.log"; exit 1; fi
java -jar "$WORK/check.jar"
