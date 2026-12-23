import '../models/tab_model.dart';

/// Rules for the long-press link menu and Print / Save as PDF. Kept pure so they can be tested.

/// What the long-press link menu offers.
enum LinkAction { openNewTab, openPrivateTab, download, copy, share }

/// Only http and https links get the menu. Other schemes keep the engine default.
bool isMenuLink(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Actions for a long press in a tab of [source] kind.
/// - Open in new tab keeps the kind of the tab (standard, private or onion).
/// - Open in private tab and Download are offered from standard tabs only.
/// Downloads are refused in private and onion tabs, so the menu does not offer them there.
/// - Copy link and Share are always offered.
List<LinkAction> linkActionsFor(TabKind source) {
  final standard = source == TabKind.standard;
  return [
    LinkAction.openNewTab,
    if (standard) LinkAction.openPrivateTab,
    if (standard) LinkAction.download,
    LinkAction.copy,
    LinkAction.share,
  ];
}

/// Why printing is refused, or null when it is allowed.
/// Print / Save as PDF can write the page to disk, so it follows the Save Offline rule: off in private and onion tabs.
String? printRefusal(TabKind source, String url) {
  if (source.isPrivate) {
    return 'Printing is off in private and onion tabs, so nothing is saved to disk.';
  }
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return 'Open a page before printing it.';
  }
  return null;
}
