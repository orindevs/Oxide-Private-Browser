# Oxide Desktop — Encryption-at-Rest Audit (DRAFT)

Audit only, 2026-12-26. Scope: `~/workspace/oxide-firefox/` source (17 extension
slices + AutoConfig native layer + `profile/user.js`), excluding `dist/`,
`.linux-test/` and `tests/`. Method: grep of every
`storage.local.set` / `localStorage.setItem` write, every `oxide.*` pref, and
every WebCrypto call. No code was changed for this audit.

## Headline (honest)

**Only the Vault record is encrypted at rest.** Sync payloads are encrypted
only when exported / sent (never while sitting on disk — there is no
persistent sync queue). Everything else — Places history/bookmarks, session
restore, downloads list, reading list, Spaces/container assignments, Shield
exceptions, site settings, Home shortcuts, Identity settings, all other
extension `storage.local`, all `oxide.*` prefs, cookies and site data — is
**plaintext in the Firefox profile**, protected only by OS file permissions
(and whatever disk encryption the user runs). This is stock Firefox ESR
behaviour; Oxide adds no profile-level encryption and must not claim any.

Two mechanisms carry almost everything:

- **Extension `storage.local`** — per-extension IndexedDB in the profile
  (native layer opens it via `ExtensionStorageIDB`,
  `build/autoconfig/oxide-native.js:2538-2545`). Values are stored as given;
  Firefox does not encrypt them. No slice uses `storage.sync` or
  `storage.session` (grep: none).
- **Firefox prefs** — `Services.prefs` (`oxide-native.js:1273-1278` helpers
  `getBool/getInt/getStr/setBool/setInt/setStr`) persisted by the engine to
  `prefs.js` in the profile, plaintext. `profile/user.js` pins defaults at
  every startup; user choices land in `prefs.js`.

`localStorage` mirrors (several slices write both) live in the extension
origin's profile storage, also plaintext; exact sub-path is ESR-version
dependent and not pinned by this repo.

## Inventory

