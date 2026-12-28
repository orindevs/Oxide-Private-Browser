# Slice E audit — Private/Tor, Vault/TOTP/Bitwarden, Sync, Spaces/tab groups, Extensions, Installer/branding/UAC, About/update, Default browser, Import

Date: 2026-12-27. Scope: `~/workspace/oxide-firefox/` source + `build/`. No product edits.
Method: static wiring trace of every control/action (native chrome, extension slices, fallback pages, installer scripts) + targeted unit tests (below). No live Windows run in this slice — PC verdicts already known are folded in and marked.

Status key:
- **WORKING** — control → handler → real engine/extension API, end-to-end in source (unit-tested where noted). Not a PC pass unless stated.
- **PARTIAL** — wired but incomplete, gated, fallback-only, known-broken on PC, or a sub-path missing.
- **DEAD** — visible control with no effect, disabled with no working route, or honest "not available" placeholder.
- **UNVERIFIED** — wired in source but depends on engine/OS/external service behaviour not proven here.

Abbreviations: `N` = `build/autoconfig/oxide-native.js`, `PT` = `private-tor/`, `V` = `vault/`, `S` = `sync/`, `SP` = `spaces/`, `T` = `tabs/`, `PR` = `profiles/`, `L` = `library/`. Line numbers are source lines at audit time.

## Headline findings (read first)

1. **Vault unavailable on PC is a bridge/activation failure, not missing vault code.** The vault slice is complete (crypto, TOTP, Bitwarden, autofill: `V/background.js:165-487`), but the primary native Passwords surface reaches it only through an encrypted storage-queue bridge (`N:6925-7042` ↔ `V/background.js:536-656`). If the slice is missing/inactive or never publishes `oxideVaultBridgePub`, every native vault control collapses to "Vault unavailable" (`N:15512-15520`, popup `N:14856`). Fresh-profile slice activation is still the owed check (`build/patches/extension-signing.md`, route ii caveat). Also `dist/vault@oxide.orin.xpi` and `dist/sync@oxide.orin.xpi` are **stale vs source** (built 11:00, `background.js` differs) — a package built from `dist/` without rebuilding ships older vault/sync than the source audited here. `build/apply-branding.sh:140-157` only rebuilds XPIs if vault XPI missing or `home.js` newer, so this staleness passes silently.
2. **Installer Firefox logo / "Unknown publisher" (known PC defect): source now contains the fixes, shipped build predates or bypassed them.** Oxide icon/version stamping exists (`build/windows/pullback-0.1.0-beta/fixver.py:112-349`, `build/patch-installer.py:61-147`, `setup.ico` byte-identical to Oxide `firefox.ico`), but packaging scripts in-tree are bare `./mach build` / `./mach package` (`build-inner.sh`, `package-inner.sh`) — nothing in-tree proves `fixver.py`/`patch-installer.py` ran on the shipped exe. Unsigned ⇒ SmartScreen "Unknown publisher" is expected and honest (`build/branding/oxide/branding.nsi` CertName empty); no source fix exists short of signing/MSIX.
3. **Tor/Vault native-host installer macros are never invoked.** `OxideTorInstall`/`OxideVaultInstall` (`build/windows/tor/installer-tor.nsh:19`, `build/windows/vault-keychain/installer-vault.nsh:16`) have no `!insertmacro` caller anywhere in `build/`; `apply-branding.sh:164-171` stages only the vault fragment, Tor fragment is not even staged. Live Tor was proven on Windows (prior report), so registration happened by hand/out-of-tree — it is **not reproducible from this source**. A clean rebuild risks Tor helper + vault keychain silently absent.
4. **Import exists and is wired; "not found" is discoverability.** Full import lives in Settings → Data & Transfer (`N:734`, `N:14088-14780`) + onboarding (`build/autoconfig/oxide-onboarding.js:1096`) + Library bookmarks import (`L/library.js:560-595`). There is no main-menu Import entry. Firefox bookmarks direct-read and Safari direct-read are honestly absent (HTML file route only).
5. **Bitwarden via the primary native surface likely cannot fetch**: native "Save Bitwarden setup" never requests the optional host permission (`N:15580-15605`), while the fallback page does (`V/vault.js:238-248`). Background fetch (`V/bitwarden.js:94-146`) needs that grant. Argon2id accounts are also unsupported (`V/bitwarden.js:110`).
6. **One failing test in this slice's set**: `tests/tor-private-window.test.js` 23/24 — "mode badge: right of tab bar left of arrow, ember, Tor label, stock hidden" FAILS. All other targeted suites passed (tor-home, private-home, native-vault, vault-totp, totp-autofill, sync-oxide-server, space-group-migration, spaces-panel, extensions-popup, github-updates, default-reset-about, data-transfer, tor-core, sync-transport, vault-keychain: 32 pass / 1 fail at file level in the combined run).

---

## A. Private / Tor windows

