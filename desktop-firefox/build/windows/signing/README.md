# Extension signing

Design: `../../patches/extension-signing.md`. Preferred route for
bundled slices is the fork distribution layout; AMO unlisted signing
is ready when Qasim provides AMO keys.

- `verify-xpis.py [paths] [--require-signed] [--json]` — id/version/
  signature truth per XPI (default: `dist/`, 17 slices).
- `sign-amo.py [--execute] [--only a,b]` — AMO unlisted signing via
  web-ext; dry-run by default, credentials from env only.
- `make-distribution.py [--out DIR] [--signed-dir DIR]` — converts
  XPIs to `distribution/extensions/<id>.xpi` + policies + prefs.
