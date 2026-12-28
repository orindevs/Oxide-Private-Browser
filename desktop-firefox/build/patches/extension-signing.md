# Extension signing — the 17 Oxide slices

State today (verified 2026-12-26 by `build/windows/signing/verify-xpis.py`
on `dist/`): **17 XPIs, 0 signed, 17 unsigned**, all ids
`<slice>@oxide.orin`, filenames already match ids (required for
`distribution/extensions`). Unsigned XPIs install only where
`xpinstall.signatures.required=false` — ESR and Oxide's own fork.
Release Firefox refuses them, and no pref/policy changes that.

## Route (ii) — preferred for bundled slices: fork distribution

Oxide is its own browser, so its slices ship inside the install tree
and never need Mozilla's signature:

```
python3 build/windows/signing/make-distribution.py --out <staging>
# -> <staging>/distribution/extensions/<id>.xpi   (all 17)
# -> <staging>/distribution/policies.json
# -> <staging>/oxide-signing-prefs.js
# -> <staging>/bundled-extensions.json            (id/version/signed)
```

With `xpinstall.signatures.required=false` +
`extensions.autoDisableScopes=0` + `extensions.enabledScopes=15`
(already in `profile/user.js`; the generated prefs snippet carries the
same three for the branded build's default prefs), the slices install
into every new profile and start enabled. Verify on a fresh profile
that each slice is actually active — "installed" is not "on".

Caveat to keep honest in release notes: turning signature enforcement
off also lets a user sideload any unsigned XPI. That is the standard
ESR/fork trade-off (Floorp/Waterfox-class builds do the same); the
alternative is route (i) for everything.

## Route (i) — AMO unlisted signing (needs Qasim's AMO keys)

If Oxide ever ships on stock release Firefox, or slices are offered
standalone, sign each slice through addons.mozilla.org as an
**unlisted** (self-distribution) add-on — signed, never publicly
listed:

```
python3 build/windows/signing/sign-amo.py            # dry run, no network
AMO_JWT_ISSUER=… AMO_JWT_SECRET=… \
  python3 build/windows/signing/sign-amo.py --execute
python3 build/windows/signing/verify-xpis.py build/windows/signing/signed --require-signed
```

- Credentials come from the environment only, are passed to `web-ext`
  via its env vars (never argv, never printed/logged/stored).
- Dry run (2026-12-26): 17 slices found, credentials NOT SET,
  `web-ext` not installed — both are Qasim-side prerequisites.
- AMO signs each `(id, version)` once: bump the manifest version
  before re-signing a changed slice. As of 2026-12-27 `dist/`
  versions match sources; still rebuild XPIs before signing so a
  stale `dist/` can never be signed by accident.
- AMO returns files named by slug/version; rename to `<id>.xpi`
  before `distribution/extensions` (`verify-xpis.py` enforces this;
  `make-distribution.py --signed-dir` consumes the renamed set).

## Fork route (iii) — true built-in system add-ons (later, optional)

Deepest integration: slices compiled into `omni.ja` as built-in
add-ons, immune to profile resets and signature prefs entirely.
Sketch for the branded tree (not applied; needs the recompile):

1. Copy each slice to `browser/extensions/<slice>/` in the ESR tree
   with a `moz.build` using `FINAL_TARGET_FILES.features[...]` /
   the `XPI_NAME` machinery Mozilla's own system add-ons use
   (see `browser/extensions/formautofill/moz.build` as the template).
2. Register ids in the built-in add-on list
   (`toolkit/mozapps/extensions/internal/XPIProvider.sys.mjs`
   built-in handling / `AddonManager` system add-on set) so they
   load as `type: "extension"`, scope app-system, cannot be removed.
3. Drop `xpinstall.signatures.required=false` again — user-installed
   extensions go back to requiring Mozilla signatures, which is the
   safer end state.

Until that recompile exists, route (ii) is the shipping answer and
route (i) is ready the day Qasim provides AMO keys.