Primary surface is native (`N` tor-home/private-home + window openers); `PT/private-tor.html` is the blocked/fallback landing and the slice background owns Tor routing. Both traced.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| A1 | New Private window (menu, Home footer, app-menu, shortcut Ctrl+Shift+N/P, Settings→Private & Tor Open) | `openPrivateWindow` → `OpenBrowserWindow({private:true})`, optional URL load after 600ms | WORKING | N:12034-12055, N:10835, N:11257, N:22465, N:20290-20304 |
| A2 | New Tor window (same entries, Alt+Shift+N) | `openTorWindow` → new window, Tor container ensured, landing in container, URL only if Tor ready else blocked landing+toast | WORKING | N:12072-12120, N:12137-12160 |
| A3 | Open link/image/page in Private (context menus) | `openUrl(...,"private")` / `openPrivateWindow(win,url)` | WORKING | N:12273, N:12305, N:12323, N:11468 |
| A4 | Open link/image/page in Tor (context menus) | `openInTor` → new Tor window or in-window fail-closed navigate | WORKING | N:12161-12180, N:12274, N:12307 |
| A5 | Open in container/Space (context submenu) | container submenu → reopen in container | WORKING | N:1380, N:12682-12740 |
| A6 | Private Home search box + Go | private engine template / URL detect → loadURI in private window | WORKING | N:20102-20160 (submit/goBtn) |
| A7 | Private Home speed dials (open) | bundled logos, `go(url)` | WORKING | N:20162-20185 |
| A8 | Private dial right-click remove; Add tile (prompt title+https URL, max 4) | `oxide.private.shortcuts` pref, re-render | WORKING | N:20178-20200 |
| A9 | Private Home Burn Private | `openBurnConfirm` (scope=private, closes private windows) | WORKING | N:20157, N:5801-5870 |
| A10 | Private Home "Open Tor window" | `openTorWindow` | WORKING | N:20160 |
| A11 | Tor Home Connect Tor / Disconnect Tor | storage command bridge → slice `helperCommand(start/stop)` → native host `oxide_tor`; progress poll 1.5s×120 | PARTIAL | N:19990-20030, N:12163-12180; PT/background.js:140-200,230-256. Works when helper registered (proven live on Windows per prior report) but installer macro unwired (Headline 3) |
| A12 | Tor Home status/progress/note paint | `oxideTorStatus` snapshot poll | WORKING | N:20040-20095; PT/background.js:201-228 |
| A13 | Tor Home New identity (disabled until verified) | command bridge → `tor:newIdentity`: helper newnym + clear Tor cookies + reload Tor tabs | WORKING | N:20115-20122; PT/background.js:329-349 |
| A14 | Tor Home Bridges button | toast "not available in this version yet" only; bridge plumbing exists in slice (`oxideTorBridges` → helper) but no UI writes it | DEAD | N:20105-20110; PT/background.js:165-180 (comment: UI not shipped) |
| A15 | Tor Home "I already run Tor" checkbox | manualOn/manualOff → container + `manualTor` state; routing via user Tor, unverified label | WORKING | N:20123-20128; PT/background.js:238-245 |
| A16 | Tor security level Standard/Safer/Safest | `applySecurityLevel` → real engine prefs + shield sync | WORKING | N:20129-20136, N:9360-9375 |
| A17 | Tor speed dials (DDG onion, Tor Project, Proton onion, Wikipedia) | `navigateTorTab` fail-closed | WORKING | N:19792-19805, N:20137-20140, N:12182-12215 |
| A18 | Address-bar / typed navigation inside Tor window | `torNavigationDecision` gate; blocked → Tor Home + toast, never clearnet | WORKING | N:12182-12215, N:705-720 |
| A19 | Tor proxy routing + request guard (container tabs) | `proxy.onRequest` SOCKS + `webRequest` cancel/redirect when Tor down | WORKING | PT/background.js:89-120, PT/tor-core.js |
| A20 | Leak guards (WebRTC disable_non_proxied_udp, prediction off) | `browser.privacy.network` set at startup, failure swallowed (fork pref fallback) | PARTIAL | PT/background.js:124-139 |
| A21 | Settings → Private & Tor: Open Private / Open Tor rows | same openers as A1/A2 | WORKING | N:20290-20310 |
| A22 | Resist fingerprinting in Private toggle | `privacy.resistFingerprinting.pbmode` boolRow | WORKING | N:20304-20308 |
| A23 | Fallback landing: primary Connect/Open Private/Open Tor | message → slice handlers | WORKING | PT/private-tor.js:180-196; PT/background.js:309-328 |
| A24 | Fallback: Disconnect, manual-Tor checkbox | `tor:disconnect`/`tor:setManual` (setManual does not ensure container — native bridge path does) | PARTIAL | PT/private-tor.js:163-179; PT/background.js:311-321 vs 238-245 |
| A25 | Fallback: secondary Burn private / New identity | `tor:burnPrivate` closes incognito windows; newIdentity as A13 | WORKING | PT/private-tor.js:197-211; PT/background.js:329-371 |
| A26 | Fallback: switch-mode (Open Private/Tor window), search submit | new window of other mode; Tor search blocked until connected; private search opens private window (falls back to same-tab navigation on error — leak into normal tab possible) | PARTIAL | PT/private-tor.js:91-113,212-242 |
| A27 | Slice toolbar button (Private/Tor) | opens Settings privacy/private-tor panel or fallback page | WORKING | PT/background.js:389-405 |
| A28 | Private/Tor mode badge in tab bar | CSS/JS badge; stock indicator hidden | PARTIAL | N:3111-3115; tests/tor-private-window.test.js mode-badge case FAILS (23/24) |
| A29 | Burn/Bookmark toolbar icons hidden in Private/Tor; downloads scoped private | CSS hide + Downloads.PRIVATE selection | WORKING | N:3097-3110, N:6382-6450 |
| A30 | Tor helper process start/stop/newnym/health (native host) | python host, bootstrap streaming, fail-closed on disconnect | UNVERIFIED | PT/native-host/oxide-tor-host.py; PT/background.js:140-164. Unit-tested with fake Tor (PT/tests/), live-proven once on Windows, not reproducible from installer source (Headline 3) |

## B. Vault / TOTP / Bitwarden

