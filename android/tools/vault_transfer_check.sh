#!/bin/bash
# Compiles VaultTransfer.kt with its round-trip checks and runs them on the JVM (7.7).
# Needs the Kotlin 2.2.0 compiler in /var/tmp/oxide-tools/kt/kc22 (see tools/restore_toolchain.sh).
set -u
ROOT=/home/user/oxide_browser
KT=/var/tmp/oxide-tools/kt
KOTLINC=$KT/kc22/kotlinc/bin/kotlinc
STDLIB=$KT/kc22/kotlinc/lib/kotlin-stdlib.jar
OUT=$KT/vault_transfer_out
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
rm -rf "$OUT" && mkdir -p "$OUT"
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
