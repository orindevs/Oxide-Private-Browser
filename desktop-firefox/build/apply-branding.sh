#!/bin/sh
# Apply Oxide branding to a Firefox ESR 153.9 source tree.
#
# Usage:  ./apply-branding.sh /path/to/firefox-esr-153.9-source
#
# What it does, in order:
#   1. Verifies the tree really is ESR 153.9 (browser/config/version.txt).
#   2. Seeds browser/branding/oxide from browser/branding/unofficial, so
#      any asset Oxide has not replaced yet (installer bitmaps, stub
#      artwork, ...) still exists and the build does not break on a
#      missing file. Re-running keeps the seed and re-applies the overlay.
#   3. Overlays build/branding/oxide/ (name, strings, prefs, icons).
#   4. Patches browser/confvars.sh: vendor, basename, app-id, MAR channel.
#      Fails loudly if an expected line is not found -- a silent no-op here
#      would ship a browser that still calls itself Firefox/Mozilla.
#   5. Copies distribution/policies.json (+ extensions/) into the tree's
#      distribution staging area if present; packaging also copies it into
#      the final install dir (see README.md -- verify it lands).
#
# It does NOT compile anything and does NOT touch the Windows route.
set -eu

SRC=${1:?usage: apply-branding.sh /path/to/esr-153.9-source}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

[ -f "$SRC/browser/config/version.txt" ] || {
  echo "error: $SRC does not look like a Firefox source tree" >&2; exit 1; }
VERSION=$(cat "$SRC/browser/config/version.txt")
case "$VERSION" in
  153.9*) echo "ESR version: $VERSION" ;;
  *) echo "error: expected ESR 153.9.x, found $VERSION." >&2
     echo "Re-verify every branding file against this version before" >&2
     echo "forcing it; upstream renames branding assets between ESRs." >&2
     exit 1 ;;
esac

UNOFFICIAL="$SRC/browser/branding/unofficial"
OXIDE="$SRC/browser/branding/oxide"
[ -d "$UNOFFICIAL" ] || { echo "error: $UNOFFICIAL missing" >&2; exit 1; }

if [ ! -d "$OXIDE" ]; then
  echo "seeding $OXIDE from unofficial branding"
  cp -R "$UNOFFICIAL" "$OXIDE"
fi

# Oxide Desktop version baked into About/updater. First release is
# 0.1.0 Beta (Qasim 2026-12-27): machine version 0.1.0, Beta is the
# label/channel. Override OXIDE_DESKTOP_VERSION=X.Y.Z per release;
# OXIDE_UPDATE_PUBLIC_KEY (base64 Ed25519) overrides the baked-in
# 2026-12-27 public key for rotation; normally leave it unset.
OXIDE_DESKTOP_VERSION=${OXIDE_DESKTOP_VERSION:-0.1.2}
case "$OXIDE_DESKTOP_VERSION" in
  [0-9]*.[0-9]*.[0-9]*)
    case "$OXIDE_DESKTOP_VERSION" in
      *[!0-9.]*|*..*|.*|*.) echo "error: OXIDE_DESKTOP_VERSION must be X.Y.Z" >&2; exit 1 ;;
    esac ;;
  *) echo "error: OXIDE_DESKTOP_VERSION must be X.Y.Z" >&2; exit 1 ;;
esac
if [ -n "${OXIDE_UPDATE_PUBLIC_KEY:-}" ]; then
  case "$OXIDE_UPDATE_PUBLIC_KEY" in
    *[!A-Za-z0-9+/=]*)
      echo "error: OXIDE_UPDATE_PUBLIC_KEY must be base64" >&2; exit 1 ;;
  esac
  # 32-byte Ed25519 public key = 44-char base64 with one pad.
  [ "${#OXIDE_UPDATE_PUBLIC_KEY}" -eq 44 ] || {
    echo "error: OXIDE_UPDATE_PUBLIC_KEY must be a 32-byte base64 key" >&2
    exit 1; }