Primary surface: native Passwords (`vaultSection` + secure popup) over encrypted bridge to slice. Fallback: `V/vault.html`. Content script: autofill pill.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| B1 | Provider tabs Oxide / Bitwarden / External (native) | pref `oxide.vault.provider` instant switch + background `vault:setUi` sync (errors swallowed) | PARTIAL | N:15463-15495. Tab switches even if slice dead; slice provider may stay stale |
| B2 | Native vault status load / "Vault unavailable" + Try again | `vault:status` via bridge, 8s deadline, retry redraws | PARTIAL | N:15525-15545, N:6970-7042. Known PC defect: this is the failure the user sees |
| B3 | Open Vault (secure popup) | `openVaultPopup`, blur/lock on focus loss, Esc, click-outside | PARTIAL | N:15610-15630, N:14780-14860. Blocked by same bridge failure as B2 |
| B4 | Create vault (master + confirm) / Unlock | `vault:create`/`vault:unlock` → AES-GCM seal/unseal in slice | WORKING | N:14890-14935; V/background.js:171-187; V/vault-core.js. Unit-tested (vault-keychain.test.js, native-vault) |
| B5 | Lock vault (popup + fallback) | `vault:lock`, key/items dropped, raw key zeroed | WORKING | N:14945-14955; V/background.js:66-70,197 |
| B6 | Pending save prompt Save login / Not now (popup + fallback) | `vault:confirmSave`/`dismissSave`, 5-min expiry | WORKING | N:14860-14890; V/background.js:342-353 |
| B7 | Search logins (popup + fallback) | client filter over `vault:list` | WORKING | N:14955-14970; V/vault.js:83-95,138 |
| B8 | Add login (title/url/user/password/notes/TOTP secret) | `vault:add`, TOTP parsed+sealed, secret never reshown | WORKING | N:14970-15000; V/background.js:216-221,237-245 |
| B9 | Edit login (blank password keeps old) / Cancel edit | `vault:update` | WORKING | N:15045-15065; V/background.js:222-229 |
| B10 | Delete login (two-tap arm) | `vault:delete` | WORKING | N:15060-15075; V/background.js:278-282 |
| B11 | Show password (15s auto-hide) | `vault:reveal` | WORKING | N:15015-15035; V/background.js:210-215 |
| B12 | Copy password (clipboard clear 30s) | reveal + copyText + scheduled clear | WORKING | N:15035-15045 |
| B13 | TOTP code display + Copy code (countdown) | `vault:totpCode`, code only, never secret | WORKING | N:15075-15105; V/background.js:230-236. Tests: vault-totp 15/15 |
| B14 | Remove two-factor code | `vault:removeTotp` | WORKING | N:15105-15120; V/background.js:246-254 |
| B15 | Set/replace TOTP on existing login | via edit form `totpInput` → `vault:setTotp` path in update | WORKING | N:14985-14995; V/background.js:237-245 |
| B16 | Change master password | `vault:changePassword` re-seal, data key kept | WORKING | N:15135-15155; V/background.js:198-206 |
| B17 | Auto-lock select (Never/5/15/30/60) | `vault:setUi autoLockMinutes`; 30s idle tick locks | WORKING | N:15155-15165; V/background.js:90-99 |
| B18 | Export backup (encrypted record) | `vault:export` → file download (fallback page); native popup has no export button | PARTIAL | V/vault.js:171-181; V/background.js:289-295. Native-only user cannot export from Passwords popup (Data & Transfer vault export exists, §H) |
| B19 | Import backup… (encrypted record + password) | `vault:importRecord` | WORKING | V/vault.js:182-210; V/background.js:296-309 |
| B20 | Import CSV… (Chrome/Bitwarden) | `vault:importCsv` parse+merge | WORKING | V/vault.js:186-200; V/background.js:310-321 |
| B21 | Generate password (popup/settings/content) + Copy | `vault:generate`/`content:generate` | WORKING | N:7125-7150; V/background.js:283-288; V/content.js:257-264 |
| B22 | Save passwords mode Ask/Always/Never | `vault:setUi saveMode`, honoured in saveCandidate | WORKING | N:7095-7110; V/background.js:450-487 |
| B23 | Auto sign-in toggle (single match, never Private/Tor, never submit) | `autoSignin` → content matches flag | WORKING | N:7110-7120; V/background.js:389-402; V/content.js:295-300 |
| B24 | Never-save sites list add/remove | `neverSites` setUi, host-normalised, honoured on save | WORKING | N:7150-7190; V/background.js:41-48,457-458 |
| B25 | Bitwarden presets Bitwarden.com/.eu/Self-hosted (native) | fills server input only | WORKING | N:15565-15580 |
| B26 | Save Bitwarden setup (native) + server check | setUi + `vault:bitwardenCheck` fetch; **no host-permission request** | PARTIAL | N:15580-15605; V/bitwarden.js:189-213. See Headline 5 |
| B27 | Check server (fallback page) | requests optional origins permission, then check | WORKING | V/vault.js:238-259; V/manifest.json optional_permissions https://*/* |
| B28 | Bitwarden server/email inputs (fallback, change-persist) | setUi with validation (https, email shape) | WORKING | V/vault.js:224-226; V/background.js:25-55 |
| B29 | External manager: Open Extensions button | `openPanel(win,"extensions")` | WORKING | N:15545-15565 |
| B30 | Autofill pill on password pages (show/hide panel) | content script, shadow DOM | WORKING | V/content.js:104-118,270-300 |
| B31 | Fill login item tap (origin-matched) | `content:fill`, background re-checks origin | WORKING | V/content.js:172-179; V/background.js:403-411 |
| B32 | Unlock from autofill panel (password + TOTP variants) | `content:unlock` → matches refresh | WORKING | V/content.js:200-216; V/background.js:443-449 |
| B33 | Bitwarden Fetch & fill (+2FA code prompt, choose-login list, TOTP code fill) | `vault:bitwardenFetch` → prelogin/token/sync/decrypt, secret→code in background | PARTIAL | V/content.js:217-256; V/background.js:362-388; V/bitwarden.js:94-188. PBKDF2 only, Argon2id refused (bitwarden.js:110); permission gap B26 |
| B34 | TOTP autofill item tap + countdown (OTP fields, single/split boxes) | `content:totpMatches`/`totpFill`, private/Tor refused | WORKING | V/content.js:148-199; V/background.js:412-442. Tests totp-autofill 23/23 |
| B35 | Save-on-submit candidate detection | submit listener → `content:saveCandidate` → pending/always/never + notification | WORKING | V/content.js:309-318; V/background.js:450-487 |
| B36 | Save notification click → Passwords panel | notifications.onClicked | WORKING | V/background.js:134-140,159-164 |
| B37 | Vault toolbar button | Settings passwords/vault or fallback page | WORKING | V/background.js:115-133 |
| B38 | Windows Hello / fingerprint unlock | deliberately removed: status always unavailable, legacy DPAPI blob deleted, helper never probed | DEAD | V/background.js:71-89,188-196. By design (master-only, Qasim 2026-12-26); keychain host code still shipped but unused |
| B39 | Safety check vault row | `vault:safetyCheck` via bridge | PARTIAL | V/background.js:322-340; N:20700-20740. Same bridge dependency as B2 |
| B40 | TOTP sync export/import (encrypted exception) | `vault:exportTotpForSync`/`importTotpSync` via sync flow | WORKING | V/background.js:255-277; N:7288, totpForSync |