| # | Store | File / mechanism | Plain or encrypted | Algorithm / KDF | When encrypted | Evidence |
|---|-------|------------------|--------------------|-----------------|----------------|----------|
| 1 | **Vault items** (logins, passwords, notes) | `vault@oxide.orin` `storage.local` key `oxideVaultV1` | **Encrypted** | Record v2: random 256-bit data key seals items; data key wrapped under PBKDF2-SHA256 (600k iters, 16-byte salt) → AES-GCM-256 KEK; 12-byte random IV per seal; verifier blob | **On write** — every add/edit/delete reseals before `set` | `vault/vault-core.js:2,8,21-36,57-68`; `vault/background.js:9,34-38,125,150,198` |
| 2 | Vault UI/provider prefs (provider, Bitwarden server+email, never-sites, auto-lock) | vault `storage.local` `oxideVaultUi` | Plaintext | — | Never | `vault/background.js:11,17-28` |
| 3 | Vault Windows-unlock blob (legacy DPAPI) | vault `storage.local` `oxideVaultWindowsUnlock` | Was DPAPI-wrapped; **now deleted on sight, never used** (master-password-only decision) | Windows DPAPI (dead code path) | n/a — removed at first status check | `vault/background.js:10,45-61`. Note: `vault/README.md` + `vault/keychain.js` still describe DPAPI as live — stale docs |
| 4 | Bitwarden fetch-on-tap | Memory only, per call | Not stored | PBKDF2 master key, HKDF-expand stretch, AES-CBC+HMAC EncStrings (server-side format) | In transit / in memory only; token+keys wiped after call | `vault/bitwarden.js:2,28,99-180`; `vault/README.md` Bitwarden section |
| 5 | Native↔extension bridges (Vault, Sync) | `storage.local` `oxideVaultBridge{Pub,Req,Res}`, `oxideSyncBridge{Pub,Req,Res}` (+ `…BridgeErr` plaintext error string) | **Encrypted blobs** in a plaintext store | Ephemeral ECDH P-256 → AES-GCM-256, per background session / per request | On write to the bridge slot; master/revealed passwords and sync passphrases never plaintext in storage | `vault/background.js:332-383`; `sync/background.js:359-412`; `oxide-native.js:2528,2557-2623` |
| 6 | **Places history + bookmarks** (+ favicons) | Stock ESR `places.sqlite` (+ `favicons.sqlite`) in profile, via PlacesUtils / bookmarks+history APIs | **Plaintext SQLite** — URLs, titles, visit times, bookmark tree readable by anyone with the profile files | None in stock ESR; no Oxide patch changes this | Never | `oxide-native.js:37-38,1286,8357-8365,5936-5937` (direct `moz_places`/`moz_bookmarks` SQL); `library/library.js:71-72,132-133` |
| 7 | **Session restore / recently closed** | Stock ESR SessionStore (`sessionstore.jsonlz4` + backups in profile; LZ4 is compression, not encryption) | Plaintext (compressed) — open/recent tab URLs+titles, form/session data per engine rules | None | Never | `oxide-native.js:187-194,2315-2317,3209-3243`; prefs `browser.startup.page=3`, `browser.sessionstore.resume_from_crash` (`profile/user.js:33-39` deliberately unpinned) |
| 8 | **Downloads list** | Stock ESR Downloads/Places annotations in profile, via `Downloads.getList(Downloads.ALL)` / `downloads` API | Plaintext — source URL, target path, times | None | Never | `oxide-native.js:6896-6897,8376-8377`; `downloads/downloads.js:85`; prefs only: `oxideAskWhere` + `oxideDownloadsPrefs` plaintext (`downloads/background.js:32`, `downloads/downloads.js:18-28`) |
| 9 | **Reading list** (two parallel stores!) | (a) library `storage.local` `readingList`; (b) native pref `oxide.readingList` (JSON string in `prefs.js`) | Plaintext both — title+URL+timestamp; the two can diverge | None | Never | (a) `library/background.js:56-63`, `library/library.js:176,199`; (b) `oxide-native.js:5077-5085,8353,8420-8421` |
| 10 | Library extras: bookmark tags, RSS feeds+items, page watches, last web tab | library `storage.local` `bookmarkTags`, `rssFeeds`, `pageWatches`, `lastWebTab` | Plaintext (URLs/titles; `lastWebTab` = last non-private tab title/URL/favicon) | Page-watch change detection hashes page text — integrity check, not encryption | Never | `library/library.js:62-65,206,236,275-280`; `library/background.js:44-50,71-75,117,157` |
| 11 | **Spaces** (containers) | Stock ESR contextual identities (`containers.json` in profile) + per-container cookies/site data; site→Space assignments in profiles `storage.local` `siteContainers`, `autoOpenAssigned` | Plaintext — Space names/colours, host→container map; container isolation is partitioning, **not** encryption | None | Never | `spaces/spaces.js:2-4,44-48` (contextualIdentities query); `profiles/profiles.js:116-146`, `profiles/background.js:10-16`; sleep prefs `sleepAfter/keepPinned/keepAudio` plaintext (`spaces/spaces.js:251-263`, `spaces/background.js:10-11`) |
| 12 | **Shield exceptions + state** | shield `storage.local` `oxideShield`, `oxideShieldExceptions` (host list) + `localStorage` mirror `oxide-shield`; native Shields-down also as engine permissions (`trackingprotection` type, `permissions.sqlite`) | Plaintext — exception hosts reveal sites where user disabled protection | None | Never | `shield/background.js:76,122-131,220-233`; `shield/shield.js:15-17`; `oxide-native.js:3606-3623` |
| 13 | **Site settings** | site `storage.local` `siteRules`, `boosts` (incl. custom CSS/zap selectors), `permDefaults`, `permExceptions`, `certs` (seen cert info per host), `oxidePanelDefaults`, `whoisOptIn`; native: engine permissions (`permissions.sqlite`), `oxide.shred.<host>`, `oxide.boost.*.<host>`, `oxide.whois.cache.<domain>` prefs | Plaintext — per-host rules/permissions/WHOIS cache | None | Never | `site/background.js:15-21,78-91,229,266-277`; `site/site.js:120-238,383`; `oxide-native.js:3567-3580,3597-3601,10095,10116-10171,10297` |
| 14 | **Sync settings + peers** | sync `storage.local` `oxideSync-<type>`, `oxideSync-deviceName`, `oxideSyncPeers` (name+lastSynced); prefs `oxide.sync.enabled`, `oxide.sync.<type>`, `oxide.sync.bridge` | Plaintext | None | Never | `sync/background.js:18-44,311-321`; `oxide-native.js:7308-7310,7449-7453` |
| 15 | **Sync queue / payload at rest** | **None exists.** No persistent queue; payload assembled in memory from Places/tabs/settings at send/export time | n/a at rest | Export/manual code: PBKDF2-SHA256 600k → AES-GCM-256 (16-byte salt, 12-byte IV). Wi-Fi pairing: ephemeral ECDH P-256 → HKDF-SHA256 → AES-GCM-256 (+ DTLS transport), SAS 6-digit gate | **Only on export/send**, never on disk beforehand; decrypted payload is then written into the plaintext stores above on import | `sync/sync-core.js:2,8,20-37,213-252`; `sync/background.js:263-300`; `sync/sync-transport.js:5-14` |
| 16 | **Home shortcuts** (three copies) | (a) settings `storage.local` `oxideSettings.shortcuts`; (b) home `storage.local` `oxideHomePrefs.shortcuts` (+ engine/accent/language/wallpaper prefs); (c) Home page `localStorage` `oxide-shortcuts` written by native layer; `oxideShortcuts` key is read but nothing in-tree writes it | Plaintext — names+URLs | None | Never | `settings/settings.js:468-487`; `home/background.js:20-38`; `home/home.js:63,114-122`; `oxide-native.js:5086-5102` |
| 17 | **Identity (fingerprint) settings** | identity `storage.local` `oxideIdentity-{level,toggles,sites,seed,custom}` + `localStorage` mirrors; native prefs `oxide.identity.preset`, `oxide.identity.custom.<surface>`, `oxide.identity.value.*` (incl. mock lat/lon, GPU, platform, screen) | Plaintext — incl. the noise **seed** and per-site rules; seed secrecy is not protected at rest | None (seed is a stored value, not a key) | Never | `identity/identity.js:12-15,85-87,174-180`; `identity/background.js:46-71`; `oxide-native.js:3470,3494,3519-3539,3721-3743` |
| 18 | Settings / panels / onboarding / reader / tabs / burn / private-tor prefs | settings `oxideSettings`, `oxidePanels`, `oxideSidebarPinned`; onboarding `oxideOnboarding`; reader `oxideReader-{theme,font,font-size,listen}`; tabs/spaces `sleepSettings`; burn `oxideBurn` (+ pref `oxide.burn.range/what.*/onExit/last`); private-tor `oxideTor` state | Plaintext (+ `localStorage` mirrors in most) | None | Never | `settings/settings.js:129-141,292`; `settings/subpanels.js:18-28`; `onboarding/onboarding.js:23-28`; `reader/background.js:109-114`, `reader/reader.js:87-90`; `tabs/background.js:57-58`; `burn/burn.js:38-39`, `burn/background.js:32`; `private-tor/background.js:16-31` |
| 19 | Tools: userscripts, detected media, media queue, pending selection, translate target/prefs | tools `storage.local` `userscripts` (full script source), `detectedMedia`, `mediaQueue`, `pendingSelection` (selected page text), `translateTarget`, `oxideToolsPrefs` | Plaintext — userscript source and selected text are the sensitive ones | None | Never | `tools/background.js:45,58-77,110-158`; `tools/tools.js:49,148-161,253-273,447-458` |
| 20 | All other `oxide.*` prefs | `prefs.js` via `Services.prefs` | Plaintext. Notable content-bearing ones: `oxide.readingList` (#9), `oxide.split.rightUrl` (split-view URL, non-private only), `oxide.site.host`, `oxide.home.wallpaperImage` (URL), `oxide.whois.cache.*`, `oxide.burn.last`, `oxide.identity.value.mockLat/mockLon`, `oxide.update.publicKey` (public key — fine), `oxide.vault.provider`, `oxide.native.debug/error` (debug strings may embed hosts/errors) | None | Never | `oxide-native.js:1273-1278` helpers; `2877,2924,2985` split URL; `5170` wallpaper; `6602` site host; `3293` update key; full pref list in appendix |
| 21 | Cookies, site data (localStorage/IndexedDB/cache per site+container), form history | Stock ESR profile stores (`cookies.sqlite`, origin storage, cache) | Plaintext SQLite/files (cache may hold page content) | None in stock ESR | Never | Engine behaviour; Oxide only clears/partitions: `oxide-native.js:2413-2417,3633,10033-10035`; `site/site.js:156-160,342-346` |
| 22 | Firefox built-in logins (if user enables) | Stock ESR `logins.json` + `key4.db` | Encrypted by engine (NSS; weak without a Primary Password) — but **off by default** in Oxide | NSS/3DES-AES key DB (engine) | On write, when enabled | `profile/user.js:193-194` (`signon.rememberSignons=false`, `signon.autofillForms=false`); toggleable `oxide-native.js:7144-7146,9384-9394` |

## What this means / risks

1. **Profile theft = history/bookmarks/session/downloads/reading-list/
   shortcuts/exceptions/userscripts disclosure.** Only vault items survive
   it. Any "encrypted browser" claim would be false for stock-ESR Oxide;
   honest copy is "vault encrypted; everything else protected by your
   device/OS account", same as Firefox/Brave-class browsers without a
   profile password.
2. **Sync encryption protects the wire/file, not the endpoints.** Imported
   bookmarks/history/tabs land in plaintext Places/session stores (#6, #7,
   #15). Passwords and Private/Tor tabs never sync (`sync/background.js:7`,
   `sync/sync-core.js:154-155`).
3. **Bridge blobs are the exception inside `storage.local`** (#5): request/
   response ciphertext only, ephemeral keys — but `…BridgeErr` and bridge
   public keys sit plaintext (low sensitivity).
4. **Duplicated stores widen exposure and can diverge**: reading list ×2
   (#9), Home shortcuts ×3 (#16), Identity settings in both extension
   storage and prefs (#17), plus `localStorage` mirrors of most slice prefs.
   Burn/clear paths must cover every copy or data survives a burn.
5. **Stale DPAPI docs** (#3): code deletes the Windows-unlock blob and is
   master-password-only; `vault/README.md`/`keychain.js` still present DPAPI
   as a live feature. Docs fix owed, not a security hole.
6. **No at-rest protection for the Identity seed** (#17) — anyone with the
   profile can reproduce the fingerprint noise identity.

## Appendix: `oxide.*` pref names found in tree

`oxide.a11y.{focusStrong,textScale}`, `oxide.accent`,
`oxide.boost.{hidden.,sticky.,}<host>`, `oxide.burn.{last,onExit,range,what.*}`,
`oxide.desktop.version`, `oxide.doh.{customUrl,enabled,provider,strict}`,
`oxide.error.debug`, `oxide.home.{customColor,fontSize,showClock,showSearch,
showShortcuts,wallpaper,wallpaperImage}`,
`oxide.identity.{custom.*,preset,sync,value.*}`, `oxide.language`,
`oxide.letterboxing`, `oxide.media.nowplaying`,
`oxide.native.{debug,error,intercept,sidebarPinned}`,
`oxide.onboarding.{completedAt,debug,done}`, `oxide.readingList`,
`oxide.safety.lastRun`, `oxide.screenshot.enabled`, `oxide.search.engine`,
`oxide.security.level`, `oxide.settings.category`, `oxide.share.qr`,
`oxide.shield.{enabled,ublock}`, `oxide.shred.<host>`, `oxide.site.host`,
`oxide.sleep.{keepAudible,keepPinned,minutes}`,
`oxide.split.{open,ratio,restore,rightUrl}`,
`oxide.sync.{bridge,enabled,*}`, `oxide.tabs.vertical{,.width}`,
`oxide.tor.active`, `oxide.translate.{engine,google,target}`,
`oxide.update.{available,channel,enabled,lastCheck,publicKey,repo}`,
`oxide.vault.provider`, `oxide.webrtc.policy`,
`oxide.whois.{cache.<domain>,enabled}` — all plaintext in `prefs.js`
(`build/autoconfig/oxide-native.js`, `profile/user.js`).
