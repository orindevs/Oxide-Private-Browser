#!/usr/bin/env bash
# Package Oxide Desktop as a Linux AppImage (platform id in the signed
# update manifest: linux-x86_64-appimage; see docs/PACKAGING.md).
#
# Usage: bash scripts/package-appimage.sh [--release] [--no-build]
#                                         [--no-strip] [--offline]
#   --release   package target/release (default: target/debug; a debug
#               artifact is named *-debug-* so it can never pass as release)
#   --no-build  stage the existing binary without running cargo
#   --no-strip  keep debug symbols (artifact grows by >1 GB; not for users)
#   --offline   never download appimagetool
#
# appimagetool discovery, in order: $APPIMAGETOOL, PATH,
# target/tools/appimagetool-<arch>.AppImage, then (unless --offline) a
# download from the AppImage project's GitHub releases into target/tools/.
# If no appimagetool can be had, this still stages the full AppDir and
# produces a .tar.gz of it (extract, run ./AppRun), prints a loud warning,
# and exits 0 - set OXIDE_REQUIRE_APPIMAGE=1 to make that a hard failure.
#
# Outputs (target/dist/): Oxide-<version>[-debug]-<arch>.AppImage (or
# .tar.gz fallback) plus a matching .sha256. The staged AppDir is kept at
# target/Oxide.AppDir for inspection / direct Xvfb launch tests.
set -eu
cd "$(dirname "$0")/.."
. scripts/env.sh

PROFILE=debug; BUILD=1; STRIP=1; OFFLINE=0
[ "${OXIDE_OFFLINE:-0}" = 1 ] && OFFLINE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --release)  PROFILE=release ;;
    --no-build) BUILD=0 ;;
    --no-strip) STRIP=0 ;;
    --offline)  OFFLINE=1 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

ARCH="$(uname -m)"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
[ -n "$VERSION" ] || { echo "error: version not found in Cargo.toml" >&2; exit 1; }
SUFFIX=""; [ "$PROFILE" = debug ] && SUFFIX="-debug"
DIST="target/dist"
APPDIR="target/Oxide.AppDir"
mkdir -p "$DIST"

# 1. Flat CEF bundle (oxide-app + runtime + ui), stripped for packaging.
pkg_args="--out target/oxide-desktop-linux"
[ "$PROFILE" = release ] && pkg_args="$pkg_args --release"
[ "$BUILD" = 0 ] && pkg_args="$pkg_args --no-build"
[ "$STRIP" = 1 ] && pkg_args="$pkg_args --strip"
# shellcheck disable=SC2086
bash scripts/package-linux.sh $pkg_args

# 2. AppDir layout. CEF runtime stays next to oxide-app under usr/lib.
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib/oxide-desktop" \
         "$APPDIR/usr/share/applications" \
         "$APPDIR/usr/share/icons/hicolor/512x512/apps" \
         "$APPDIR/usr/share/icons/hicolor/scalable/apps"
cp -r target/oxide-desktop-linux/. "$APPDIR/usr/lib/oxide-desktop/"
rm -f "$APPDIR/usr/lib/oxide-desktop/run-oxide.sh"  # AppRun replaces it
cp packaging/AppRun "$APPDIR/AppRun"
cp packaging/AppRun "$APPDIR/usr/bin/oxide-desktop"
chmod +x "$APPDIR/AppRun" "$APPDIR/usr/bin/oxide-desktop" \
         "$APPDIR/usr/lib/oxide-desktop/oxide-app"
cp packaging/oxide-desktop.desktop "$APPDIR/oxide-desktop.desktop"
cp packaging/oxide-desktop.desktop "$APPDIR/usr/share/applications/"
cp packaging/oxide-desktop.png "$APPDIR/oxide-desktop.png"
cp packaging/oxide-desktop.png \
   "$APPDIR/usr/share/icons/hicolor/512x512/apps/oxide-desktop.png"
cp packaging/oxide-desktop.svg \
   "$APPDIR/usr/share/icons/hicolor/scalable/apps/oxide-desktop.svg"
