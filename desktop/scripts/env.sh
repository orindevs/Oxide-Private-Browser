# Source from repo root:  . scripts/env.sh
# Sandbox toolchain + CEF location. CEF_PATH is load-bearing: without it
# cef-dll-sys re-downloads the ~340 MB CEF archive into target/.
export RUSTUP_HOME="$HOME/workspace/code-reviews/oxide-browser/toolchain/rustup"
export CARGO_HOME="$HOME/workspace/code-reviews/oxide-browser/toolchain/cargo"
export PATH="$CARGO_HOME/bin:$PATH"
export CARGO_TARGET_DIR="$PWD/target"
export TMPDIR="$PWD/target/tmp"
export CEF_PATH="$PWD/cef"
mkdir -p "$TMPDIR"
