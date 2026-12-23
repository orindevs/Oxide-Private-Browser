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

ENV_ROOT=/var/tmp/flutter-env
FLUTTER_VERSION=3.50.3
# pinned SHA-256 of flutter_linux_3.50.3-stable.tar.xz (linux x64),
# verified against the official releases_linux.json. Update together with
# FLUTTER_VERSION; the download is refused on mismatch.
FLUTTER_SHA256=2e33e549e2dc61593bad95296ca55da2bae072c2d84e9c010d80a982037364ce
FLUTTER_DIR="$ENV_ROOT/flutter"
URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
ENV_FILE="/home/user/flutter-env.sh"

mkdir -p "$ENV_ROOT/home" "$ENV_ROOT/pub-cache" "$ENV_ROOT/gradle" \
  "$ENV_ROOT/npm-cache" "$ENV_ROOT/xdg-cache" "$ENV_ROOT/legacy"

if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
  echo "Installing Flutter $FLUTTER_VERSION into $FLUTTER_DIR ..."
  cd "$ENV_ROOT"
  curl -fsSL -o flutter.tar.xz "$URL"
  if ! echo "$FLUTTER_SHA256  flutter.tar.xz" | sha256sum -c -; then
    echo "Flutter tarball checksum mismatch; refusing to install." >&2
    rm -f flutter.tar.xz
    exit 1
  fi
  tar -xJf flutter.tar.xz
  rm -f flutter.tar.xz
else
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

# Write the activation file (idempotent). Safe to re-run.
cat > "$ENV_FILE" <<'EOF'
# Activates the Flutter toolchain kept outside the workspace.
#   source ~/flutter-env.sh
export FLUTTER_ENV=/var/tmp/flutter-env
export HOME="$FLUTTER_ENV/home"
export PUB_CACHE="$FLUTTER_ENV/pub-cache"
export GRADLE_USER_HOME="$FLUTTER_ENV/gradle"
export npm_config_cache="$FLUTTER_ENV/npm-cache"
export XDG_CACHE_HOME="$FLUTTER_ENV/xdg-cache"
export PATH="$FLUTTER_ENV/flutter/bin:$PATH"
EOF

# Check the SDK with the same environment the file sets up.
export FLUTTER_ENV="$ENV_ROOT" HOME="$ENV_ROOT/home" PUB_CACHE="$ENV_ROOT/pub-cache"
export GRADLE_USER_HOME="$ENV_ROOT/gradle" npm_config_cache="$ENV_ROOT/npm-cache"
export XDG_CACHE_HOME="$ENV_ROOT/xdg-cache" PATH="$FLUTTER_DIR/bin:$PATH"
flutter --version | head -1
echo "Flutter ready. Activate with: source ~/flutter-env.sh"
