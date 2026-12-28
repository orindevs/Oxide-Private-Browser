# Bundled extensions (distribution/extensions)

Oxide's own slices (`home@oxide.orin.xpi`, `shield@oxide.orin.xpi`,
and the other 15) go here named by extension ID; `apply-branding.sh`
/ the packaging step copies this folder to
`<install>/distribution/extensions/`. They are unsigned, which is
why `xpinstall.signatures.required=false` is set in
`profile/user.js` (ESR/fork allows this; release Firefox does not).
Route decision + verification: `../../../docs/EXTENSION-SIGNING.md`
(fork distribution now, true built-ins later, AMO only if needed).

**uBlock Origin is not bundled in Oxide Desktop** (Shield/About
copy says so; Shield uses its own EasyList/EasyPrivacy lists).
Do not add `uBlock0@raymondhill.net.xpi` here without a Qasim
decision + copy/attribution update — Android's uBlock route does
not carry over.

First-run behaviour is governed by `extensions.autoDisableScopes=0`
and `extensions.enabledScopes=15` in `profile/user.js`, so
distribution extensions start enabled instead of waiting for a
prompt the user may never see. Verify on a fresh profile that
every slice is actually active and Shield is blocking — "installed"
is not "on", and Oxide must never claim protection that is not
running.