fi
echo "overlaying Oxide branding from $HERE/branding/oxide"
# cp -R of the overlay contents over the seed (portable; no rsync needed).
cp -R "$HERE/branding/oxide/." "$OXIDE/"
BRANDING_PREFS="$OXIDE/pref/firefox-branding.js"
if [ -n "$OXIDE_DESKTOP_VERSION" ]; then
  sed -i.bak "s|^pref(\"oxide.desktop.version\", \".*\");|pref(\"oxide.desktop.version\", \"$OXIDE_DESKTOP_VERSION\");|" "$BRANDING_PREFS"
  sed -i.bak "s|^pref(\"oxide.desktop.versionLabel\", \".*\");|pref(\"oxide.desktop.versionLabel\", \"$OXIDE_DESKTOP_VERSION Beta\");|" "$BRANDING_PREFS"
  rm -f "$BRANDING_PREFS.bak"
  grep -q "oxide.desktop.version\", \"$OXIDE_DESKTOP_VERSION\"" "$BRANDING_PREFS" || {
    echo "error: failed to bake oxide.desktop.version" >&2; exit 1; }
  echo "  oxide.desktop.version=$OXIDE_DESKTOP_VERSION"
else
  echo "  oxide.desktop.version not set (About shows engine version)"
fi
if [ -n "${OXIDE_UPDATE_PUBLIC_KEY:-}" ]; then
  sed -i.bak "s|^pref(\"oxide.update.publicKey\", \".*\");|pref(\"oxide.update.publicKey\", \"$OXIDE_UPDATE_PUBLIC_KEY\");|" "$BRANDING_PREFS"
  rm -f "$BRANDING_PREFS.bak"
  grep -q 'oxide.update.publicKey", "[^"]' "$BRANDING_PREFS" || {
    echo "error: failed to bake oxide.update.publicKey" >&2; exit 1; }
  echo "  oxide.update.publicKey baked (value not printed)"
fi

# oxide.exe version resource (browser/app/module.ver): Oxide
# version, not ESR. Hand-patched trees carried 0.1.0 here.
MODULE_VER="$SRC/browser/app/module.ver"
if [ -f "$MODULE_VER" ] && [ -n "$OXIDE_DESKTOP_VERSION" ]; then
  COMMA_VERSION=$(echo "$OXIDE_DESKTOP_VERSION" | tr . ,),0
  sed -i.bak "s|^WIN32_MODULE_PRODUCTVERSION=.*|WIN32_MODULE_PRODUCTVERSION=$COMMA_VERSION|" "$MODULE_VER"
  sed -i.bak "s|^WIN32_MODULE_FILEVERSION=.*|WIN32_MODULE_FILEVERSION=$COMMA_VERSION|" "$MODULE_VER"
  sed -i.bak "s|^WIN32_MODULE_PRODUCTVERSION_STRING=.*|WIN32_MODULE_PRODUCTVERSION_STRING=$OXIDE_DESKTOP_VERSION|" "$MODULE_VER"
  sed -i.bak "s|^WIN32_MODULE_FILEVERSION_STRING=.*|WIN32_MODULE_FILEVERSION_STRING=$OXIDE_DESKTOP_VERSION|" "$MODULE_VER"
  rm -f "$MODULE_VER.bak"
  grep -q "WIN32_MODULE_FILEVERSION_STRING=$OXIDE_DESKTOP_VERSION" "$MODULE_VER" || {
    echo "error: failed to bake module.ver version" >&2; exit 1; }
  echo "  module.ver version=$OXIDE_DESKTOP_VERSION"
fi

CONFVARS="$SRC/browser/confvars.sh"
[ -f "$CONFVARS" ] || { echo "error: $CONFVARS missing" >&2; exit 1; }
cp "$CONFVARS" "$CONFVARS.oxide-orig"

patch_confvar() {
  # $1 = variable, $2 = new value (already quoted if needed)
  if grep -q "^$1=" "$CONFVARS"; then
    # Use | as delimiter; values contain no |.
    sed -i.bak "s|^$1=.*|$1=$2|" "$CONFVARS"
    rm -f "$CONFVARS.bak"
  else
    echo "error: $1 not found in confvars.sh -- upstream layout changed." >&2
    echo "Patch it by hand and update this script; do not ship unpatched." >&2
    exit 1
  fi
  grep -q "^$1=$2\$" "$CONFVARS" || {
    echo "error: failed to set $1=$2 in confvars.sh" >&2; exit 1; }
  echo "  $1=$2"
}

echo "patching browser/confvars.sh (backup: confvars.sh.oxide-orig)"
# ESR 153.9: MOZ_APP_VENDOR/MOZ_APP_ID moved from confvars.sh to
# imply_option() in browser/moz.configure; basename comes from
# --with-app-basename=Oxide in the mozconfig; MAR channel from
# mozconfig env. Patch the imply_option values in place.
if grep -q '^MOZ_APP_VENDOR=' "$CONFVARS"; then
  patch_confvar MOZ_APP_VENDOR Orin
  patch_confvar MOZ_APP_BASENAME Oxide
  patch_confvar MOZ_APP_ID '{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}'
