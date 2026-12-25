#!/bin/bash
# Installs or repairs the Flutter toolchain outside the workspace.
#
# Everything heavy lives in /var/tmp/flutter-env: the SDK, the pub cache, the
# Gradle/npm caches, and a private HOME (Flutter's config dir clashes with the
# workspace). /var/tmp may be cleared when the sandbox is recycled, so re-run
# this script then. It is idempotent.
#
# Activate in a shell with:   source ~/flutter-env.sh
set -eu
umask 077

ENV_ROOT="${OXIDE_FLUTTER_ENV:-/var/tmp/flutter-env}"
FLUTTER_VERSION=3.50.3
# pinned SHA-256 of flutter_linux_3.50.3-stable.tar.xz (linux x64),
# verified against the official releases_linux.json. Update together with
# FLUTTER_VERSION; the download is refused on mismatch.
FLUTTER_SHA256=2e33e549e2dc61593bad95296ca55da2bae072c2d84e9c010d80a982037364ce
FLUTTER_DIR="$ENV_ROOT/flutter"
URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
ENV_FILE="$HOME/flutter-env.sh"

# $ENV_ROOT is a predictable path in a world-writable directory and becomes
# HOME/PATH for later builds: only use it if it is our own private (0700)
# directory tree; a planted symlink or foreign-owned tree fails closed.
# shellcheck source=tools/_private_dir.sh
. "$(dirname "$0")/_private_dir.sh"
oxide_ensure_private_dir "$ENV_ROOT"
for sub in home pub-cache gradle npm-cache xdg-cache legacy; do
  oxide_ensure_private_dir "$ENV_ROOT/$sub"
done
if [ -e "$FLUTTER_DIR" ] || [ -L "$FLUTTER_DIR" ]; then
  oxide_require_owned_path "$FLUTTER_DIR"
fi

if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
  echo "Installing Flutter $FLUTTER_VERSION into $FLUTTER_DIR ..."
  # Download (bounded, 2 GiB) to an unpredictable private temp file and
  # extract into a private staging dir; never extract over an existing tree.
  DL_TMP=$(mktemp "$ENV_ROOT/.flutter-tar.XXXXXX")
  STAGE=$(mktemp -d "$ENV_ROOT/.flutter-stage.XXXXXX")
  trap 'rm -rf -- "$DL_TMP" "$STAGE"' EXIT
  curl -fsSL --max-filesize 2147483648 -o "$DL_TMP" "$URL"
  if ! echo "$FLUTTER_SHA256  $DL_TMP" | sha256sum -c -; then
    echo "Flutter tarball checksum mismatch; refusing to install." >&2
    exit 1
  fi
  tar -xJf "$DL_TMP" -C "$STAGE"
  if [ -e "$FLUTTER_DIR" ]; then
    echo "$FLUTTER_DIR exists but has no runnable bin/flutter; refusing to extract over it." >&2
    echo "Delete $FLUTTER_DIR and re-run for a checksum-verified install." >&2
    exit 1
  fi
  mv "$STAGE/flutter" "$FLUTTER_DIR"
  oxide_require_owned_path "$FLUTTER_DIR/bin/flutter"
else
  # Verify ownership/mode of the existing binary before executing it.
  oxide_require_owned_path "$FLUTTER_DIR/bin/flutter"
  # an already-installed SDK cannot be re-verified against the
  # tarball hash, but it must at least be the pinned version — never
  # silently adopt whatever happens to be sitting in $FLUTTER_DIR.
  # (A tampered binary could lie about its version; for full assurance
  # delete $FLUTTER_DIR and re-run to get the checksum-verified install.)
  EXISTING_VERSION="$("$FLUTTER_DIR/bin/flutter" --version 2>/dev/null | head -1 || true)"
  case "$EXISTING_VERSION" in
    "Flutter $FLUTTER_VERSION "*|"Flutter $FLUTTER_VERSION")
      echo "Existing Flutter $FLUTTER_VERSION found in $FLUTTER_DIR (version-checked, not re-verified against the tarball hash)."
      ;;
    *)
      echo "Existing Flutter in $FLUTTER_DIR reports '${EXISTING_VERSION:-unknown}', not the pinned $FLUTTER_VERSION; refusing to use it." >&2
      echo "Delete $FLUTTER_DIR and re-run for a checksum-verified install." >&2
      exit 1
      ;;
  esac
fi

# Write the activation file (idempotent). Safe to re-run. Refuse a planted
# symlink and write via a private temp file in the same directory.
oxide_refuse_symlink_file "$ENV_FILE"
ENV_TMP=$(mktemp "$(dirname -- "$ENV_FILE")/.flutter-env.XXXXXX")
{
  echo '# Activates the Flutter toolchain kept outside the workspace.'
  echo '#   source ~/flutter-env.sh'
  printf 'export FLUTTER_ENV=%q\n' "$ENV_ROOT"
  echo 'export HOME="$FLUTTER_ENV/home"'
  echo 'export PUB_CACHE="$FLUTTER_ENV/pub-cache"'
  echo 'export GRADLE_USER_HOME="$FLUTTER_ENV/gradle"'
  echo 'export npm_config_cache="$FLUTTER_ENV/npm-cache"'
  echo 'export XDG_CACHE_HOME="$FLUTTER_ENV/xdg-cache"'
  echo 'export PATH="$FLUTTER_ENV/flutter/bin:$PATH"'
} > "$ENV_TMP"
mv "$ENV_TMP" "$ENV_FILE"

# Check the SDK with the same environment the file sets up.
export FLUTTER_ENV="$ENV_ROOT" HOME="$ENV_ROOT/home" PUB_CACHE="$ENV_ROOT/pub-cache"
export GRADLE_USER_HOME="$ENV_ROOT/gradle" npm_config_cache="$ENV_ROOT/npm-cache"
export XDG_CACHE_HOME="$ENV_ROOT/xdg-cache" PATH="$FLUTTER_DIR/bin:$PATH"
flutter --version | head -1
echo "Flutter ready. Activate with: source ~/flutter-env.sh"
