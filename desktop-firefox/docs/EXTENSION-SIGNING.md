# Extension signing — AMO vs branded-fork built-in (pre-compile prep)

Status 2026-12-27. Detail + scripts: `build/patches/extension-signing.md`,
`build/windows/signing/`. Nothing was signed or published for this prep.

## Verified state today

`python3 build/windows/signing/verify-xpis.py` on `dist/`:
**17 XPIs, 0 signed, 17 unsigned**, ids `<slice>@oxide.orin`,
filenames already equal ids, and `dist/` versions match slice
sources (private-tor/settings/sync/vault 0.3.0, home/identity/
library/reader/shield/spaces 0.2.0, rest 0.1.0).
`make-distribution.py` dry-run to a temp dir produces all 17 in
`distribution/extensions/<id>.xpi` + policies + prefs snippet.
`sign-amo.py` dry run: 17 slices found, AMO credentials NOT SET,
`web-ext` not installed.

Unsigned XPIs install only where `xpinstall.signatures.required=false`
— ESR and Oxide's own fork. Release Firefox refuses them; no
pref/policy changes that.

## Route decision

**Ship route (ii) now — fork distribution.** Oxide is its own
browser; slices ship inside the install tree and need no Mozilla
signature, no AMO account, no per-release signing round-trip:

```
python3 build/windows/signing/make-distribution.py --out <staging>
# <staging>/distribution/extensions/<id>.xpi  (all 17)
# <staging>/distribution/policies.json
# <staging>/oxide-signing-prefs.js
# <staging>/bundled-extensions.json
```

with `xpinstall.signatures.required=false` +
`extensions.autoDisableScopes=0` + `extensions.enabledScopes=15`
(already in `profile/user.js`; generated snippet carries the same
for branded default prefs). **Fresh-profile check owed on the real
build:** every slice actually active, not merely installed.

Honest trade-off for release notes: signature enforcement off also
lets a user sideload any unsigned XPI (standard ESR/fork trade-off).
The fix is route (iii), not AMO.

**Route (iii) later — true built-ins.** Slices compiled into
`omni.ja` as system add-ons (`browser/extensions/<slice>/` +
`moz.build`, registered as app-system, unremovable), then
`xpinstall.signatures.required` goes back to true and user
extensions require Mozilla signatures again. Needs the branded
recompile; sketch in `build/patches/extension-signing.md`. This is
the safer end state and the reason AMO is not on the critical path.

**Route (i) only if needed — AMO unlisted.** Required only if
slices are ever offered standalone or Oxide ships on stock release
Firefox. Ready the day Qasim provides keys:

```
python3 build/windows/signing/sign-amo.py            # dry run
AMO_JWT_ISSUER=… AMO_JWT_SECRET=… \
  python3 build/windows/signing/sign-amo.py --execute
python3 build/windows/signing/verify-xpis.py \
  build/windows/signing/signed --require-signed
```

- Credentials from environment only, passed to `web-ext` via env,
  never argv/printed/logged/stored. `signed/` is gitignored.
- AMO signs each `(id, version)` once: bump the manifest version
  before re-signing a changed slice; rebuild XPIs first, never
  sign stale `dist/` files.
- AMO output filenames (slug/version) must be renamed to
  `<id>.xpi`; `verify-xpis.py` enforces, `make-distribution.py
  --signed-dir` consumes the renamed set.
- Unlisted = signed, never publicly listed. Note AMO review still
  applies to unlisted submissions and slices use privileged APIs
  (native messaging, containers, proxy) — expect reviewer questions;
  another reason route (ii)/(iii) is primary.

## Blockers

- Route (ii): none for prep; needs the branded Windows build +
  fresh-profile activation check on a real machine.
- Route (iii): branded recompile (fxc/Windows route decision).
- Route (i): Qasim's AMO account + API keys, `web-ext` install.
  Do not create the account or keys without Qasim.
- Separate layer: Windows Authenticode for the installer itself
  (Store MSIX / SignPath OSS / Certum paid — researched, nothing
  bought or created). Until chosen, installers are unsigned and
  SmartScreen warns; say so plainly. See UPDATER-KEY-CEREMONY.md.