## C. Sync pairing

Primary surface native Sync (`N:16360-17010`); slice background is engine; `S/sync.html` is a retired pointer page. Bridge dependency as Vault (B2) applies to every `syncSend`.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| C1 | Sync with Oxide server row (Coming soon, aria-disabled) | no handler, disabled by design | DEAD | N:16370-16385. Honest placeholder per Qasim direction |
| C2 | Choice rows Same Wi-Fi / Home server / Manual code | scroll/focus section; Wi-Fi also enables sync pref | WORKING | N:16385-16430, N:13792-13810 |
| C3 | Sync on this device toggle | pref + `sync:setEnabled` (off resets pairing) | WORKING | N:16450-16465; S/background.js:427-432 |
| C4 | Device name input (input+change save) | `sync:setSettings deviceName` | WORKING | N:16465-16480; S/background.js:35-51 |
| C5 | Start pairing — show my code | ensure-enabled + WebRTC host-candidate unhide → `sync:pairCreate` offer code | PARTIAL | N:16520-16575; S/background.js:342-356. Depends on bridge + LAN WebRTC; phone pairing explicitly not yet (N:16478-16482) |
| C6 | Join with a code — make my answer | `sync:pairJoin` answer code | PARTIAL | N:16575-16590; S/background.js:367-386 |
| C7 | Accept answer code | `sync:pairAcceptAnswer` | PARTIAL | N:16590-16600; S/background.js:357-366 |
| C8 | Copy my code | clipboard copy of offer/answer | WORKING | N:16600-16610 |
| C9 | Show QR code / Next QR part | chunked QR render of pairing code | WORKING | N:16610-16645 |
| C10 | Scan QR with camera | explicitly not available, paste instead | DEAD | N:16635-16645 |
| C11 | SAS Code matches / Doesn't match (disabled until SAS) | `sync:pairConfirmSas`, payload gated on both confirm | WORKING | N:16645-16660, N:16930-16940; S/sync-transport.js:94-118 |
| C12 | Sync now (disabled until SAS confirmed) | push native data + `sync:pairSync` both-ways encrypted | PARTIAL | N:16660-16675; S/background.js:594-603. Bridge+WebRTC dependent |
| C13 | Disconnect pairing | restore WebRTC prefs + `sync:pairClose` | WORKING | N:16670-16680; S/background.js:619 |
| C14 | Open received tabs toggle | pref honoured on apply | WORKING | N:16680-16690; S/background.js:196-202,234-242 |
| C15 | What-syncs toggles (bookmarks/tabs/settings/shortcuts/reading list/send-to-device/shield exceptions/history/TOTP) | pref + `sync:setSettings` per type, defaults history/TOTP/shield-exc off | WORKING | N:16690-16705; S/background.js:10-20,66-145 |
| C16 | Synced devices list + Forget (unpair) per peer | `sync:unpair` removes peer record (does not revoke already-synced data) | WORKING | N:16900-16915; S/background.js:635-639 |
| C17 | Leave sync (two-tap arm) | `sync:leave` disconnect+wipe peers+disable; bridge keys reset | WORKING | N:16705-16730; S/background.js:620-634 |
| C18 | NAS server address input (persisted), token + sync password (not saved) | pref for URL only | WORKING | N:16745-16775 |
| C19 | Test server (NAS) | `GET /health` with optional Bearer | UNVERIFIED | N:16775-16785. Needs user-run server; no server in this repo slice |
| C20 | Send encrypted sync to server | `sync:manualExport` → `PUT /oxide-sync/blob` | UNVERIFIED | N:16785-16795; S/background.js:604-610 |
| C21 | Get encrypted sync from server | `GET blob` → `sync:manualImport` + apply native/TOTP claims | UNVERIFIED | N:16795-16810; S/background.js:611-618 |
| C22 | Create sync code (manual, passphrase 8+) | `sync:manualExport` encrypted code | WORKING | N:16820-16835; S/sync-core.js:418-421 |
| C23 | Import sync code | `sync:manualImport` apply+record peer | WORKING | N:16835-16850; S/background.js:611-618 |
| C24 | Export sync file… / Import sync file… | native file picker + `sync:export`/`sync:import` | WORKING | N:16850-16900; S/background.js:453-475 |
| C25 | Pairing status / peer label refresh (poll) | `sync:status` → label pref cache for menu | WORKING | N:16950-17000; S/background.js:424-426 |
| C26 | Send to device (context menu item) | queue in native data, delivered at next sync, opens background tab | PARTIAL | N:1361,1390,7220; S/background.js:234-242. Only fires when a sync actually happens |
| C27 | Sync toolbar button | Settings sync panel / pointer page | WORKING | S/background.js:657-675 |
| C28 | Retired sync.html page | pointer text only, no controls | DEAD | S/sync.html:1-9, S/sync.js:1-3. Intentional single-surface |
| C29 | Collect exclusions (Private/Tor tabs, passwords) | container/incognito filter in collect | WORKING | S/background.js:95-115 |
| C30 | Apply payload (bookmarks merge, history, tabs, settings, native claim, TOTP claim) | dedupe plans + pending-native storage claim | WORKING | S/background.js:146-260,438-447; N:7235-7300 |

## D. Tab groups / Spaces (+ Profiles/containers, sleeping tabs)

