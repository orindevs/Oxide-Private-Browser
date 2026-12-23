import 'gecko_engine.dart';

/// What GeckoView reported under the finger on a long press.
/// Built from the `longpress` event that GeckoEngine.kt sends from
/// `ContentDelegate.onContextMenu`. Empty strings mean "not reported".
enum PageContextType { none, image, video, audio }

class PageContextTarget {
  /// The link under the finger, or '' when there is none.
  final String linkUrl;

  /// The image, video or audio source, or '' when there is none.
  final String srcUrl;

  /// The element's title attribute, or ''.
  final String title;

  /// The image's alt text, or ''.
  final String altText;

  final PageContextType type;

  const PageContextTarget({
    this.linkUrl = '',
    this.srcUrl = '',
    this.title = '',
    this.altText = '',
    this.type = PageContextType.none,
  });

  bool get hasLink => linkUrl.isNotEmpty;

  bool get hasImage => type == PageContextType.image && srcUrl.isNotEmpty;

  /// Video and audio get the media actions (open / save / share).
  bool get hasMedia =>
      (type == PageContextType.video || type == PageContextType.audio) &&
      srcUrl.isNotEmpty;

  /// True when a long press has anything to offer. Plain text and empty
  /// page areas have none: GeckoView's own selection handles those.
  bool get hasActions => hasLink || hasImage || hasMedia;

  /// Builds the target from a native `longpress` event.
  factory PageContextTarget.fromEvent(GeckoPageEvent e) => PageContextTarget(
    linkUrl: e.url ?? '',
    srcUrl: e.src ?? '',
    title: e.title ?? '',
    altText: e.alt ?? '',
    type: switch (e.kind) {
      'image' => PageContextType.image,
      'video' => PageContextType.video,
      'audio' => PageContextType.audio,
      _ => PageContextType.none,
    },
  );
}
