#!/bin/bash
# Compiles VaultTransfer.kt with its round-trip checks and runs them on the JVM (7.7).
# Needs the Kotlin 2.2.0 compiler in /var/tmp/oxide-tools/kt/kc22 (see tools/restore_toolchain.sh).
set -u
umask 077
ROOT="${OXIDE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
KT="${OXIDE_KT:-/var/tmp/oxide-tools/kt}"
KOTLINC=$KT/kc22/kotlinc/bin/kotlinc
STDLIB=$KT/kc22/kotlinc/lib/kotlin-stdlib.jar
# Predictable /var/tmp toolchain: only trust our own private directory tree.
# shellcheck source=tools/_private_dir.sh
. "$(dirname "$0")/_private_dir.sh"
oxide_ensure_private_dir "$KT" || exit 2
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
oxide_require_owned_path "$KOTLINC" || exit 2
oxide_require_owned_path "$STDLIB" || exit 2
OUT=$(mktemp -d "$KT/.check_out.XXXXXX") || exit 2
trap 'rm -rf -- "$OUT"' EXIT
"$KOTLINC" -jvm-target 17 -classpath "$STDLIB" -d "$OUT" \
  "$ROOT/android/app/src/main/kotlin/org/oxide/browser/VaultTransfer.kt" \
  "$ROOT/tools/vault_transfer_check/VaultTransferCheck.kt" 2>&1
COMPILE=$?
echo "COMPILE_EXIT=$COMPILE"
[ "$COMPILE" -eq 0 ] || exit 1
java -cp "$OUT:$STDLIB" org.oxide.browser.VaultTransferCheckKt
RUN=$?
echo "RUN_EXIT=$RUN"
exit $RUN
