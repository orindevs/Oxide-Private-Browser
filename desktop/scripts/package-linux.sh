#!/usr/bin/env bash
# Stage a runnable Linux Oxide Desktop bundle:
#   <out>/ {oxide-app, libcef.so, *.pak, locales/, ui/, extensions/, run-oxide.sh}
# CEF requires its runtime files next to the executable, so the bundle is
# one flat directory; scripts/package-appimage.sh wraps it into an AppDir.
#
# Usage: bash scripts/package-linux.sh [--release] [--no-build] [--strip]
#                                       [--out DIR]
#   --release   build/stage target/release instead of target/debug
#   --no-build  stage the existing binary as-is (must already exist)
#   --strip     strip debug symbols from the staged copies (libcef.so alone
#               drops ~1.4 GB -> ~270 MB; originals in target/ untouched).
#               Packaging should always strip; plain dev bundles need not.
#   --out DIR   bundle directory (default target/oxide-desktop-linux)
set -eu
cd "$(dirname "$0")/.."
. scripts/env.sh

PROFILE=debug; BUILD=1; STRIP=0; OUT="target/oxide-desktop-linux"
while [ $# -gt 0 ]; do
  case "$1" in
    --release)  PROFILE=release ;;
    --no-build) BUILD=0 ;;
    --strip)    STRIP=1 ;;
    --out)      shift; OUT="${1:?--out needs a directory}" ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ "$BUILD" = 1 ]; then
  if [ "$PROFILE" = release ]; then
    cargo build -p oxide-app --features cef --release -j2
  else
    cargo build -p oxide-app --features cef -j2
  fi
fi
[ -x "target/$PROFILE/oxide-app" ] || {
  echo "error: target/$PROFILE/oxide-app missing - build first or drop --no-build" >&2
  exit 1
}

rm -rf "$OUT"
mkdir -p "$OUT"
cp "target/$PROFILE/oxide-app" "$OUT/"
# CEF runtime files staged by cef-dll-sys next to the binary.
missing=""
for f in libcef.so chrome-sandbox libEGL.so libGLESv2.so libvk_swiftshader.so \
         libvulkan.so.1 vk_swiftshader_icd.json chrome_100_percent.pak \
         chrome_200_percent.pak resources.pak icudtl.dat \
         v8_context_snapshot.bin snapshot_blob.bin; do
  if [ -f "target/$PROFILE/$f" ]; then
    cp "target/$PROFILE/$f" "$OUT/"
  else
    missing="$missing $f"
  fi
done
# libcef.so + paks + icudtl are fatal if absent; the rest are GPU/snapshot
# helpers CEF can live without (snapshot_blob.bin is gone in newer CEF).
for f in libcef.so chrome_100_percent.pak chrome_200_percent.pak resources.pak icudtl.dat; do
  [ -f "$OUT/$f" ] || { echo "error: required CEF runtime file missing: $f" >&2; exit 1; }
done
[ -n "$missing" ] && echo "note: optional CEF files not staged (absent in target/$PROFILE):$missing"
[ -d "target/$PROFILE/locales" ] && cp -r "target/$PROFILE/locales" "$OUT/"
cp -r ui "$OUT/ui"
# Bundled extensions (Getrix) ship next to the exe; the shell finds
# extensions/getrix relative to the executable at runtime.
cp -r extensions "$OUT/extensions"

if [ "$STRIP" = 1 ]; then
  for f in "$OUT/oxide-app" "$OUT"/*.so "$OUT"/*.so.1; do
    [ -f "$f" ] && strip --strip-unneeded "$f"
  done
fi

VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
{
  echo "oxide-desktop $VERSION"
  echo "profile: $PROFILE"
  echo "platform: linux-$(uname -m)"
  echo "stripped: $STRIP"
} > "$OUT/VERSION"

cat > "$OUT/run-oxide.sh" <<'EOF'
#!/usr/bin/env bash
cd "$(dirname "$0")"
export LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
PROFILE="${OXIDE_PROFILE:-${XDG_DATA_HOME:-$HOME/.local/share}/oxide-desktop}"
mkdir -p "$PROFILE"
exec ./oxide-app --profile "$PROFILE" --ui-dir "$PWD/ui" "$@"
EOF
chmod +x "$OUT/run-oxide.sh" "$OUT/oxide-app"
chmod -R a+rX "$OUT"  # bundles/AppImages run as other users; see package-appimage.sh
echo "staged $OUT (oxide-desktop $VERSION, $PROFILE, stripped=$STRIP)"
du -sh "$OUT"
ls "$OUT"
