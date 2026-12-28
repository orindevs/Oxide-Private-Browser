#!/bin/bash
# Run a harness AutoConfig in the compiled ESR under Xvfb and collect a
# result file. Usage:
#   run-firefox-harness.sh <workdir> <cfg-file> <result-file> [url]
# <workdir> must have room for a Firefox profile + hardlinked install;
# do NOT use a small tmpfs. Firefox source install: $OXIDE_FF_INSTALL
# (default /tmp/oxide-ff/firefox, the compiled ESR 153.9 tree).
# Extra files to copy beside oxide.cfg: $OXIDE_HARNESS_EXTRA (space list).
set -u
WORK="$1"; CFG="$2"; RESULT="$3"; URL="${4:-about:blank}"
FF_SRC="${OXIDE_FF_INSTALL:-/tmp/oxide-ff/firefox}"
[ -x "$FF_SRC/firefox" ] || { echo "no firefox at $FF_SRC (set OXIDE_FF_INSTALL)"; exit 2; }
rm -rf "$WORK/ff" "$WORK/profile" "$WORK/home" "$WORK/xdg"
mkdir -p "$WORK/profile" "$WORK/home" "$WORK/xdg"
cp -al "$FF_SRC" "$WORK/ff" 2>/dev/null || { rm -rf "$WORK/ff"; mkdir -p "$WORK/ff"; cp -a "$FF_SRC/." "$WORK/ff/"; }
rm -f "$WORK/ff/oxide.cfg" "$WORK/ff/oxide-native.js" "$WORK/ff/oxide-onboarding.js"
sed "s|__OXIDE_RESULT__|$RESULT|g" "$CFG" > "$WORK/ff/oxide.cfg"
for f in ${OXIDE_HARNESS_EXTRA:-}; do cp "$f" "$WORK/ff/$(basename "$f")"; done
mkdir -p "$WORK/ff/defaults/pref"
cat > "$WORK/ff/defaults/pref/autoconfig.js" <<'EOF'
pref("general.config.filename", "oxide.cfg");
pref("general.config.obscure_value", 0);
pref("general.config.sandbox_enabled", false);
EOF
cat > "$WORK/profile/user.js" <<EOF
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("app.update.enabled", false);
user_pref("extensions.update.enabled", false);
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("oxide.onboarding.done", true);
user_pref("gfx.webrender.software", true);
user_pref("layers.acceleration.disabled", true);
user_pref("oxide.probe.result", "$RESULT");
user_pref("xpinstall.signatures.required", false);
EOF
cat > "$WORK/profile/xulstore.json" <<'EOF'
{"chrome://browser/content/browser.xhtml":{"main-window":{"width":"1400","height":"900","screenX":"0","screenY":"0","sizemode":"maximized"}}}
EOF
chmod -R a+rwX "$WORK/profile" "$WORK/home" "$WORK/xdg" 2>/dev/null
chmod a+rX "$WORK/ff" "$WORK/ff/defaults/pref" 2>/dev/null; chmod 644 "$WORK/ff/oxide.cfg"
rm -f "$RESULT"
DISP=":$(( (RANDOM % 200) + 100 ))"
Xvfb "$DISP" -ac -screen 0 1400x900x24 >"$WORK/xvfb.log" 2>&1 &
XVFB=$!
sleep 2
# nobody cannot traverse a private home dir; OXIDE_HARNESS_USER=root runs
# as the current user with the content sandbox off (harness only, never
# a shipped setting).
if [ "${OXIDE_HARNESS_USER:-nobody}" = "root" ]; then
  HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/xdg" DISPLAY="$DISP" \
    LIBGL_ALWAYS_SOFTWARE=1 MOZ_DISABLE_CONTENT_SANDBOX=1 \
    timeout "${OXIDE_HARNESS_TIMEOUT:-60}" "$WORK/ff/firefox" --no-remote \
    --profile "$WORK/profile" "$URL" > "$WORK/firefox.log" 2>&1
else
  timeout "${OXIDE_HARNESS_TIMEOUT:-60}" su nobody -s /bin/bash -c \
    "HOME=$WORK/home XDG_RUNTIME_DIR=$WORK/xdg DISPLAY=$DISP LIBGL_ALWAYS_SOFTWARE=1 $WORK/ff/firefox --no-remote --profile $WORK/profile '$URL'" \
    > "$WORK/firefox.log" 2>&1
fi
echo "firefox exit=$?"
kill $XVFB 2>/dev/null
# IOUtils writes from AutoConfig scope are unreliable in this sandbox;
# drivers also stash base64 results in the oxide.harness.result pref.
if [ ! -f "$RESULT" ] && [ -f "$WORK/profile/prefs.js" ]; then
  python3 - "$WORK/profile/prefs.js" "$RESULT" <<'PY'
import base64, re, sys
m = re.search(r'user_pref\("oxide\.harness\.result",\s*"([A-Za-z0-9+/=]+)"\)',
              open(sys.argv[1], encoding="utf-8", errors="replace").read())
if m:
    open(sys.argv[2], "wb").write(base64.b64decode(m.group(1)))
PY
fi
if [ -f "$RESULT" ]; then cat "$RESULT"; else echo "NO RESULT FILE"; tail -n 25 "$WORK/firefox.log"; exit 1; fi
