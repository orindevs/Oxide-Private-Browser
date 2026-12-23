/// Keyboard shortcuts for phones and tablets with a physical keyboard.
enum BrowserKeyAction {
  newTab,
  newPrivateTab,
  closeTab,
  focusAddress,
  reload,
  commandPalette,
}

/// Maps a key press to a browser action. [key] is the key label (for example "T").
/// Control is required. Shift is only used for Ctrl+Shift+N (new private tab).
/// Ctrl/Cmd+K opens the command palette (Cmd counts for K only, so the
/// existing Ctrl shortcuts keep their exact meaning).
BrowserKeyAction? browserKeyAction(
  String key, {
  required bool ctrl,
  required bool shift,
  bool meta = false,
}) {
  final k = key.toLowerCase();
  if (!shift && k == 'k' && (ctrl || meta)) {
    return BrowserKeyAction.commandPalette;
  }
  if (!ctrl) return null;
  if (shift) return k == 'n' ? BrowserKeyAction.newPrivateTab : null;
  return switch (k) {
    't' => BrowserKeyAction.newTab,
    'w' => BrowserKeyAction.closeTab,
    'l' => BrowserKeyAction.focusAddress,
    'r' => BrowserKeyAction.reload,
    _ => null,
  };
}
