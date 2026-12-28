# Split view (Windows-first, platform-independent chrome code)

Implementation lives in `../../autoconfig/oxide-native.js` (`Split`
object, panel nav entry, `oxide://split`, Ctrl+Shift+\). Design +
fork patch: `../../patches/split-view.md`.

- `harness/run-split-harness.sh` — proves two live panes in the
  compiled ESR under Xvfb (21 assertions). Sandbox: prefix
  `OXIDE_HARNESS_USER=root`.
- `tests/split-updater-core.test.js` — Node tests for the pure core
  shipped in oxide-native.js (ratio clamp, versions, manifest rules).
