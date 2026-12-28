# Oxide Desktop compact sizing — research + applied scale (2026-12-27)

Qasim PC verdict: "we have everything so big… look how Brave have made
the size so good. We should try to match this style."

## What normal browsers actually use (100% OS scaling, logical px)

| Surface | Chrome/Brave | Firefox |
|---|---|---|
| Tab text | 12 | ~12–13 (OS message-box font) |
| Toolbar/bookmarks | 12 | ~12–13 |
| Address bar | 14 (15 touch) | ~12–13 |
| Menus | 12 (14 touch) | ~12–13 |
| Sidebar rows | 12–13 | 13 |
| Popup body / secondary | 13 / 12 | 13 / 11–13 |
| Settings title | 22 medium | 22 large / 26 xlarge (Acorn) |
| Settings section | 14 medium | 17 medium heading |
| Settings row / description | 13 / 12–13 | 15 root, 13 small |
| Line-height | 13/20 settings | Acorn: font default |
| Tab height | 34 | 36 (+margins ≈44 strip) |
| Address bar height | 34 | 32 (28 compact density) |
| Toolbar button | 34 | ~32 |
| Icons | 16 location/favicon | 16 glyph in ~32 button |
| Menu row | ~32 | ~32 (26 compact) |
| Settings sidebar | 266 (250 refresh) | ~240 |
| Settings content max | 680 | 664 |
| Settings row min | 48 single / 64 two-line | content-driven |
| Button / input | 36 (32 compact WebUI) | 32 |
| Toggle | 26×16 (very small) | larger |
| Popup width | 320–400 practical | same 800×600 cap |
| Spacing | 4px-derived | 4/8/12/16/24/32 |

Sources: Chromium typography provider + layout constants +
shared WebUI vars (chromium.googlesource.com); Brave Leo
(github.com/brave/leo, 14/20 default token — Leo surfaces only,
chrome inherits Chromium); Firefox Acorn typography + tokens
(acorn.firefox.com: root 15, small 13, xsmall 11, headings
26/22/17); Photon typography (firefox-dev.tools).
Material 3 (16/24 body) is NOT desktop-browser density — do not
apply it to chrome/menus/settings rows.

DPI: design in logical px; Windows 125% = 1536×864 logical on a
1920×1080 laptop. Never shrink tokens to "correct" scaling; test
100/125/150/200%. Page zoom must not change chrome density.

## Oxide scale applied (ready for reality-verify)

Base UI **13px**. 14px reserved: address bar, popup titles,
prominent inputs. Nothing below 11px; secondary text 12px.

- Tabs 12.5px; urlbar input 14px; menus/subview 13px;
  suggestions 13px; toolbar buttons 32px hit target.
- Settings: title 22/28; sub 13/20; row label 13/18 semibold;
  description 12/17; row min-height 48px, padding 10px;
  content max-width 680px (Chrome); card padding 4/16, gap 12;
  search 36px high, 13px input; "Settings" label 18px.
- Sidebar: width kept **260px** (Qasim rejected 212px compact;
  Brave/Chrome are 240–266) but rows now 13/18, 7px padding
  (≈32px rows), brand 16px/26px mark.
- Controls: buttons/inputs/selects 32px, 13px, radius 8;
  toggle **40×22** knob 16 (was mobile-like 52×30);
  sheet big toggle 44×26.
- Main menu 400→**340px**, rows 32px/13px, pills 48px;
  context menu 300→272px, rows 30px/13px;
  Shield/site sheets keep 360/340px, host 15px, seg 13px.
- Onboarding: h1 22/28, lead 13.5/20, tighter choice padding
  (card stays 720×520 max).
- Extension Settings page: sidebar 248px, nav 13px, h1 22px,
  card radius 12/padding 16-20, toggle 40×22.
- Home: clock 4.1875→3.5rem, greeting 1rem, search 48→44px,
  column 640px, tiles 68→60px, customize 32px.
- Density setting still works relative to new baseline:
  compact rows 40px/nav 4px; spacious rows 60px/nav 10px.
  Default (comfortable) is now the Brave/Chrome scale.

Files: `build/autoconfig/oxide-native.js`,
`build/autoconfig/oxide-onboarding.js`, `settings/settings.css`,
`home/home.css`. Test: `tests/compact-sizing.test.js` (15/15),
`tests/sidebar-compact.test.js` updated (7/7). Syntax checked.
NOT ticked: needs fresh-profile screenshot verify + Qasim PC.

## Card sizing (2026-12-27, Qasim follow-up)

What browsers use for cards specifically:

| Card | Chrome/Brave | Firefox (Acorn) |
|---|---|---|
| Settings section card | 680px column, 8px radius, rows 48px, 20px section padding | moz-card 8px radius, 16px padding, 664px column |
| Extension card | 400×160px, main padding 16/20, grid gutter 12px, icon 36px | add-on card ~12px radius, 16px padding |
| New-tab tiles/widgets | Brave top-site box 56×56, radius 12, favicon 32; widget cards glass, small semibold text | pocket/story cards 8–12px radius, 12–16px padding |
| Popup/sheet inner card | 8px radius, 12–16px padding | 8px radius, 12–16px padding |
| Spacing scale | 4px-derived, card gap 12px | 4/8/12/16/24/32, card gap 12–16px |
| Card title / desc | 13–14 / 12–13px | 15 root, 13 small |

Sources: Chromium extensions item/item_list (400px card, 16/20
padding, 12px gutter, 36px icon); Brave NTP widget issue
(56px box, 12px radius, 32px favicon); Firefox Acorn tokens
(moz-card 8px/16px, spacing 4–32, radius 4/8/16).
Material/mobile cards (20–28px radius, 20–24px padding,
16px body) are NOT desktop-browser density.

### Oxide card scale applied (ready for reality-verify)

One scale everywhere; ember-glass identity kept, radius one
step softer than Chrome:

- **Standard content card:** radius **12px**, padding
  **14/16px**, margin/gap **12px**, head margin 10px,
  title 15px, description 12.5px.
- **Row card** (Settings lists): radius 12, padding 2/16 —
  rows supply the vertical rhythm (48px min).
- **Grid card** (Extensions): min 320px, gap 12, padding 14,
  icon 40/32, name 14, desc 12.5 (Chrome 400×160 is for a
  full-width page; Oxide content column is narrower).
- **Home widget card:** radius 14 desktop / 16 narrow,
  padding 11/14 desktop, icon 40, title 13.5, sub 12.5;
  shortcut tile 60px high, radius 12 desktop (Brave 56/12).
- **Sheet inner card:** radius 10, padding 10/12, text 13.
- **Choice card** (onboarding/Burn): radius 10–12,
  padding 9–12/12–14, title 13.5–14, desc 12.5.
- **About cards:** grid gap 20→12, identity padding
  36/26→24/20, logo 96→80, name 30→24, default button
  48→40px. Hero stays, mobile bulk goes.
- Legacy slice cards (sync/tools/site/profiles/identity/
  vault/downloads/spaces/library/tabs/burn/shield/reader)
  were 18–22px radius + 18–24px padding — all brought to
  the standard scale above. User-chosen density/corner
  preferences still override (comfortable 18/20, large
  corner kept).
- Reader article column and onboarding dialog (720×520,
  radius 16) intentionally unchanged: reading/first-run
  surfaces, not settings cards.

Files: native, onboarding, home, settings + 13 slice CSS.
Test: `tests/compact-sizing.test.js` card checks.
NOT ticked: needs fresh-profile screenshot verify + Qasim PC.
