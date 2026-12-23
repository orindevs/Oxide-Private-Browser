#!/bin/bash
# Compiles TorrcBuilder.kt with the torrc checks and runs them on the JVM (6.6).
# Needs the Kotlin 2.2.0 compiler in /var/tmp/oxide-tools/kt/kc22 (see tools/restore_toolchain.sh).
set -u
ROOT=/home/user/oxide_browser
KT=/var/tmp/oxide-tools/kt
KOTLINC=$KT/kc22/kotlinc/bin/kotlinc
STDLIB=$KT/kc22/kotlinc/lib/kotlin-stdlib.jar
OUT=$KT/torrc_check_out
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
rm -rf "$OUT" && mkdir -p "$OUT"
"$KOTLINC" -jvm-target 17 -classpath "$STDLIB" -d "$OUT" \
  "$ROOT/android/app/src/main/kotlin/org/oxide/browser/TorrcBuilder.kt" \
  "$ROOT/tools/torrc_check/TorrcCheck.kt" 2>&1
COMPILE=$?
echo "COMPILE_EXIT=$COMPILE"
[ "$COMPILE" -eq 0 ] || exit 1
java -cp "$OUT:$STDLIB" org.oxide.browser.TorrcCheckKt
RUN=$?
echo "RUN_EXIT=$RUN"
exit $RUN
