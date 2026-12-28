# Native split view — two live pages, one window

## What ships now (stock-ESR build): `build/autoconfig/oxide-native.js`

True in-window split, **not window tiling**. ESR 153.9's chrome DOM is
`hbox#browser > … > tabbox#tabbrowser-tabbox (CSS order 5) > tabpanels`
(there is no `#appcontent` in 153.9 — probed live). Privileged chrome
creates a second live `<browser type="content" remote="true"
maychangeremoteness="true">` in a pane inserted after the tabbox, with
a draggable divider between them. gBrowser's own browsers are never
reparented (that would tear down their docshells), so the left tab
keeps its exact state.

- Entry points: panel nav **Split view**, `oxide://split`,
  **Ctrl+Shift+\** toggle, pane header buttons (swap / pick tab / close).
- Pick a tab: loads that tab's address on the right. The tab itself is
  untouched; the right pane is its own live page sharing the profile's
  cookies/logins. It is **not** the same tab object — form state and
  scroll position do not carry over, and the UI says so.
- Divider drag resizes (20–80%); the XUL tabbox's flex-grow is pinned
  at 1 by the chrome stylesheet (inline flex is ignored — harness
  found this), so the ratio is expressed through the pane's grow
  factor: `paneGrow = (1-r)/r`.
- Swap exchanges the two addresses; both pages reload (labelled).
- State restore: `oxide.split.open` + `oxide.split.rightUrl` +
  `oxide.split.ratio` prefs; reopened on next launch unless
  `oxide.split.restore=false`. Only the right address is restored,
  not its history/scroll.
- Privacy context: the right browser gets `privatebrowsing="true"` in
  a private window and the selected tab's `usercontextid` (Space)
  before insertion, so its frameloader is created with the right
  origin attributes. Private right-addresses are never persisted.
- Fallback kept and labelled honestly: **Two-window tiling** in the
  split surface (and the old profiles slice) arranges two separate
  windows. It is never presented as in-window split.

Proof: `build/windows/split/harness/run-split-harness.sh` drives the
real `oxide.cfg` + `oxide-native.js` in the compiled ESR under Xvfb —
21 assertions (both panes live with correct titles, 696+696 px at
50/50, 418+974 at ratio 0.3, swap, keyboard close, style restore,
state restore, surfaces render). Run 2026-12-26: **all pass**.

## Honest limits (stock ESR, AutoConfig route)

- Address bar, tab strip, find bar, zoom and Shield sheet drive the
  **left** pane only. The right pane has its own header (title, swap,
  pick, close) but no address bar or back/forward UI yet.
- Switching tabs changes the left pane; the right pane stays.
- Right-pane navigations are real history entries in the profile
  (normal window) — same as any tab.
- DevTools/PiP/fullscreen target the selected tab, not the right pane.
- Windows behaviour is unproven until the Windows build exists (fxc
  decision owed); the chrome DOM is platform-independent, but that is
  an expectation, not a test result.

## Fork route (branded recompile): move into the chrome package

When Oxide ships as a branded fork, the same code moves from
AutoConfig into `browser/base/content/` and the pane becomes part of
`browser.xhtml` instead of runtime injection. Ready-to-apply shape:

```xml
<!-- browser/base/content/browser.xhtml, inside <hbox id="browser">,
     immediately after </tabbox> (tabbrowser-tabbox) -->
<html:div id="oxide-split-divider" hidden="true"/>
<html:div id="oxide-split-pane" hidden="true">
  <html:div class="ox-split-head">… swap / pick / close …</html:div>
  <browser id="oxide-split-browser" type="content" remote="true"
           maychangeremoteness="true" flex="1"/>
</html:div>
```

```css
/* browser/themes/shared/browser.css — tabbox is order:5 */
#oxide-split-divider { order: 6; flex: 0 0 6px; cursor: col-resize; }
#oxide-split-pane    { order: 7; display: flex; flex-direction: column;
                       min-width: 0; background: #121214; }
#oxide-split-pane[hidden], #oxide-split-divider[hidden] { display: none; }
```

The JS (`Split` object in `oxide-native.js`) then only toggles
`hidden`, sets the pane flex-grow and loads addresses — identical
logic, no DOM creation. A deeper fork step (not required) would teach
`tabbrowser` itself about a secondary browser so the URL bar could
target either pane; that is a `tabbrowser.js` change and should only
be done with the full tab-strip/identity-box test suite behind it.
