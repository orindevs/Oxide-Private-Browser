# Oxide Desktop UI/UX Research — Handover to Redesign Agent (Tor + Settings + Home)

Date: 2026-12-27 · Research only, no code changed, no rebuild.
For: the agent redesigning Tor landing, all Settings screens, and Home.
Qasim's PC verdicts (0.1.2 Beta) are the requirements; this doc turns them into a buildable spec.
Read with: `~/workspace/oxide-firefox/docs/COMPACT-SIZING-RESEARCH-2026-12-27.md` (font/card sizing already applied — do not redo, build on it).

## 0. The one-paragraph verdict

Oxide's problem is not taste, it is **geometry + state**. Brave/Chrome/Firefox all use the same skeleton: a fixed-width nav rail, a **centered** content column, 32–48px rows, 12–13px UI text, hover = a faint overlay that never moves layout, and dropdowns that are anchored, single-open, and close on outside click/Esc. Oxide currently (a) left-aligns a capped column so the right half of a wide window is dead space, (b) lets hover paint big grey blocks, (c) renders dropdown lists inline in the page flow (duplicated labels, no outside-close, no flip), and (d) makes Home/Tor single narrow columns that overflow vertically (scrollbar, cut cards) while wasting horizontal space. Fix the skeleton once, as shared tokens/components, and Tor/Settings/Home all inherit it. Do **not** fix screen-by-screen with local CSS — that is how the current drift happened.

## 1. What the reference browsers actually do (evidence)

### Chrome / Brave Settings
- Menu rail **266px** (250px in the 2026 refresh), two-pane above **980px** viewport; below that the menu collapses.
- Content cards **max-width 680px, centered** in the remaining space — the empty space is split left/right of the card column, never all on the right.
- Row min-height **48px** (64px two-line, 84px three-line), row side padding **20px**, page vertical margin 21px, card radius 8px.
- Type: card/row title ~14px, description 13px, section title near-black semibold. Controls 32–36px tall.
- Source: Chromium settings vars/UI source (see Sources).

### Firefox (Acorn design system)
- In-content root 15px, small 13px, xsmall 11px; headings 26/22/17px; chrome follows OS font (~12–13px).
- Spacing scale is **4px-based: 4 / 8 / 12 / 16 / 24 / 32**. Radius small 4px, medium 8px.
- `moz-card`: 8px radius, 16px padding, 1px border or soft shadow. Buttons 32px tall, 8px radius, focus = 2px outline + 2px offset.
- Motion default **150ms** ease-out. Nav rows 32px, selected = accent tint, hover = faint list-item overlay.
- Source: Acorn typography/tokens (see Sources).

### Brave New Tab (Home equivalent)
- Customize opens a **dashboard panel** (right side) with sections: Background, Search, Top Sites, Clock, Cards. Every widget can be shown/hidden from there; removing a widget in-page flips its toggle in the panel (two-way sync).
- Top Sites tile: **56×56px box, 12px radius, 32×32 favicon**, small semibold label under, glass background + blur, hover reveals edit pencil.
- Search widget: engine icon on the **left inside the search box**; click swaps engine. This is the pattern Qasim asked for in the URL bar too.
- Clock is a corner widget (show/hide, 12/24h), not a giant center block. Stats are a compact strip, not big cards.
- Widget ⋮ menu on hover/focus; right-click on a widget opens the same menu.
- Source: Brave support + Brave NTP widget issue (see Sources).

### Tor Browser connect flow
- First screen = **Connect** (primary) + **Configure Connection** (secondary). Clicking Connect shows a **progress bar with bootstrap %**; success lands on a connected start page.
- If progress stalls/fails, **Connection Assist** appears: explains Tor may be blocked, offers **Try a Bridge** (region dropdown if location unknown). Bridges: obfs4 / Snowflake / WebTunnel / meek, built-in picker, no hunting for addresses.
- Security level (Standard/Safer/Safest) lives behind the shield icon / Settings, with plain descriptions of what each blocks; changing it warns about restart.
- **New circuit for this site** (reload tab, fresh route) ≠ **New identity** (close everything, wipe, fresh circuits). Both labelled plainly.
- Connection settings page shows status at a glance (online/connected) with bridge options directly below.
- Source: Tor Browser guides (see Sources). Note: Oxide must not copy Tor Browser branding/artwork — pattern only, Oxide identity.