Primary: native Tabs & Spaces (`N:19019-19475`) + Spaces sidebar panel (`SP/panel.js`). Fallbacks: `SP/spaces.html`, `T/tabs.html`, `PR/profiles.html`.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| D1 | Vertical tabs toggle; Bookmarks bar toggle; Restore-on-startup toggle (Tabs & Spaces) | TabUX pref appliers | WORKING | N:19040-19060 |
| D2 | Group rename input (change) | `group.label = normalizeGroupName` | WORKING | N:19070-19080 |
| D3 | Group colour swatches | `group.color = cname` | WORKING | N:19080-19095 |
| D4 | Group Collapse/Expand | `group.collapsed` toggle | WORKING | N:19095-19105 |
| D5 | Ungroup (keep tabs) | `TabUX.ungroup` → `gBrowser.ungroupTab` per tab | WORKING | N:19100-19105, N:8984-8995 |
| D6 | Create group: name + colour + Group ticked tabs | `TabUX.createGroup` → `addTabGroup`, pinned refused with message | WORKING | N:19110-19160, N:8946-8985 |
| D7 | Tick tab for grouping (checkbox), row click switch, cross close | ticked set; selectedTab; removeTab | WORKING | N:19160-19210 |
| D8 | Recently closed tab Reopen / window Reopen | SessionStore lists, real reopen | WORKING | N:19210-19255 |
| D9 | Split Open/Close, pick right-side tab, Tile windows fallback, restore-on-startup | Split.toggle / tileFallback | WORKING | N:19255-19310 |
| D10 | Space row Open (switch to Space window) | `openSpaceWindow` gather tabs into Space window | WORKING | N:19335-19370, N:11702-11860 |
| D11 | Space rename input | `CIS.update(userContextId,…)` | WORKING | N:19385-19400 |
| D12 | Space recolour swatches | `CIS.update` colour | WORKING | N:19400-19415 |
| D13 | Delete space (two-tap, warns tabs close) | close Space tabs + `CIS.remove` | WORKING | N:19415-19440 |
| D14 | Create space name+colour+Create | `CIS.create(name,color,"circle")` | WORKING | N:19440-19475 |
| D15 | Spaces panel: Space card click / Enter (switch window, migrate tabs+regroup) | panel `switchTo` → windows.create/move/group restore | WORKING | SP/panel.js:131-266,307-320. Test space-group-migration passes |
| D16 | Panel new-tab (+) per Space; header New tab in current | `newTabIn` | WORKING | SP/panel.js:96-110,264,311 |
| D17 | Panel desktop-shortcut button per Space | storage action → native creates shortcut+icon, result via storage | UNVERIFIED | SP/panel.js:267-300; N:12030-12135. Windows shortcut creation not proven in this slice |
| D18 | Panel New Space form: name, colour swatches, Cancel, Create (Tor name reserved) | `contextualIdentities.create` + open window | WORKING | SP/panel.js:330-373 |
| D19 | Panel Manage Spaces; Close panel | opens spaces.html; sidebarAction.close/window.close | WORKING | SP/panel.js:302-328 |
| D20 | Fallback Spaces page: Space list select (view only, does not switch window) | local state re-render | PARTIAL | SP/spaces.js:192-200 |
| D21 | Fallback: filter, New tab in Space, New Space (prompt, orange/circle) | tabs.create cookieStoreId; identities.create | WORKING | SP/spaces.js:219-245 |
| D22 | Fallback: New group (auto-groups first 3 ungrouped inactive tabs, no picker) | `tabs.group` + title | PARTIAL | SP/spaces.js:246-256 |
| D23 | Fallback: group collapse, Sleep group, Ungroup | tabGroups.update; discard; tabs.ungroup | WORKING | SP/spaces.js:192-218 |
| D24 | Fallback: tab Sleep/Wake/Close; Sleep inactive; Wake all | discard/update+reload/remove | WORKING | SP/spaces.js:92-110,220-232 |
| D25 | Fallback Spaces sleep-after select + keep-pinned/audio toggles | `disabled` in HTML; click handlers exist but disabled buttons never fire; values only synced from native Performance | DEAD | SP/spaces.html:65,75,79; SP/spaces.js:287-293. By-design read-only, but presented as toggles |
| D26 | Auto-sleep engine (background alarm 1min + native discard) | spaces alarm reads synced prefs; native `discardBrowser` | WORKING | SP/background.js:6-24; N:8479-8530. Dead duplicate timer left in SP/spaces.js:297-307 (comma expression, never runs — harmless, misleading) |
| D27 | Tabs page: nav Groups/Sleeping, filter | panel switch + filter | WORKING | T/tabs.js:249-265 |
| D28 | Tabs page: select checkboxes + New group from selected (disabled until selection/engine support) | `tabs.group` + title/colour; honest hint if tabGroups absent | PARTIAL | T/tabs.js:38,104,134,171-230 |
| D29 | Tabs page group rename/colour/collapse/sleep/ungroup | tabGroups.update / discard / ungroup | WORKING | T/tabs.js:110-125,193-215 |
| D30 | Tabs page tab sleep/wake/close; Sleep inactive; Wake all | discard/reload/remove | WORKING | T/tabs.js:167-248 |
| D31 | Tabs page sleep-after/keep-pinned/keep-audible | `disabled` in HTML (Set in Settings>Performance); change handlers unreachable | DEAD | T/tabs.html:46,54,56; T/tabs.js:149-163 |
| D32 | Profiles: New Personal tab / New Work tab; container Open/Delete | container tab create; identities.remove | WORKING | PR/profiles.js:72-102 |
| D33 | Profiles: create container name/colour/icon | identities.create | WORKING | PR/profiles.js:103-123 |
| D34 | Profiles: assign site→container + Assign, auto-open toggle, remove assignment | storage + background tabs.onUpdated redirect-reopen | WORKING | PR/profiles.js:124-160; PR/background.js:10-35 |
| D35 | Profiles split arranger: left/right select, swap, layout seg, ratio, Arrange, Bring back | two real windows sized/positioned (not in-window split) | PARTIAL | PR/profiles.js:187-253. Superseded by native split (D9); fallback only |
| D36 | Move tab to Space/container (tab context submenu) | reopen in container, close old | WORKING | N:1492, N:12731-12760 |
| D37 | Add tab to group (tab context submenu, existing/new) | `group.addTabs` / createGroup | WORKING | N:1488, N:12695-12730 |

