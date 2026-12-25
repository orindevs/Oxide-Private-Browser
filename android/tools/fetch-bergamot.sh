#!/usr/bin/env bash
# Re-fetch the bundled Mozilla Bergamot engine (MPL-2.0) from official
# Mozilla sources and verify pinned SHA-256 hashes. See
# android/app/src/main/assets/oxide_translate/NOTICE.md for provenance.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST=android/app/src/main/assets/oxide_translate
WASM_URL="https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-wasm/05082c31-aee8-4249-9e01-c1865afd7520.wasm"
WASM_SHA="a3a89d9ad0a4ed8f27bf3e403701b23f5709816f6376438503f2fa5b0182c2dc"
# Firefox commit ac8fd43fe1a87308d30ba1faab5f6a2c3cb33f68, bergamot v0.6.0 glue.
GLUE_URL="https://raw.githubusercontent.com/mozilla-firefox/firefox/ac8fd43fe1a87308d30ba1faab5f6a2c3cb33f68/toolkit/components/translations/bergamot-translator/bergamot-translator.js"
GLUE_SHA="faff1ef6285b0d26f01787776fd49299dfb756ecb9688aa990c250e66797b47d"
LICENSE_URL="https://raw.githubusercontent.com/mozilla-firefox/firefox/ac8fd43fe1a87308d30ba1faab5f6a2c3cb33f68/toolkit/components/translations/bergamot-translator/LICENSE"
LICENSE_SHA="1f256ecad192880510e84ad60474eab7589218784b9a50bc7ceee34c2b91f1d5"

fetch() { # url sha dest max_bytes
  local tmp
  # mktemp creates a private (0600) unpredictable file; the download is
  # size-bounded and hash-verified before it replaces the destination.
  tmp="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f -- '$tmp'" RETURN
  curl -fSL --retry 3 --max-filesize "$4" -o "$tmp" "$1"
  echo "$2  $tmp" | sha256sum -c -
  if [ -L "$3" ]; then echo "refusing to replace symlink: $3" >&2; return 1; fi
  mv "$tmp" "$3"
  trap - RETURN
  echo "ok: $3 ($(wc -c < "$3") bytes)"
}
fetch "$WASM_URL" "$WASM_SHA" "$DEST/bergamot-translator.wasm" 67108864
fetch "$GLUE_URL" "$GLUE_SHA" "$DEST/bergamot-translator.js" 16777216
fetch "$LICENSE_URL" "$LICENSE_SHA" "$DEST/LICENSE" 1048576
