#!/bin/bash
# Native unit checks (10.10). Compiles the whole native source set (the same way tools/kotlin_compile_check.sh
# does, with a resource stub for R), adds the checks in tools/native_checks/, and runs them on the JVM.
# Needs the Kotlin 2.2.0 compiler and the compile classpath (tools/fetch_android_compile_deps.py).
set -u
# Project root: the folder above tools/ unless OXIDE_ROOT is set.
ROOT="${OXIDE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
KT="${OXIDE_KT:-/var/tmp/oxide-tools/kt}"
KOTLINC=$KT/kc22/kotlinc/bin/kotlinc
STDLIB=$KT/kc22/kotlinc/lib/kotlin-stdlib.jar
GV_JAR="$KT/libs/geckoview-162.0.20261204170453-classes.jar"  # fetched by tools/kotlin_compile_check.sh
CP="$(cat "$KT/classpath.txt" 2>/dev/null):$STDLIB:$GV_JAR"
SRC=$ROOT/android/app/src/main/kotlin
OUT=$KT/native_checks_out
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
mkdir -p "$KT/stub"
cat > "$KT/stub/R.kt" <<'EOS'
package org.oxide.browser

object R {
    object drawable {
        const val ic_notif_burn = 0
        const val ic_notif_download = 0
        const val ic_notif_play = 0
        const val ic_notif_pause = 0
    }
    object layout {
        const val widget_oxide = 0
    }
    object id {
        const val btn_new_private = 0
        const val btn_search = 0
    }
    object string {
        const val download_channel_name = 0
        const val download_done_title = 0
        const val download_open = 0
    }
}
EOS
rm -rf "$OUT" && mkdir -p "$OUT"
"$KOTLINC" -jvm-target 17 -no-stdlib -no-reflect -classpath "$CP" -d "$OUT" \
  "$SRC"/org/oxide/browser/*.kt "$KT/stub/R.kt" "$ROOT/tools/native_checks/NativeChecks.kt" 2>&1
COMPILE=$?
echo "COMPILE_EXIT=$COMPILE"
[ "$COMPILE" -eq 0 ] || exit 1
java -Doxide.root="$ROOT" -cp "$OUT:$CP" org.oxide.browser.NativeChecksKt
RUN=$?
echo "RUN_EXIT=$RUN"
exit $RUN