## E. Extensions install / manage

Native Extensions surface (`N:19478-19845`) + toolbar extensions sheet (`N:6685-6900`). Oxide slices hidden from both lists.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| E1 | Install-extension-from-file developer toggle | pref gates Install button + Reload visibility, re-render | WORKING | N:19490-19500 |
| E2 | Install extension… (file picker .xpi) | `AddonManager.getInstallForFile` + install listener, status/errors | PARTIAL | N:19520-19575. Unsigned files accepted only because signature enforcement is off (packaging/oxide-signing-prefs.js); no permission-confirm prompt of Oxide's own before install |
| E3 | Cancel install (during install) | `install.cancel()` | WORKING | N:19540-19550 |
| E4 | Get extensions (store) | opens addons.mozilla.org in tab; honest no-Oxide-store note | WORKING | N:19500-19520 |
| E5 | Your extensions cards (icon/name/version/on-off) | `getAddonsByTypes(["extension"])`, slices partitioned out | WORKING | N:19575-19630, N:1205-1230 |
| E6 | Card enable/disable toggle | `a.enable()/a.disable()` + re-render | WORKING | N:19800-19820 |
| E7 | Manage → details page; Back | in-surface details, deep-link openManageId retry | WORKING | N:19685-19800, N:19820-19845 |
| E8 | Details Enabled toggle | enable/disable (no re-render; toggleRow repaint) | WORKING | N:19725-19735 |
| E9 | Allow in Private windows toggle | `a.privateBrowsingAllowed = v` | UNVERIFIED | N:19735-19745. Engine property write, not PC-proven here |
| E10 | Optional permission toggles (per permission) | `ExtensionPermissions.add/remove` exact grant | WORKING | N:19745-19785 |
| E11 | Optional site-access / file-access toggles | same, per origin pattern | WORKING | N:19780-19795 |
| E12 | Extension options button (if optionsURL) | addTrustedTab optionsURL | WORKING | N:19645-19660 |
| E13 | Homepage button (if https homepageURL) | addTrustedTab | WORKING | N:19660-19670 |
| E14 | Remove extension (two-tap arm) | `a.uninstall()` + re-render | WORKING | N:19670-19685 |
| E15 | Reload extension (temporarily installed only) | `a.reload()` | WORKING | N:19795-19805 |
| E16 | Permissions list ("What it can access") | userPermissions labels, read-only | WORKING | N:19630-19645, N:1242-1260 |
| E17 | Toolbar sheet: open extension (options or Manage), pin/unpin, more menu (manage/on-off/remove), gear | CustomizableUI widget area; AddonManager ops | WORKING | N:6685-6900 |
| E18 | Bundled slices hidden from unified extensions panel + lists | CSS + partitionExtensions | WORKING | N:3120-3123 |
| E19 | Extension update check / auto-update control | no Oxide UI; `extensions.update.enabled=true` pref only | PARTIAL | build/branding/oxide/pref/firefox-branding.js (extensions.update.enabled). Engine may update AMO extensions silently; user has no per-extension update control |
| E20 | Blocklisted/disabled-by-engine state display | card shows On/Off only; no appDisabled/blocklist reason surfaced | PARTIAL | N:19615-19630 |


## F. Installer / branding / UAC

