#!/bin/bash
# Compiles the real TorRelayIp.kt with tools/tor_relay_ip_check.kt and runs it. Needs the Kotlin 2.2.0 toolchain
# from tools/kotlin_compile_check.sh (under /var/tmp/oxide-tools/kt/kc22). Prints ALL PASSED and exits 0 on success.
set -u
umask 077
ROOT="${OXIDE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
KT="${OXIDE_KT:-/var/tmp/oxide-tools/kt}"
KOTLINC="$KT/kc22/kotlinc/bin/kotlinc"
# Predictable /var/tmp toolchain: only trust our own private directory tree;
# scratch output goes in an unpredictable private mktemp dir.
# shellcheck source=tools/_private_dir.sh
. "$(dirname "$0")/_private_dir.sh"
oxide_ensure_private_dir "$KT" || exit 2
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
oxide_require_owned_path "$KOTLINC" || exit 2
WORK=$(mktemp -d "${TMPDIR:-/tmp}/oxide_relay_ip_check.XXXXXX") || exit 2
trap 'rm -rf -- "$WORK"' EXIT
"$KOTLINC" "$ROOT/android/app/src/main/kotlin/org/oxide/browser/TorRelayIp.kt" "$ROOT/tools/tor_relay_ip_check.kt" \
  -include-runtime -d "$WORK/check.jar" 2> "$WORK/compile.log"
RC=$?
if [ $RC -ne 0 ]; then echo "KOTLINC_FAILED rc=$RC"; cat "$WORK/compile.log"; exit 1; fi
java -jar "$WORK/check.jar"