ln -s oxide-desktop.png "$APPDIR/.DirIcon"
# AppImages run as whoever downloads them: everything must be world
# readable/executable (appimagetool refuses otherwise). The sandbox umask
# stages 2770/0660, so normalize explicitly.
chmod -R a+rX "$APPDIR"
echo "staged AppDir: $APPDIR"
du -sh "$APPDIR"

# 3. appimagetool: find it, or fetch it, or fall back to a tarball.
TOOL=""
if [ -n "${APPIMAGETOOL:-}" ] && [ -x "${APPIMAGETOOL:-}" ]; then
  TOOL="$APPIMAGETOOL"
elif command -v appimagetool >/dev/null 2>&1; then
  TOOL="$(command -v appimagetool)"
elif [ -x "target/tools/appimagetool-$ARCH.AppImage" ]; then
  TOOL="target/tools/appimagetool-$ARCH.AppImage"
elif [ "$OFFLINE" = 0 ]; then
  url="https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-$ARCH.AppImage"
  echo "appimagetool not found; downloading $url"
  mkdir -p target/tools
  if curl -fL --connect-timeout 15 -o "target/tools/appimagetool-$ARCH.AppImage.part" "$url" \
     && [ "$(stat -c%s "target/tools/appimagetool-$ARCH.AppImage.part")" -gt 1000000 ]; then
    mv "target/tools/appimagetool-$ARCH.AppImage.part" "target/tools/appimagetool-$ARCH.AppImage"
    chmod +x "target/tools/appimagetool-$ARCH.AppImage"
    TOOL="target/tools/appimagetool-$ARCH.AppImage"
  else
    rm -f "target/tools/appimagetool-$ARCH.AppImage.part"
    echo "WARNING: appimagetool download failed" >&2
  fi
fi

ARTIFACT=""
if [ -n "$TOOL" ]; then
  ARTIFACT="$DIST/Oxide-$VERSION$SUFFIX-$ARCH.AppImage"
  rm -f "$ARTIFACT"
  echo "running appimagetool: $TOOL"
  # --appimage-extract-and-run: no FUSE needed (sandbox/CI). ARCH tells
  # appimagetool which runtime to embed. zstd keeps the CEF payload small;
  # retry with the default compressor if this build lacks zstd support.
  if ! ARCH="$ARCH" "$TOOL" --appimage-extract-and-run --comp zstd \
        "$APPDIR" "$ARTIFACT"; then
    echo "appimagetool with zstd failed; retrying with default compression" >&2
    rm -f "$ARTIFACT"
    ARCH="$ARCH" "$TOOL" --appimage-extract-and-run "$APPDIR" "$ARTIFACT" \
      || ARTIFACT=""
  fi
  [ -n "$ARTIFACT" ] && [ -f "$ARTIFACT" ] && chmod +x "$ARTIFACT" || ARTIFACT=""
fi

if [ -z "$ARTIFACT" ]; then
  ARTIFACT="$DIST/Oxide-$VERSION$SUFFIX-$ARCH.tar.gz"
  echo "WARNING: no AppImage produced (appimagetool unavailable/failed)." >&2
  echo "WARNING: falling back to tarball of the staged AppDir: $ARTIFACT" >&2
  echo "WARNING: extract it and run ./AppRun; install appimagetool or rerun" >&2
  echo "WARNING: online for a real .AppImage." >&2
  tar -czf "$ARTIFACT" -C target --transform 's,^Oxide\.AppDir,oxide-desktop,' \
      Oxide.AppDir
  if [ "${OXIDE_REQUIRE_APPIMAGE:-0}" = 1 ]; then
    echo "error: OXIDE_REQUIRE_APPIMAGE=1 and no AppImage was produced" >&2
    exit 1
  fi
fi

( cd "$DIST" && sha256sum "$(basename "$ARTIFACT")" > "$(basename "$ARTIFACT").sha256" )
echo "artifact: $ARTIFACT"
ls -lh "$ARTIFACT" "$ARTIFACT.sha256"
cat "$ARTIFACT.sha256"
