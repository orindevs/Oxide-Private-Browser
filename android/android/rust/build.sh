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

RUST_VERSION="1.100.1"
NDK_VERSION="28.2.13676358"
API_LEVEL="26" # Oxide minSdk

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRATE_DIR="$SCRIPT_DIR/oxide_adblock"
ANDROID_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_ROOT="$(cd "$ANDROID_DIR/.." && pwd)"
# <oxide-browser>/toolchain, sibling of fixed/oxide-browser-reviewed
TOOLCHAIN_DIR="${OXIDE_TOOLCHAIN_DIR:-$PROJECT_ROOT/../../toolchain}"
TOOLCHAIN_DIR="$(mkdir -p "$TOOLCHAIN_DIR" && cd "$TOOLCHAIN_DIR" && pwd)"

export RUSTUP_HOME="$TOOLCHAIN_DIR/rustup"
export CARGO_HOME="$TOOLCHAIN_DIR/cargo"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$TOOLCHAIN_DIR/cargo-target-oxide_adblock}"
export PATH="$CARGO_HOME/bin:$PATH"

# --- Rust toolchain (pinned) -------------------------------------------------
if ! command -v rustup >/dev/null 2>&1; then
    echo "Installing rustup into $CARGO_HOME ..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --no-modify-path --profile minimal --default-toolchain none
fi
rustup toolchain install "$RUST_VERSION" --profile minimal \
    --target aarch64-linux-android --target x86_64-linux-android --target armv7-linux-androideabi
rustc +"$RUST_VERSION" --version

# --- Android NDK (pinned) ----------------------------------------------------
NDK_DIR="${ANDROID_NDK_HOME:-$TOOLCHAIN_DIR/android-sdk/ndk/$NDK_VERSION}"
LLVM_BIN="$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin"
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
