#!/usr/bin/env bash
# Build liboxide_adblock.so (Brave adblock-rust via JNI) for arm64-v8a and
# x86_64 and install into android/app/src/main/jniLibs/<abi>/.
#
# Pinned, reproducible: Rust 1.100.1 (rust-toolchain.toml + Cargo.lock),
# NDK 28.2.13676358, API 26 (Oxide minSdk). Everything Rust-related lives
# under the Oxide toolchain dir (RUSTUP_HOME/CARGO_HOME there, nothing in
# $HOME root). Override locations with OXIDE_TOOLCHAIN_DIR / ANDROID_NDK_HOME.
# See docs/ADBLOCK_RUST.md.
set -euo pipefail
umask 077

RUST_VERSION="1.100.1"
# Pinned rustup installer: version + SHA-256 per host arch, verified before
# anything downloaded is executed. Update all three together; a mismatch or
# an unlisted arch fails closed (install rustup yourself and re-run).
# Hashes are the published rustup-init 1.29.3 archive checksums
# (static.rust-lang.org/rustup/archive/1.29.3/<arch>/rustup-init.sha256).
RUSTUP_VERSION="1.29.3"
RUSTUP_SHA256_X86_64="b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55"
RUSTUP_SHA256_AARCH64="9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282"
NDK_VERSION="28.2.13676358"
API_LEVEL="26" # Oxide minSdk

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRATE_DIR="$SCRIPT_DIR/oxide_adblock"
ANDROID_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_ROOT="$(cd "$ANDROID_DIR/.." && pwd)"
# <oxide-browser>/toolchain, sibling of fixed/oxide-browser-reviewed
TOOLCHAIN_DIR="${OXIDE_TOOLCHAIN_DIR:-$PROJECT_ROOT/../../toolchain}"
# The toolchain dir holds executables we run (rustup/cargo/NDK): create it
# private (0700) or verify it is ours and not a planted symlink/tree.
# shellcheck source=tools/_private_dir.sh
. "$PROJECT_ROOT/tools/_private_dir.sh"
case "$TOOLCHAIN_DIR" in
  /*) ;;
  *) TOOLCHAIN_DIR="$PWD/$TOOLCHAIN_DIR" ;;
esac
# Normalise away any ../ components without following symlinks in the leaf.
TOOLCHAIN_DIR="$(python3 -c 'import os,sys; print(os.path.normpath(sys.argv[1]))' "$TOOLCHAIN_DIR")"
oxide_ensure_private_dir "$TOOLCHAIN_DIR"
TOOLCHAIN_DIR="$(cd "$TOOLCHAIN_DIR" && pwd)"

export RUSTUP_HOME="$TOOLCHAIN_DIR/rustup"
export CARGO_HOME="$TOOLCHAIN_DIR/cargo"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$TOOLCHAIN_DIR/cargo-target-oxide_adblock}"
export PATH="$CARGO_HOME/bin:$PATH"

# --- Rust toolchain (pinned) -------------------------------------------------
if [ -e "$CARGO_HOME/bin/rustup" ] || [ -L "$CARGO_HOME/bin/rustup" ]; then
    # A rustup already inside our toolchain dir is executed below: it must
    # be a regular file we own, not a planted symlink/binary.
    oxide_require_owned_path "$CARGO_HOME/bin/rustup"
fi
if ! command -v rustup >/dev/null 2>&1; then
    echo "Installing rustup $RUSTUP_VERSION into $CARGO_HOME ..."
    case "$(uname -m)" in
        x86_64) RUSTUP_ARCH="x86_64-unknown-linux-gnu"; RUSTUP_SHA256="$RUSTUP_SHA256_X86_64" ;;
        aarch64|arm64) RUSTUP_ARCH="aarch64-unknown-linux-gnu"; RUSTUP_SHA256="$RUSTUP_SHA256_AARCH64" ;;
        *)
            echo "error: no pinned rustup-init checksum for arch $(uname -m); install rustup yourself and re-run" >&2
            exit 1
            ;;
    esac
    RUSTUP_TMP="$(mktemp -d "$TOOLCHAIN_DIR/.rustup-init.XXXXXX")"
    trap 'rm -rf -- "$RUSTUP_TMP"' EXIT
    # Bounded download to a private temp file; verified against the pinned
    # checksum before execution. Never pipe a remote script to a shell.
    curl --proto '=https' --tlsv1.2 -sSf --max-filesize 67108864 \
        -o "$RUSTUP_TMP/rustup-init" \
        "https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/$RUSTUP_ARCH/rustup-init"
    if ! echo "$RUSTUP_SHA256  $RUSTUP_TMP/rustup-init" | sha256sum -c - >/dev/null; then
        echo "error: rustup-init checksum mismatch; refusing to execute it" >&2
        exit 1
    fi
    chmod 700 "$RUSTUP_TMP/rustup-init"
    "$RUSTUP_TMP/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none
    rm -rf -- "$RUSTUP_TMP"
    trap - EXIT
    oxide_require_owned_path "$CARGO_HOME/bin/rustup"
fi
rustup toolchain install "$RUST_VERSION" --profile minimal \
    --target aarch64-linux-android --target x86_64-linux-android --target armv7-linux-androideabi
rustc +"$RUST_VERSION" --version

# --- Android NDK (pinned) ----------------------------------------------------
NDK_DIR="${ANDROID_NDK_HOME:-$TOOLCHAIN_DIR/android-sdk/ndk/$NDK_VERSION}"
LLVM_BIN="$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin"
if [ -x "$LLVM_BIN/aarch64-linux-android${API_LEVEL}-clang" ]; then
    oxide_require_owned_path "$LLVM_BIN/aarch64-linux-android${API_LEVEL}-clang"
fi
if [ ! -x "$LLVM_BIN/aarch64-linux-android${API_LEVEL}-clang" ]; then
    echo "error: NDK $NDK_VERSION not found at $NDK_DIR" >&2
    echo "Install it there or set ANDROID_NDK_HOME to an NDK $NDK_VERSION." >&2
    exit 1
fi

# Link with the NDK clang for the target API level; force 16 KB ELF page
# alignment (Android 15+ 16 KB-page devices) regardless of NDK defaults.
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$LLVM_BIN/aarch64-linux-android${API_LEVEL}-clang"
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$LLVM_BIN/x86_64-linux-android${API_LEVEL}-clang"
export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER="$LLVM_BIN/armv7a-linux-androideabi${API_LEVEL}-clang"
export CC_aarch64_linux_android="$LLVM_BIN/aarch64-linux-android${API_LEVEL}-clang"
export CC_x86_64_linux_android="$LLVM_BIN/x86_64-linux-android${API_LEVEL}-clang"
export CC_armv7_linux_androideabi="$LLVM_BIN/armv7a-linux-androideabi${API_LEVEL}-clang"
export AR_aarch64_linux_android="$LLVM_BIN/llvm-ar"
export AR_x86_64_linux_android="$LLVM_BIN/llvm-ar"
export AR_armv7_linux_androideabi="$LLVM_BIN/llvm-ar"
export RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-z,common-page-size=16384 --remap-path-prefix=$HOME=/build --remap-path-prefix=$CRATE_DIR=/oxide_adblock"

build_abi() {
    local target="$1" abi="$2"
    echo "=== Building $target ($abi) ==="
    (cd "$CRATE_DIR" && cargo +"$RUST_VERSION" build --release --locked --target "$target")
    local src="$CARGO_TARGET_DIR/$target/release/liboxide_adblock.so"
    local dst_dir="$ANDROID_DIR/app/src/main/jniLibs/$abi"
    mkdir -p "$dst_dir"
    cp "$src" "$dst_dir/liboxide_adblock.so"
    "$LLVM_BIN/llvm-strip" --strip-unneeded "$dst_dir/liboxide_adblock.so"

    # Verify every LOAD segment is 16 KB aligned; fail the build otherwise.
    local aligns
    aligns="$("$LLVM_BIN/llvm-readelf" -lW "$dst_dir/liboxide_adblock.so" \
        | awk '$1 == "LOAD" { print $NF }')"
    echo "$abi LOAD alignments: $(echo "$aligns" | tr '\n' ' ')"
    local a
    for a in $aligns; do
        if [ "$((a))" -lt 16384 ]; then
            echo "error: $abi LOAD alignment $a < 16384 (16 KB pages)" >&2
            exit 1
        fi
    done
    ls -l "$dst_dir/liboxide_adblock.so"
    sha256sum "$dst_dir/liboxide_adblock.so"
}

build_abi aarch64-linux-android arm64-v8a
build_abi x86_64-linux-android x86_64
build_abi armv7-linux-androideabi armeabi-v7a
echo "Done. .so files installed under $ANDROID_DIR/app/src/main/jniLibs/"
