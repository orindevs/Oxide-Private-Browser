# Oxide Tabs (extension slice)

Tab Groups and Sleeping & Inactive tabs in one page
(`tabs.html#groups|#sleeping`), toolbar button `toolbar-tabs.svg`,
id `tabs@oxide.orin`. Complements the Spaces slice (containers);
this slice is about grouping and resting tabs in the current window.

## Wiring (real, not mocked)

- **Tab Groups** — native engine groups: `tabGroups.query/update`
  (rename, Chrome-style colour pill + swatches, collapse/expand),
  `tabs.group({tabIds})` from ticked ungrouped tabs,
  `tabs.ungroup`, sleep-group via `tabs.discard`. Group membership
  comes from each tab's real `groupId`. If the engine build lacks the
  `tabGroups` API, the page says so plainly and still lists tabs.
- **Sleeping tabs** — real `tabs.discard()`; sleeping state is the
  tab's real `discarded` flag. Wake = activate + reload.
- **Inactive tabs** — real `tab.lastAccessed`, oldest first, with
  honest "inactive for" durations. No invented memory figures:
  the page says sleeping tabs use no memory, without fake MB numbers.
- **Auto-sleep** — background alarm every 5 minutes (`alarms`
  permission) discards tabs inactive longer than the chosen threshold
  (15m/30m/1h/3h/never), honouring keep-pinned / keep-playing
  settings in `storage.local` (`sleepSettings`). Active tabs are
  never discarded.
- **Favicons** — real `tab.favIconUrl`; tabs without one (internal
  pages) get a globe or hostname letter tile. Nothing is fetched.
- Live refresh on tab create/update/remove/activate and group events.

## Honest limits

- Current window only (groups are per-window in the engine).
- Discarding a tab is the engine's decision: pinned/audible tabs may
  refuse, and a discarded tab reloads from the network when woken —
  form data on a slept page can be lost, same as Chrome sleeping tabs.
- Auto-sleep checks every 5 minutes, so a tab may sleep up to
  5 minutes after its threshold.
- No drag-and-drop reordering of tabs into groups yet — tick + button.
- Unsigned XPI like the other slices: ESR + sideload only until AMO
  signing / bundled distribution (see `../TEST-REPORT.md`).