else
  MOZCONF="$SRC/browser/moz.configure"
  sed -i.bak 's/imply_option("MOZ_APP_VENDOR", "Mozilla")/imply_option("MOZ_APP_VENDOR", "Orin")/' "$MOZCONF"
  sed -i.bak 's/imply_option("MOZ_APP_ID", "{ec8030f7-c20a-464f-9b0e-13a3a9e97384}")/imply_option("MOZ_APP_ID", "{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}")/' "$MOZCONF"
  rm -f "$MOZCONF.bak"
  grep -q 'imply_option("MOZ_APP_VENDOR", "Orin")' "$MOZCONF" || { echo "error: vendor patch failed" >&2; exit 1; }
  grep -q 'imply_option("MOZ_APP_ID", "{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}")' "$MOZCONF" || { echo "error: app-id patch failed" >&2; exit 1; }
  echo "  MOZ_APP_VENDOR=Orin MOZ_APP_ID={2eab4f4e-...} (browser/moz.configure)"
  echo "  MOZ_APP_BASENAME via mozconfig --with-app-basename=Oxide"
fi

# MAR channel ids: only if the lines exist in this ESR (updater is disabled,
# but a firefox-* channel string must not survive into the binary).
if grep -q 'MAR_CHANNEL_ID=firefox' "$CONFVARS"; then
  sed -i.bak 's/MAR_CHANNEL_ID=firefox[^ ]*/MAR_CHANNEL_ID=oxide-release/g; s/ACCEPTED_MAR_CHANNEL_IDS=firefox[^ ]*/ACCEPTED_MAR_CHANNEL_IDS=oxide-release/g' "$CONFVARS"
  rm -f "$CONFVARS.bak"
  echo "  MAR channel -> oxide-release"
fi

# Distribution policies + bundled XPIs: stage beside the source
# tree; packaging copies distribution/ beside the binary (README).
# XPIs are built from the slices if dist/ is missing/stale, and
# the count is verified against packaging/bundled-extensions.json
# so a missing slice (e.g. Vault) fails here, not on a user's PC
# as "Vault unavailable".
mkdir -p "$SRC/distribution/extensions"
cp "$HERE/distribution/policies.json" "$SRC/distribution/policies.json"
ROOT=$(CDPATH= cd -- "$HERE/.." && pwd)
# Always repack: a stale dist/ XPI silently ships old slice code
# (fresh installs then miss fixes that are in source).
echo "building bundled XPIs from current source"
python3 "$ROOT/build-xpis.py" >/dev/null
EXPECTED=$(python3 -c "import json,sys;print(len(json.load(open(sys.argv[1]))))" \
  "$ROOT/packaging/bundled-extensions.json")
