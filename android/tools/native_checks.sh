#!/bin/bash
# Native unit checks (10.10). Compiles the whole native source set (the same way tools/kotlin_compile_check.sh
# does, with a resource stub for R), adds the checks in tools/native_checks/, and runs them on the JVM.
# Needs the Kotlin 2.2.0 compiler and the compile classpath (tools/fetch_android_compile_deps.py).
set -u
umask 077
# Project root: the folder above tools/ unless OXIDE_ROOT is set.
ROOT="${OXIDE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
KT="${OXIDE_KT:-/var/tmp/oxide-tools/kt}"
KOTLINC=$KT/kc22/kotlinc/bin/kotlinc
STDLIB=$KT/kc22/kotlinc/lib/kotlin-stdlib.jar
GV_JAR="$KT/libs/geckoview-162.0.20261204170453-classes.jar"  # fetched by tools/kotlin_compile_check.sh
SRC=$ROOT/android/app/src/main/kotlin
# Predictable /var/tmp toolchain: only trust our own private directory tree.
# shellcheck source=tools/_private_dir.sh
. "$(dirname "$0")/_private_dir.sh"
oxide_ensure_private_dir "$KT" || exit 2
[ -x "$KOTLINC" ] || { echo "missing kotlinc at $KOTLINC"; exit 2; }
oxide_require_owned_path "$KOTLINC" || exit 2
oxide_require_owned_path "$STDLIB" || exit 2
oxide_require_owned_path "$GV_JAR" || exit 2
oxide_require_owned_path "$KT/classpath.txt" || exit 2
CP="$(cat "$KT/classpath.txt"):$STDLIB:$GV_JAR"
while IFS= read -r -d: jar; do
  [ -n "$jar" ] || continue
  oxide_require_owned_path "$jar" || { echo "untrusted classpath entry: $jar"; exit 2; }
done <<EOF
$CP:
EOF
OUT=$(mktemp -d "$KT/.native_checks_out.XXXXXX") || exit 2
trap 'rm -rf -- "$OUT"' EXIT
oxide_ensure_private_dir "$KT/stub" || exit 2
oxide_refuse_symlink_file "$KT/stub/R.kt" || exit 2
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
"$KOTLINC" -jvm-target 17 -no-stdlib -no-reflect -classpath "$CP" -d "$OUT" \
  "$SRC"/org/oxide/browser/*.kt "$KT/stub/R.kt" "$ROOT/tools/native_checks/NativeChecks.kt" 2>&1
COMPILE=$?
echo "COMPILE_EXIT=$COMPILE"
[ "$COMPILE" -eq 0 ] || exit 1
java -Doxide.root="$ROOT" -cp "$OUT:$CP" org.oxide.browser.NativeChecksKt
RUN=$?
echo "RUN_EXIT=$RUN"
exit $RUN