No installer UI code in-tree beyond patch scripts + branding assets; stock NSIS wizard is upstream. Audited: patch scripts, branding overlay, packaging scripts, native-host fragments.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| F1 | SFX outer exe icon (Firefox logo defect) | `fixver.py` replaces RT_ICON frames with Oxide ico, verifies byte-match, fails loudly | PARTIAL | build/windows/pullback-0.1.0-beta/fixver.py:112-349. In source; shipped exe showed Firefox logo ⇒ not run/not effective on that build; packaging scripts don't call it |
| F2 | SFX title "Oxide Browser Setup" (app.tag) | patch-installer rewrites Title; fixver verifies | PARTIAL | build/patch-installer.py:49-59; fixver.py:22-24,330-349 |
| F3 | Version resources Company/Product/OriginalFilename (Orin Developers) | NSIS VIAddVersionKey rewrite + fixver stamp | PARTIAL | build/patch-installer.py:100-112; fixver.py:190-270. Version info ≠ signature |
| F4 | Publisher / SmartScreen "Unknown publisher" | unsigned, CertName empty by design | DEAD | build/branding/oxide/branding.nsi (CertNameDownload ""); build/windows/updater/verify-installer.ps1:1-41. No cert/MSIX in source — honest, unresolved |
| F5 | NSIS wizard icon (MUI_ICON/MUI_UNICON) | rewritten to branding `firefox.ico` (= Oxide icon, setup.ico identical md5) | WORKING | build/patch-installer.py:113-119; md5 build/branding/oxide/firefox.ico == setup.ico |
| F6 | Wizard artwork wizHeader/wizWatermark (Oxide on obsidian) | assets present 150×57 / 164×314 24-bit BMP; overlay replaces unofficial seed | UNVERIFIED | build/branding/oxide/wizHeader.bmp, wizWatermark.bmp; branding.nsi colour defines. Not seen in a built wizard here |
| F7 | Wizard colours obsidian/white/ember progress | branding.nsi COMMON_* defines | UNVERIFIED | build/branding/oxide/branding.nsi |
| F8 | No UAC: NONADMIN_ELEVATE removed, RequestExecutionLevel user, UAC::RunElevated/runas stripped | regex patch, idempotent | PARTIAL | build/patch-installer.py:61-80. Regex-only: elevation paths not matching patterns survive; no built-installer proof in-tree |
| F9 | Per-user install dir %LOCALAPPDATA%\Programs\Oxide | PROGRAMFILES path rewrite | PARTIAL | build/patch-installer.py:81-88. Only known Brand/Firefox path shapes rewritten |
| F10 | Registry HKCU writes/deletes, HKLM reads kept; INSTDIR_REG_KEY HKCU; SetShellVarContext current | regex patch | PARTIAL | build/patch-installer.py:82-99 |
| F11 | Brand strings Oxide/Oxide Browser/Orin Developers (ftl/dtd/properties, confvars vendor/app-id/basename, MAR channel) | overlay + apply-branding patches, fail-loud greps | WORKING | build/branding/oxide/locales/en-US/brand.*; build/apply-branding.sh:95-135 |
| F12 | About logo/wordmark, app icons (default16-512, document, private_browsing, newwindow) | assets in branding overlay | UNVERIFIED | build/branding/oxide/*.png,*.ico, content/about-logo.*. Visual check owed on built package |
| F13 | Distribution staging: policies.json + 17 XPIs + signing prefs, count verified | apply-branding copies + count check | PARTIAL | build/apply-branding.sh:137-162. Count checked, freshness not (Headline 1 stale dist) |
| F14 | Tor bundle + native host install/registration (HKCU) | NSIS macro exists, **never invoked, not staged** | DEAD | build/windows/tor/installer-tor.nsh:19-49; no caller in build/ (grep). Headline 3 |
| F15 | Vault keychain host install/registration (HKCU) | staged by apply-branding, macro **never invoked**; host unused anyway (B38) | DEAD | build/apply-branding.sh:164-171; build/windows/vault-keychain/installer-vault.nsh:16-42 |
| F16 | Uninstall (Tor kill+reg delete, vault reg delete) | macros exist, same unwired state; stock uninstaller patched HKCU | PARTIAL | installer-tor.nsh:42-49; installer-vault.nsh:40-42; patch-installer candidates include uninstaller.nsi |
| F17 | Default-browser / protocol registration at install | no Oxide installer code; relies on stock NSIS + ShellService at runtime (§G) | UNVERIFIED | absence in build/patch-installer.py + branding.nsi |
| F18 | Stub/downloader URLs, help/about links | GitHub releases/issues URLs in branding.nsi | WORKING | build/branding/oxide/branding.nsi URL* defines |
| F19 | Packaging pipeline reproducibility (build→package→fixver→verify) | in-tree scripts are bare mach build/package; fixver/patch steps manual | PARTIAL | build/windows/pullback-0.1.0-beta/build-inner.sh, package-inner.sh, README.md |

## G. About / update / default browser

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| G1 | About identity (logo, name, version pill 0.1.0 Beta) | baked prefs oxide.desktop.version/Label, engine fallback | WORKING | N:18659-18685, N:9145-9155; branding prefs |
| G2 | Set as Default (About) | ShellService.setDefaultBrowser(true,false), re-check, toast incl. Windows-settings fallback message | UNVERIFIED | N:18680-18705, N:20335-20365. Windows often refuses programmatic default; fallback is words only, no deep-link to Settings |
| G3 | Default browser row (Settings General/System) + check-on-startup toggle | same ShellService; `browser.shell.checkDefaultBrowser` | UNVERIFIED | N:18365-18410 |
| G4 | Already-default state (button disabled, label) | isDefaultBrowser() | WORKING | N:18683-18690, N:18378-18382 |
| G5 | Check for updates automatically toggle (About + System, synced pref) | `oxide.update.enabled`, launch+hourly check, 1h throttle | WORKING | N:18730-18745, N:18237-18242, N:9186-9192 |
| G6 | Update channel Beta/Stable select (System) | `oxide.update.channel`, prerelease gating in pickRelease | WORKING | N:18229-18237, N:65-88 |
| G7 | Check for updates (manual) | GitHub releases API, desktop-vX.Y.Z pick, status paint | WORKING | N:18745-18810, N:9186-9210. Test github-updates passes |
| G8 | Get update (unsigned/no-manifest route) | opens GitHub release page | WORKING | N:18760-18770, N:18815-18830 |
| G9 | Download update in-app (signed manifest route) | Ed25519 manifest verify → asset SHA-256+size verify → save to Downloads | UNVERIFIED | N:9210-9290. No signed release exists yet to prove against; key baked in branding prefs |
| G10 | Run installer (after verified download) | nsIProcess launch on Windows, else leave in Downloads | UNVERIFIED | N:18785-18800, N:9290-9305. SmartScreen still applies (F4) |
| G11 | Known-update banner on About open | cached oxide.update.available vs current | WORKING | N:18810-18830 |
| G12 | Protection summary row (tracking/adblock state) | live pref read | WORKING | N:18830-18855 |
| G13 | Privacy Policy expand | static text incl. update-check disclosure | WORKING | N:18855-18875 |
| G14 | Licenses expand | static text (MITNC + engine licences) | WORKING | N:18875-18905 |
| G15 | Filter lists row / Check for filter updates (About actions card) | shield slice storage state + update trigger | PARTIAL | N:18835-18860; shield bridge dependency |
| G16 | Reset settings (adjacent, System) | clears user setting prefs only, keep-list incl. version/update key | WORKING | N:18260-18305, N:20365-20400. Test default-reset-about passes |

## H. Import (browsers, bookmarks file, .oxide transfer, Library)

Primary: Settings → Data & Transfer. Known defect "import not found" = no menu entry; category exists in sidebar + universal search.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| H1 | Discoverability: sidebar Data & Transfer + settings search entries | category + search index rows | PARTIAL | N:734, N:815, N:851-857. No main-menu/bookmarks-menu Import entry |
| H2 | .oxide export toggles Bookmarks/History(off)/Tabs/Settings/Vault-encrypted(off) | selection state, preview invalidation | WORKING | N:14140-14165 |
| H3 | Preview export | `sync:transferPreviewExport` counts | WORKING | N:14165-14180; S/background.js:482-488 |
| H4 | Download .oxide file (passphrase ×2, 8+, preview required) | `sync:transferExport` of previewed snapshot + file picker write | WORKING | N:14180-14220; S/background.js:489-505 |
| H5 | Restore: choose file / drag-drop .oxide | file picker + drop, read text | WORKING | N:14220-14280 |
| H6 | Preview import (passphrase) | `sync:transferPreviewImport` dedupe-aware counts | WORKING | N:14245-14265; S/background.js:506-521 |
| H7 | Restore toggles + Restore confirm (vault master if vault on) | `sync:transferImport` snapshot-first + vault record replace | WORKING | N:14280-14340; S/background.js:522-563 |
| H8 | Undo last restore (file password, optional vault master) | `sync:transferRollback` removes added/closes tabs/restores settings+vault | WORKING | N:14340-14385; S/background.js:570-579 |
| H9 | Discard snapshot; snapshot status line | `sync:transferDiscardSnapshot`/`SnapshotStatus` | WORKING | N:14375-14400; S/background.js:564-582 |
| H10 | Browser import toggles Bookmarks/History(off)/Settings(off) | selection, Safari/Firefox honest labels | WORKING | N:14455-14495 |
| H11 | Preview browsers (detect Chrome/Edge/Brave/Opera/Vivaldi/Firefox/Safari, all profiles) | profile candidate scan (LocalAppData/Roaming, registry App Paths), parse Bookmarks/Preferences/prefs.js | UNVERIFIED | N:13830-13985, N:14495-14585. Parser unit-tested; real Windows profile scan not proven here |
| H12 | Import found browsers (confirm) | bookmarks merge dedupe, history insert, homepage/bookmarks-bar settings apply | UNVERIFIED | N:14585-14645, N:13985-14020. Search-engine setting preview-only, not applied (N:14575-14585) |
| H13 | Firefox direct bookmarks import | explicitly not read; HTML file route only (history/settings direct) | DEAD | N:14435-14455, N:14545-14560 |
| H14 | Safari direct import | nothing read; HTML file route only | DEAD | N:14440-14460, N:14540-14550 |
| H15 | Passwords/cookies/extensions import from other browsers | not offered anywhere | DEAD | absence in N:14403-14645 (bookmarks/history/settings only) |
| H16 | Bookmarks HTML file: choose/drop, preview, Import | Netscape parser + dedupe merge into folder | WORKING | N:14645-14745; L/import-parse.js |
| H17 | Onboarding import choice (browser/html/skip) → finish imports or routes to Data & Transfer | choice mapping + direct Chromium import on finish | PARTIAL | N:1032-1100, N:16110-16235; oxide-onboarding.js:1096 |
| H18 | Library Import bookmarks (file) | file input → parse (HTML/Chrome JSON) → store merge | WORKING | L/library.js:560-595; L/import-parse.js:1-94 |
| H19 | Library Export bookmarks | JSON blob download | WORKING | L/library.js:457-467 |
| H20 | Vault CSV/backup import (cross-ref B19/B20) | slice handlers | WORKING | V/vault.js:182-210 |

---

## Counts

| Area | Rows | WORKING | PARTIAL | DEAD | UNVERIFIED |
|---|---:|---:|---:|---:|---:|
| A Private/Tor | 30 | 23 | 5 | 1 | 1 |
| B Vault/TOTP/Bitwarden | 40 | 32 | 7 | 1 | 0 |
| C Sync | 30 | 19 | 5 | 3 | 3 |
| D Spaces/groups | 37 | 30 | 4 | 2 | 1 |
| E Extensions | 20 | 16 | 3 | 0 | 1 |
| F Installer/branding/UAC | 19 | 3 | 9 | 3 | 4 |
| G About/update/default | 16 | 11 | 1 | 0 | 4 |
| H Import | 20 | 13 | 2 | 3 | 2 |
| **Total** | **212** | **147** | **36** | **13** | **16** |

Counts verified programmatically against the tables above (212 rows, numbering contiguous per area).

## DEAD list (all 13)

1. A14 Tor Bridges button — toast only, no UI writes bridge lines.
2. B38 Windows Hello/fingerprint vault unlock — removed by design, host still shipped.
3. C1 Sync with Oxide server — Coming-soon placeholder by design.
4. C10 QR camera scanning — paste-only.
5. C28 Retired sync.html — pointer only by design.
6. D25 Spaces fallback sleep toggles/select — disabled, handlers unreachable.
7. D31 Tabs fallback sleep settings — disabled, handlers unreachable.
8. F4 Code signing / publisher identity — unsigned, SmartScreen Unknown publisher.
9. F14 Tor native-host installer registration — macro never invoked/staged.
10. F15 Vault keychain installer registration — staged, macro never invoked.
11. H13 Firefox direct bookmarks import — HTML route only.
12. H14 Safari direct import — HTML route only.
13. H15 Password/cookie/extension import from other browsers — not offered.

## Top PARTIAL risks (fix order suggestion)

1. B2/B3/C5/C12 bridge dependency + stale `dist/` XPIs (Headline 1) — rebuild XPIs in packaging, fail on stale, prove fresh-profile slice activation.
2. F1/F8/F14 installer reproducibility (Headline 2/3) — wire patch-installer + fixver + Tor macro into one packaging script with verification gate.
3. B26 Bitwarden host-permission request in native surface.
4. H1 Import menu entry (main menu / bookmarks) for discoverability.
5. A28 mode-badge failing test; A26 private-search same-tab fallback; D25/D31 disabled toggles presented as controls.

## Verification performed

- Static trace of all surfaces above (native, slices, fallbacks, installer scripts); grep for macro callers, disabled attributes, permission requests.
- `node --test` targeted set (16 files): 32 pass, 1 fail (`tests/tor-private-window.test.js` mode badge, 23/24 in-file).
- `dist/*.xpi` content-hash vs slice source: vault + sync stale, private-tor/spaces/tabs/profiles/library current.
- Icon md5: `firefox.ico` == `setup.ico` (Oxide icon in both slots).
- Not done: live Windows install/run, real Bitwarden server, real NAS server, signed update release, fresh-profile activation — rows depending on these are UNVERIFIED/PARTIAL above.