### Dropdown / select behaviour (WAI-ARIA combobox/listbox)
- Close on: selection, **outside click**, Esc, Tab/blur. Focus returns to the trigger on Esc/selection.
- Keyboard: Enter/Space/↓ open, ↑/↓ move, Home/End jump, typeahead letter, Enter select, Esc close without changing.
- One tab stop for the whole control; `aria-expanded`, `aria-haspopup="listbox"`, `aria-controls`; active option highlighted and kept in view.
- Only **one dropdown open at a time**; opening another closes the first (Qasim's exact ask).

## 2. Shared design tokens (apply everywhere, one place)

```
Spacing (4pt):   4 8 12 16 24 32 48        — no other gaps. Card gap 12, section gap 24.
Radius:          control 8 · card 12 · sheet/dialog 16 · pill 999
Type:            page title 22/28 · section 15/20 semibold · row label 13/18
                 description 12/17 muted · caption 11/16 · button 13 medium
                 (Home clock is the ONLY display size: 56px max)
Rows:            settings row min 48 (two-line 60) · menu row 32 · sidebar row 32
Controls:        button/input/select 32 tall · toggle 40×22 · icon button 32×32 (icon 16)
Sidebar:         260 fixed (Qasim rejected 212 — do not shrink), labels always visible
                 on desktop; icon-rail collapse is a bug, not a feature, above 1100px.
Hover:           background overlay only: rgba(255,255,255,.04–.06) dark /
                 rgba(0,0,0,.04–.06) light. 120ms ease-out. NO transform,
                 NO border-colour jump, NO shadow change on rows/cards.
                 Ember is for selected/active/focus, never for plain hover.
Focus:           2px ember outline, 2px offset, :focus-visible only.
Active/pressed:  overlay .08–.10, 60–100ms. Selected row: ember tint .12 + ember text/icon.
Disabled:        40% opacity + tooltip/plain reason on hover; never silently dead.
Motion:          hover/press 100–150ms · dropdown/popover 125–200ms fade+4px rise
                 dialog/drawer 200–250ms · nothing over 300ms except onboarding.
Scrollbars:      thin overlay style, same in all surfaces; landing pages that fit
                 must show NO scrollbar (see Tor/Home height budgets).
```

**Button size by task (Qasim #15):** primary page action 36px tall, padding 0 16 · normal button 32/0 12 · small/inline 28/0 10 · icon-only 32×32 · destructive same size as its sibling cancel (never bigger). One primary (ember filled) per view; everything else neutral surface + border. If two buttons sit side by side they share height and radius — audit every pair.

**Card rule:** card = one topic. Padding 16 (14/16 compact), title 15 semibold, description 12.5 muted **max 2 lines**, rows inside separated by 1px divider inset 16px, not full-bleed. Cards never hover-lift; only clickable cards get the faint overlay + chevron affordance.

## 3. Settings redesign (desktop-wide, no empty right)

### The layout fix
Chrome centers a 680px column; Qasim wants desktop-wide with no dead right side. Satisfy both:
**two-column card grid inside a centered max-1240px stage.**

```
┌──────────┬───────────────────────────────────────────────────────┐
│ Sidebar  │  Search settings (centered, max 560)                  │
│ 260      │  Page title 22                                        │
│ Shield   │  ┌────────────────────┐ ┌────────────────────┐        │
│ Sync     │  │ Card (topic A)     │ │ Card (topic B)     │        │
│ Appear…  │  │ rows…              │ │ rows…              │        │
│ …        │  └────────────────────┘ └────────────────────┘        │
│ About    │  ┌────────────────────┐ ┌────────────────────┐        │
└──────────┴───────────────────────────────────────────────────────┘
  stage: margin-inline auto, max-width 1240, padding 24 32, grid gap 12–16
  ≥1400px viewport: 2 columns · 980–1400: 2 cols if cards ≥380 else 1 col max 760 centered
  <980: sidebar collapses to top bar/menu button (Chrome pattern), 1 column
```

- Cards in a row align tops; unequal heights are fine (masonry feel via grid `align-items:start`). Never stretch a card's rows to fill height.
- Wide-content cards (search-engine list, shortcuts table, extensions grid, About) span both columns (`grid-column: 1 / -1`).
- Reading measure stays sane because each card is ~560–600px — text never runs 1100px wide. This is the honest answer to "empty right": fill with a second column of real settings, don't stretch one column.
- Sidebar: 260, sticky, own scroll if needed, labels + 16px icons, 32px rows, selected = ember tint pill inset 8px. The icons-only collapsed state Qasim saw must not occur at desktop widths; pin/unpin behaviour must not change layout width on hover (hover-expand over content = shutter source, remove it).
- Whole page scrolls as one (Qasim's earlier rule): no sticky section headings, no inner scroll panes except sidebar and dropdown lists.
- **Scroll shutter (#17):** usual causes — re-rendering the list on scroll/pref-change, sticky elements repainting, hover-expand sidebar changing content width, images/fonts loading late. Rules: render once, update rows in place; reserve icon/favicon boxes (fixed 16/32px) so late loads don't shift; `scrollbar-gutter: stable`; no layout-affecting hover anywhere. Verify: scroll every Settings page top→bottom→top at 100% and 125%, position must never jump.

### Search-engine settings = Brave pattern (Qasim #18/#20/#22)
Replace inline dropdown lists with:
```
Search engine
┌──────────────────────────────────────────────────────────────┐
│ Normal window                                                │
│ Search engine used in the address bar                        │
│ [real favicon] DuckDuckGo                      [ Change ]    │
├──────────────────────────────────────────────────────────────┤
│ Private window … [favicon] DuckDuckGo          [ Change ]    │
├──────────────────────────────────────────────────────────────┤
│ Tor window … [favicon] DuckDuckGo Onion        [ Change ]    │
└──────────────────────────────────────────────────────────────┘
Change → modal dialog (max 480 wide): radio list, real favicon 20px,
name once (never duplicated), one-line plain description, Recommended
pill on DuckDuckGo only, Cancel / Set as default (disabled until changed).
```
- Real official favicons bundled locally for every engine (DuckDuckGo, Startpage, Qwant, Mojeek, Ecosia, Google, Kagi, SearXNG, Wikipedia) — same asset set in onboarding, Settings, URL-bar selector, Home search. One shared icon map; audit every surface against it.
- URL bar: engine selector pill **inside the left of the address bar** (favicon + name + chevron, Brave-style) when the bar is empty/searching; clicking opens the same radio menu anchored under the pill. On a loaded web page it collapses to favicon-only or hides per Qasim's "icons only when needed" — confirm in screenshot review, default: show pill only on Home/empty/search-typing.

### Dropdown component spec (Qasim #1/#23 — build once, use everywhere)
The current failure (lists opening inline, duplicated labels, staying open) means selects are rendered as page content, not popovers. Replace with one component:
- Trigger: 32px, surface-raised bg, 1px border, radius 8, value left, chevron right, min-width 180, max-width 320, text ellipsis.
- Popover: anchored to trigger (below, left-aligned; **flip above** if <240px below; shift to stay ≥8px from window edges), width = max(trigger, 220) capped 360, max-height 320 with own thin scrollbar, solid surface (never transparent), radius 12, 1px border, soft shadow, z-index above cards/sheets.
- Option row 32px, padding 0 12, check icon on selected, hover overlay .05, active-descendant highlight distinct from hover.
- Close: outside click, Esc, Tab, selection, opening another dropdown, window blur, page scroll >8px (or re-anchor — pick close, simpler and Chrome-like for settings).
- Keyboard + ARIA per §1. Typeahead for lists >8.
- Value applies immediately (settings) with the behaviour-layer revert+toast on save failure already built — keep that wiring, only the presentation changes.
- **Acceptance:** every dropdown in Settings/onboarding/Home-customize opens anchored, closes on empty-space click, and the chosen value visibly applies (wallpaper actually changes Home, #12).

### Hover audit (Qasim #14)
One hover token (§2) applied to: sidebar rows, settings rows, cards (clickable only), menu rows, tiles, chips, icon buttons. Kill: grey block fills, border flashes, translateY lifts on rows, hover-expand sidebar. Screenshot-compare hover states side by side; if you can see the rectangle more than the content, it's too strong.

## 4. Home redesign (Qasim #6–#12)

Brave dashboard skeleton, Oxide identity, widgets that work or don't ship:

```
┌────────────────────────────────────────────────────────────────┐
│ [Oxide] Oxide            Shield on (chip, 13px)   [Customize]  │  header 48
│                                                                │
│                 Good evening            ← greeting 20, real    │
│                 22:41 · Sun 27 Dec      ← clock 56 + date 13   │
│        ┌──────────────────────────────────────────┐            │
│        │ [engine favicon ▾] Search…               │ 44 tall    │
│        └──────────────────────────────────────────┘            │
│        [tile][tile][tile][tile][tile][tile][tile][+] 56px     │
│        ┌─────────────┐ ┌─────────────┐ ┌─────────────┐         │
│        │ Weather     │ │ Now Playing │ │ Shield stats│  widgets│
│        └─────────────┘ └─────────────┘ └─────────────┘  grid   │
│        ┌───────────────────┐ ┌───────────────────┐             │
│        │ Jump back in      │ │ Focus timer       │             │
│        └───────────────────┘ └───────────────────┘             │
│                 🍍 signature (small, bottom)                    │
└────────────────────────────────────────────────────────────────┘
  stage max 1100 centered · widget grid 3 cols ≥1200, 2 cols ≥900, 1 col below
  NO Private/Tor/Burn footer (Qasim #11 — those live in toolbar/menu)
```

- **Every widget functional or removed.** Clock ticks from real time (never `--:--`; if JS clock fails, hide widget, don't show placeholder). Weather only after city chosen, honest off-state otherwise. Now Playing real media only. Shield stats real counts. Jump back in real history, privacy-gated. Top Sites real favicons. A widget that can't work on a fresh profile does not appear by default.
- **Customize** (tune button, top-right, labelled) opens a **right drawer 320px** (Brave dashboard pattern): Background (wallpaper thumbs + custom photo + solid colours), Search (show/hide, engine), Top Sites (Favorites/Frequently visited, show/hide), Clock (show/hide, 12/24h), Widgets (toggle each + drag to reorder). Changes apply live behind the drawer; wallpaper change must repaint Home immediately (#12). Drawer closes on outside click/Esc/×.
- Widget ⋮ on hover/focus (hide, settings); right-click anywhere on Home = context menu (Customize Home, Add shortcut, Change wallpaper, New tab, New Private/Tor window, Settings, Oxide Shield) — currently dead (#7), must work on empty space and on widgets (widget menu wins on widgets).
- Tiles: 56×56, radius 12, favicon 32 crisp, label 11–12 semibold 1 line ellipsis, hover overlay + edit pencil. Shortcut edit/remove/drag in customize mode.
- Shield-on chip: 13px text (not huge, #9), click opens Shield sheet anchored under chip. Home tab shows Oxide favicon (#6).
- Height budget: at 1366×768/100% the default Home fits without scrolling; extra widgets scroll the page, never an inner pane. Wallpaper dim/blur behind widgets for legibility; text contrast ≥4.5:1 on every wallpaper.
- Search pill: engine selector inside left (same component as URL bar), Enter searches with chosen engine, suggestions dropdown anchored under pill, closes outside/Esc.

## 5. Tor landing redesign (Qasim #24/#25)

State machine, one screen per state, no scrollbar, real progress:

```
IDLE                     CONNECTING                    CONNECTED
┌──────────────────┐     ┌──────────────────┐          ┌──────────────────┐
│   (onion mark)   │     │   (onion, pulse) │          │ ✓ Connected      │
│  Browse with Tor │     │  Connecting… 45% │          │ Exit: Netherlands│
│  plain 2-line    │     │  ▓▓▓▓▓░░░░░░     │          │ [search pill]    │
│  explanation     │     │  Building circuit│          │ shortcuts row    │
│ [ Connect Tor  ] │     │  [ Cancel ]      │          │ Security: Safer  │
│ Configure…       │     │  Details ▸       │          │ New identity     │
│ Security: Std ▾  │     └──────────────────┘          └──────────────────┘
└──────────────────┘     FAILED → Connection Assist card:
                         "Tor may be blocked on this network."
                         [ Try a bridge ]  region dropdown  [ Retry ]
                         Details ▸ (plain log lines, copy button)
```

- **Progress is mandatory:** bootstrap % + stage in plain words (Starting → Connecting to relay → Building circuit → Done), elapsed time, Cancel that actually cancels. "Connecting…" with no %/stage/details is the current defect — never ship it.
- Details expander: last log lines in plain language + technical line small/muted, Copy button. No raw internal URLs/UUIDs anywhere (same rule as lock sheet, #3).
- Failure ≠ dead end: after stall (no progress 30s) or error, show Connection Assist: Try a bridge (built-in obfs4/Snowflake/WebTunnel picker with one-line plain descriptions), Retry, and honest "pages stay blocked until Tor connects — never your normal connection" (fail-closed copy stays).
- Security level: segmented control Standard/Safer/Safest with one-line description of the selected level; change applies with plain restart warning if required. Bridges and "I already run Tor" move into Configure, not a crowded footer row.
- Connected state: green/ember check, exit country (real, from Tor), search pill (DuckDuckGo Onion), shortcut tiles with real favicons, New identity (wipe+fresh) and New circuit (this tab) as separate labelled actions with tooltips.
- **No scrollbar (#24):** layout is `100dvh`, content vertically centered, max-width 640 centered; at 768px height everything fits — shrink hero mark/spacing before allowing scroll. Address bar empty, Tor badge right of tabs, minimize/arrow spacing matched to normal window (#26/#27: list-tabs menu solid, no transparent strip, no "container tab" wording — Spaces language only).
- Private window landing: same skeleton, mask mark, "Browse privately", search pill, three honest chips (History not saved · Cookies forgotten · Shield on), Open Tor window secondary. No footer clutter.

## 6. Cross-cutting fixes the redesign must include

1. **Lock/Shield sheet (#3/#4):** anchored under its toolbar/URL icon, 8px gap, solid surface, compact (max 360 wide); on Home/internal pages show "Oxide Home — Shield on", never a UUID/internal URL, never "Not secure". Secure state only for real web origins.
2. **Tab right-click menu (#5):** opens below tab strip, fully visible (flip/clamp to viewport), Reload first item, 32px rows, solid, closes outside/Esc.
3. **Onboarding cards (#2):** choice cards min-width so description fits **1 line** (shorten copy first, widen second, clamp last); grid must show all choices without cut-off row at 1366×768; dialog max-height with internal scroll only if unavoidable, footer buttons always visible.
4. **Mozilla uninstall survey (#21):** remove survey launch + Firefox artwork from uninstaller; Oxide-branded finish page or none. Zero Firefox/Mozilla visible anywhere is the standing rule — grep installer strings as acceptance.
5. **Favicons:** one bundled real-favicon map (engines + browsers for import); fixed-size boxes everywhere so loads never shift layout.
6. **Empty/error states:** icon + one plain line + one action (Retry/Add/Choose). Never blank, never spinner forever (>10s → progress + cancel; >30s Tor → assist).

## 7. Acceptance checklist (redesign agent: screenshot every line)

- [ ] Settings at 1920/1366/1100/900 wide, 100% + 125%: no dead right column, sidebar labels visible, cards 2-col→1-col cleanly.
- [ ] Every dropdown: opens anchored, flips near bottom, closes outside/Esc/other-dropdown, keyboard works, value applies (wallpaper test).
- [ ] Hover sweep: sidebar/rows/cards/tiles/menus — faint overlay only, no grey blocks, no movement.
- [ ] Scroll every Settings page + Home: no jump-to-top, no shutter, position stable.
- [ ] Home fresh profile: clock real, greeting real, search works, tiles real favicons, every visible widget works, Customize drawer live-applies, right-click menu works, Shield chip 13px and opens sheet, no Private/Tor/Burn footer, tab favicon present.
- [ ] Tor: Connect shows % + stage + cancel; failure shows assist + bridges; connected shows exit + search; no scrollbar at 768 height; list-tabs menu solid, spacing matched.
- [ ] Search settings Brave-style Change dialog, real favicons, names once; URL-bar engine pill works.
- [ ] Onboarding: descriptions 1 line, no cut cards. Uninstall: no Mozilla survey/artwork.
- [ ] Screenshots looked at by the agent before sending (nested harness, overlap, icon identity, spacing to every edge, popup bottom cut) — Qasim's standing rule. Label seeded/test data.

## Sources
- Chromium Settings vars (680 card, 48 row, 20 padding): https://chromium.googlesource.com/chromium/src/+/9c7e3c2d0eae8da0179f44e4fcc708ac3948bc43/chrome/browser/resources/settings/settings_vars_css.html
- Chromium Settings UI (266/250 menu, 980 breakpoint): https://chromium.googlesource.com/chromium/src/+/7f95cf53c0b7473d598d15a2a223d8d9d572aee9/chrome/browser/resources/settings/settings_ui/settings_ui.html
- Firefox Acorn typography: https://acorn.firefox.com/latest/desktop/design-tokens/typography-Yo8yPRYS
- Brave New Tab customize: https://support.brave.app/hc/en-us/articles/360040912932-How-do-I-customize-my-New-Tab-Page
- Brave NTP widget styling (56 tile, 32 favicon, 12 radius): https://github.com/brave/brave-browser/issues/37213
- Tor connect/assist/bridges/security levels: https://news.updatestar.com/amp/post/tor-browser-16-done-right-security-levels-circuits-bridges
- Dropdown combobox pattern (close/keyboard/focus): https://getaccessguard.com/posts/how-to-build-accessible-custom-dropdowns-comboboxes-that-actually-work