# Exact bundled set only: clear staged XPIs first so a retired
# slice cannot linger, copy by id from the manifest list.
rm -f "$SRC/distribution/extensions/"*.xpi
COUNT=0
for id in $(python3 -c "import json,sys;print(' '.join(r['id'] for r in json.load(open(sys.argv[1]))))" \
  "$ROOT/packaging/bundled-extensions.json"); do
  case "$id" in
    *[!A-Za-z0-9._@-]*|*..*|/*)
      echo "error: bad bundled extension id: $id" >&2; exit 1 ;;
  esac
  [ -f "$ROOT/dist/$id.xpi" ] || {
    echo "error: bundled XPI missing after rebuild: $id.xpi" >&2; exit 1; }
  cp "$ROOT/dist/$id.xpi" "$SRC/distribution/extensions/"
  COUNT=$((COUNT + 1))
done
[ "$COUNT" -eq "$EXPECTED" ] || {
  echo "error: staged $COUNT distribution XPIs, expected $EXPECTED" >&2
  exit 1; }
echo "staged distribution/policies.json + $COUNT bundled XPIs"
# Signing prefs are defaults in branding prefs; verify all four
# survived the overlay, and stage the standalone snippet too.
for pref in xpinstall.signatures.required extensions.autoDisableScopes \
    extensions.enabledScopes extensions.installDistroAddons; do
  grep -q "$pref" "$BRANDING_PREFS" || {
    echo "error: signing pref $pref missing from branding prefs" >&2
    exit 1; }
done
# NOTE: the loadable copy is defaults/pref/oxide-signing-prefs.js,
# staged by stage-package.py into the installer payload below.
# (It used to be copied to distribution/ here, where nothing loads
# it; the 0.1.0 zip only had it by manual copy.)
echo "signing prefs verified (unsigned bundled XPIs, ESR/fork only)"

# Vault native host: stage host + launcher + NSIS fragment where
# the installer script can File them (installer-vault.nsh).
VAULT_STAGE="$SRC/browser/installer/windows/nsis/oxide-vault"
mkdir -p "$VAULT_STAGE"
cp "$ROOT/build/windows/vault-keychain/oxide_vault_keychain.py" \
   "$ROOT/build/windows/vault-keychain/oxide_vault_keychain.bat" \
   "$ROOT/build/windows/vault-keychain/installer-vault.nsh" \
   "$VAULT_STAGE/"
echo "staged vault native host (HKCU registration in installer-vault.nsh)"

# Tor native host: stage host + launcher + NSIS fragment where the
# installer script can File them (installer-tor.nsh). The Tor
# Expert Bundle itself is fetched+verified separately into
# oxide-tor/bundle (Fetch-TorExpertBundle.ps1); without it the
# installer still builds and Tor reports unavailable honestly.
TOR_STAGE="$SRC/browser/installer/windows/nsis/oxide-tor"
mkdir -p "$TOR_STAGE"
cp "$ROOT/private-tor/native-host/oxide-tor-host.py" \
   "$ROOT/build/windows/tor/oxide-tor-host.cmd" \
   "$ROOT/build/windows/tor/installer-tor.nsh" \
   "$TOR_STAGE/"
if [ -f "$TOR_STAGE/bundle/tor/tor.exe" ]; then
  echo "staged Tor native host + bundle (HKCU registration in installer-tor.nsh)"
else
  echo "WARNING: staged Tor host but NO Tor bundle at $TOR_STAGE/bundle --" >&2
  echo "run build/windows/tor/Fetch-TorExpertBundle.ps1 before packaging," >&2
  echo "or Tor will be unavailable in the installed build." >&2
fi

# Oxide payload for the installer: autoconfig/native/onboarding,
# fonts, wallpapers, defaults/pref, profile template, distribution
# policies+fresh XPIs, Tor+vault host files -- staged in exact
# install-dir layout by build/stage-package.py (hash-verified
# against source) and File'd by patch-installer.py (CRIT-01).
# Embeddable Python for Tor+Vault native hosts (defect 19/25):
# stage into both macro dirs so installer-tor/vault.nsh File it.
# Source: build/windows/python-embed/python (python.org embeddable
# zip unpacked at packaging time, not in repo). Without it hosts
# only work on PCs that already have py/python.
PYTHON_EMBED="$ROOT/build/windows/python-embed/python"
if [ -f "$PYTHON_EMBED/python.exe" ]; then
  for stage in "$TOR_STAGE" "$VAULT_STAGE"; do
    rm -rf "$stage/python"
    cp -R "$PYTHON_EMBED" "$stage/python"
  done
  echo "staged embeddable Python for Tor+Vault hosts"
else
  echo "WARNING: no embeddable Python at $PYTHON_EMBED --" >&2
  echo "Tor/Vault hosts will fail on PCs without Python." >&2
  echo "Set OXIDE_REQUIRE_TOR_BUNDLE=1 for release packaging to" >&2
  echo "make missing Tor bundle/Python fatal." >&2
fi

PAYLOAD_STAGE="$SRC/browser/installer/windows/nsis/oxide-payload"
if [ "${OXIDE_REQUIRE_TOR_BUNDLE:-}" = "1" ]; then
  python3 "$ROOT/build/stage-package.py" --payload "$PAYLOAD_STAGE" \
    --require-tor-bundle
else
  python3 "$ROOT/build/stage-package.py" --payload "$PAYLOAD_STAGE"
fi

# Installer: Oxide Browser Setup title/icon, per-user no-UAC,
# %LOCALAPPDATA%\Programs\Oxide, HKCU. Unsigned: SmartScreen
# will say Unknown publisher (honest; see docs/BRANDING-INSTALLER.md).
python3 "$HERE/patch-installer.py" "$SRC"

cat <<'EOF'

Branding applied. Next (see build/README.md):
  cp build/mozconfig.linux   <src>/.mozconfig     # or mozconfig.windows
  cd <src> && ./mach bootstrap --application-choice browser
  ./mach build && ./mach package
Then verify branding in the built package (README checklist) -- applying
these files is not proof that no Firefox/Mozilla string survived.
EOF
