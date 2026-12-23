import 'package:flutter/widgets.dart';

/// True while a full-screen page route (Settings, History, Downloads, …)
/// sits above the browser shell, covering the web page.
/// Background Play uses this: opening Settings over a playing video leaves
/// the video page, so the media notification controls must appear at once,
/// exactly as switching tabs does. Only [PageRoute]s count. Transient
/// partial layers — the overflow menu, bottom sheets, dialogs, the command
/// palette — are not page routes and never cover the page here: the video
/// page is still the foreground page under them, so no notification
/// flickers in and out for a menu.
final ValueNotifier<bool> mediaPageRouteCovered = ValueNotifier<bool>(false);

/// Root-navigator observer feeding [mediaPageRouteCovered]. Registered once
/// on the MaterialApp; the first page route is the shell (or onboarding),
/// so coverage means a second page route above it.
final NavigatorObserver mediaForegroundObserver = _MediaForegroundObserver();

class _MediaForegroundObserver extends NavigatorObserver {
  final List<PageRoute<dynamic>> _pageRoutes = <PageRoute<dynamic>>[];

  void _sync() {
    mediaPageRouteCovered.value = _pageRoutes.length > 1;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) _pageRoutes.add(route);
    _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) _pageRoutes.remove(route);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) _pageRoutes.remove(route);
    _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute is PageRoute<dynamic>) _pageRoutes.remove(oldRoute);
    if (newRoute is PageRoute<dynamic>) _pageRoutes.add(newRoute);
    _sync();
  }
}
