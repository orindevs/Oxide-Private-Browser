import 'dart:async';
import 'dart:convert';

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/batch_b_logic.dart';
import '../services/platform_service.dart';
import '../widgets/oxide_glass.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';
import '../widgets/coach_marks.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';

/// Reader Mode (extraction, typography). The article comes from the page script
/// (WebViewManager.extractReader). Every block is plain text, rendered as Text, never as HTML.
enum ReaderTheme { dark, sepia, light }

class ReaderBlock {
  const ReaderBlock(this.kind, this.text);
  final String kind; // h = heading, q = quote, c = code, p = paragraph
  final String text;
}

/// A version of the article the site itself declares in the loaded
/// page (AMP / print / feed <link> tags). Never a guessed URL.
class ReaderAlternate {
  const ReaderAlternate(this.kind, this.url);
  final String kind; // amp | print | feed
  final String url;
  String get label => switch (kind) {
    'amp' => 'AMP',
    'print' => 'Print',
    _ => 'RSS',
  };
}

/// A legal access route the page itself offers: a gift/friend link
/// already in the URL, or a library/institution sign-in link.
class ReaderAccessHint {
  const ReaderAccessHint(this.kind, this.url);
  final String kind; // gift | library
  final String url;
}

class ReaderArticle {
  const ReaderArticle({
    required this.title,
    required this.byline,
    required this.host,
    required this.blocks,
    this.gated = false,
    this.alternates = const [],
    this.access = const [],
  });

  final List<ReaderAlternate> alternates;
  final List<ReaderAccessHint> access;

  final String title;
  final String byline;
  final String host;
  final List<ReaderBlock> blocks;

  /// The page showed a subscribe/sign-in gate. Reader only ever shows
  /// text the page loaded, so a site that held the rest back
  /// server-side leaves a partial article; the view says so instead
  /// of presenting a teaser as the full story.
  final bool gated;

  /// Article test for the address-bar Reader icon: several paragraphs and real length,
  /// so a menu or a short landing page does not count.
  bool get looksLikeArticle {
    var paragraphs = 0;
    var chars = 0;
    for (final b in blocks) {
      if (b.kind == 'p') paragraphs++;
      chars += b.text.length;
    }
    return paragraphs >= 3 && chars >= 600;
  }

  /// Total word count across title and article body blocks.
  int get wordCount {
    var count = 0;
    void addWords(String s) {
      final t = s.trim();
      if (t.isNotEmpty) count += t.split(RegExp(r'\s+')).length;
    }

    addWords(title);
    for (final b in blocks) {
      addWords(b.text);
    }
    return count;
  }

  /// Estimated reading time in minutes (at ~220 words per minute, minimum 1).
  int get readingMinutes => (wordCount / 220).ceil().clamp(1, 999);

  /// Section headings in document order with their block index for outline jump.
  List<({int blockIndex, String heading})> get headings => [
    for (var i = 0; i < blocks.length; i++)
      if (blocks[i].kind == 'h') (blockIndex: i, heading: blocks[i].text),
  ];

  /// Serialises back to the page script's JSON shape, for the Reading
  /// List's offline copy. The result never exceeds [maxChars]: trailing
  /// blocks are dropped, and a single oversized block is truncated, so a
  /// long article still saves (as much of it as fits) instead of failing
  /// the size cap and saving nothing. Returns null when nothing fits.
  String? encode({int maxChars = 120000}) {
    String cap(String s, int n) => s.length <= n ? s : s.substring(0, n);
    final head = <String, dynamic>{
      'title': cap(title, 500),
      'byline': cap(byline, 500),
      'host': cap(host, 255),
      if (gated) 'gated': true,
      if (alternates.isNotEmpty)
        'alternates': [
          for (final a in alternates) {'k': a.kind, 'u': cap(a.url, 2000)},
        ],
      if (access.isNotEmpty)
        'access': [
          for (final a in access) {'k': a.kind, 'u': cap(a.url, 2000)},
        ],
    };
    // Fixed overhead: head JSON plus the ,"blocks": wrapper.
    var used = jsonEncode(head).length + 16;
    if (used >= maxChars) return null;
    final kept = <Map<String, String>>[];
    for (final b in blocks) {
      final text = b.text.trim();
      if (text.isEmpty) continue;
      var entry = {'t': b.kind, 'x': text};
      var size = jsonEncode(entry).length + 1; // comma
      if (used + size > maxChars) {
        // Truncate this block to the room left (allowing for JSON
        // escaping inflating it), then stop: later blocks are dropped.
        final room = maxChars - used - 16;
        if (room < 80) break;
        entry = {'t': b.kind, 'x': cap(text, room)};
        size = jsonEncode(entry).length + 1;
        while (size > maxChars - used && entry['x']!.length > 80) {
          final excess = size - (maxChars - used);
          entry = {
            't': b.kind,
            'x': cap(entry['x']!, entry['x']!.length - excess - 8),
          };
          size = jsonEncode(entry).length + 1;
        }
        if (used + size > maxChars) break;
        kept.add(entry);
        used += size;
        break;
      }
      kept.add(entry);
      used += size;
    }
    if (kept.isEmpty) return null;
    final out = jsonEncode({...head, 'blocks': kept});
    return out.length <= maxChars ? out : null;
  }

  /// Parses the page script's JSON. Returns null when the payload is malformed or has no text.
  static ReaderArticle? fromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final list = decoded['blocks'];
      if (list is! List) return null;
      final blocks = <ReaderBlock>[];
      for (final b in list) {
        if (b is! Map) continue;
        final text = '${b['x'] ?? ''}'.trim();
        if (text.isEmpty) continue;
        final kind = '${b['t'] ?? 'p'}';
        blocks.add(
          ReaderBlock(const {'h', 'q', 'c'}.contains(kind) ? kind : 'p', text),
        );
      }
      if (blocks.isEmpty) return null;
      List<ReaderAlternate> alternates() {
        final raw = decoded['alternates'];
        if (raw is! List) return const [];
        return [
          for (final a in raw)
            if (a is Map &&
                const {'amp', 'print', 'feed'}.contains('${a['k']}') &&
                _isHttpUrl('${a['u'] ?? ''}'))
              ReaderAlternate('${a['k']}', '${a['u']}'),
        ];
      }

      List<ReaderAccessHint> access() {
        final raw = decoded['access'];
        if (raw is! List) return const [];
        return [
          for (final a in raw)
            if (a is Map && const {'gift', 'library'}.contains('${a['k']}'))
              ReaderAccessHint(
                '${a['k']}',
                _isHttpUrl('${a['u'] ?? ''}') ? '${a['u']}' : '',
              ),
        ];
      }

      return ReaderArticle(
        title: '${decoded['title'] ?? ''}'.trim(),
        byline: '${decoded['byline'] ?? ''}'.trim(),
        host: '${decoded['host'] ?? ''}'.trim(),
        blocks: blocks,
        gated: decoded['gated'] == true,
        alternates: alternates(),
        access: access(),
      );
    } catch (_) {
      return null;
    }
  }
}

bool _isHttpUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

/// Short gate call-to-action copy ("Create an account to continue
/// reading", "Subscribe…"). Mirrors CTA_RE in the reader scripts.
final RegExp readerCtaPattern = RegExp(
  r'^(subscribe|sign in|log in|create (a |an |your )?account|'
  r'already (a subscriber|subscribed|have an account|a paid subscriber)|'
  r'to continue reading|continue reading (with|by)|'
  r'keep reading (with|by)|start (your )?(free )?trial|'
  r'this article is for subscribers|member-only( story)?|members only|'
  r'read the full (story|article)|join [^ ]+ to read|'
  r'sign up to (read|continue)|this story is for members|'
  r'become a member|get unlimited access|'
  r'you have reached your (free )?article limit)',
  caseSensitive: false,
);

/// Blocks for the readText fallback (reader port unavailable): the
/// raw page text includes any overlay copy, so short gate CTAs are
/// dropped the same way extraction drops them, and [gated] reports
/// whether one was present. Loaded text only; nothing is fetched.
final RegExp _readerGatePhrase = RegExp(
  r'(log in to continue|create (a |an |your )?account to (read|continue)|'
  r'keep reading with a .*trial|subscribe to continue reading|'
  r'member-only story|read the full (story|article)|'
  r'join [^ ]+ to read this story|this story is free to read)',
  caseSensitive: false,
);
final RegExp _readerSkipLink = RegExp(
  r'^skip to (main content|navigation|content|site index)',
  caseSensitive: false,
);

({List<ReaderBlock> blocks, bool gated}) readerFallbackBlocks(String text) {
  final blocks = <ReaderBlock>[];
  var gated = false;
  for (final part in text.split(RegExp(r'\n{2,}'))) {
    final t = part.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Recommended-stories rail below the article (Medium "More from
    // <publication>"): everything after it is other stories. Checked
    // before the length filter: the marker itself is short.
    if (blocks.length >= 3 &&
        RegExp(
          r'^(more from |recommended from |more stories\b)',
          caseSensitive: false,
        ).hasMatch(t)) {
      break;
    }
    // Short gate markers ("Member-only story", "Read the full
    // story") still flag the article as gated.
    if (_readerGatePhrase.hasMatch(t)) gated = true;
    if (t.length < 25) continue;
    // Gate CTA at the start of a block, including merged footer
    // blocks ("Start trial Already a paid subscriber? Sign in
    // © ... Privacy · Terms ...", Substack, seen live).
    if (readerCtaPattern.hasMatch(t) && (t.length < 200 || t.contains('©'))) {
      gated = true;
      continue;
    }
    // innerText merges site chrome into one block of many short
    // lines (Guardian/NYT/Substack header+footer nav, seen live in
    // the emulator 25 Dec 2026). Article prose is long lines; a
    // many-short-lines block is navigation, not the article.
    final lines = part
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final shortLines = lines.where((l) => l.length < 40).length;
    if (_readerSkipLink.hasMatch(t) ||
        (lines.length >= 8 && shortLines >= lines.length * 0.7)) {
      continue;
    }
    blocks.add(ReaderBlock('p', t));
    if (blocks.length >= 400) break;
  }
  return (blocks: blocks, gated: gated);
}

/// Reader column width cap: matters on foldables/tablets and in
/// landscape, where an uncapped line is hard to track. Phone portrait is
/// narrower than every cap, so nothing changes there.
enum ReaderWidth { narrow, standard, wide }

double readerWidthCap(ReaderWidth w) => switch (w) {
  ReaderWidth.narrow => 560,
  ReaderWidth.standard => 680,
  ReaderWidth.wide => 820,
};

String readerWidthLabel(ReaderWidth w) => switch (w) {
  ReaderWidth.narrow => 'Narrow',
  ReaderWidth.standard => 'Standard',
  ReaderWidth.wide => 'Wide',
};

class ReaderPrefs {
  const ReaderPrefs({
    this.fontSize = 18,
    this.theme = ReaderTheme.dark,
    this.ttsRate = 1.0,
    this.width = ReaderWidth.standard,
    this.dyslexiaFriendly = false,
    this.readingRuler = false,
    this.ttsVoiceName = '',
  });

  static const double minSize = 14;
  static const double maxSize = 28;
  static const _kSize = 'reader_font_size_v1';
  static const _kTheme = 'reader_theme_v1';
  static const _kTtsRate = 'reader_tts_rate_v1';
  static const _kWidth = 'reader_width_v1';
  static const _kDyslexia = 'reader_dyslexia_v1';
  static const _kRuler = 'reader_ruler_v1';
  static const _kVoice = 'reader_tts_voice_v1';

  final double fontSize;
  final ReaderTheme theme;

  /// Listen (TTS) speech rate, 0.5–2.0.
  final double ttsRate;
  final ReaderWidth width;

  /// Dyslexia-friendly spacing: wider letter/word spacing and
  /// line height in the bundled sans. No dyslexia font is bundled, so this
  /// is labelled spacing, not a font.
  final bool dyslexiaFriendly;

  /// Reading ruler: a draggable highlight band over the article.
  final bool readingRuler;

  /// Picked Android TTS voice name; '' = engine default.
  final String ttsVoiceName;

  ReaderPrefs copyWith({
    double? fontSize,
    ReaderTheme? theme,
    double? ttsRate,
    ReaderWidth? width,
    bool? dyslexiaFriendly,
    bool? readingRuler,
    String? ttsVoiceName,
  }) => ReaderPrefs(
    fontSize: fontSize ?? this.fontSize,
    theme: theme ?? this.theme,
    ttsRate: ttsRate ?? this.ttsRate,
    width: width ?? this.width,
    dyslexiaFriendly: dyslexiaFriendly ?? this.dyslexiaFriendly,
    readingRuler: readingRuler ?? this.readingRuler,
    ttsVoiceName: ttsVoiceName ?? this.ttsVoiceName,
  );

  static Future<ReaderPrefs> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final size = (prefs.getDouble(_kSize) ?? 18)
          .clamp(minSize, maxSize)
          .toDouble();
      final themeName = prefs.getString(_kTheme);
      final theme = ReaderTheme.values.firstWhere(
        (t) => t.name == themeName,
        orElse: () => ReaderTheme.dark,
      );
      final rate = (prefs.getDouble(_kTtsRate) ?? 1.0)
          .clamp(0.5, 2.0)
          .toDouble();
      final widthName = prefs.getString(_kWidth);
      final width = ReaderWidth.values.firstWhere(
        (w) => w.name == widthName,
        orElse: () => ReaderWidth.standard,
      );
      return ReaderPrefs(
        fontSize: size,
        theme: theme,
        ttsRate: rate,
        width: width,
        dyslexiaFriendly: prefs.getBool(_kDyslexia) ?? false,
        readingRuler: prefs.getBool(_kRuler) ?? false,
        ttsVoiceName: prefs.getString(_kVoice) ?? '',
      );
    } catch (_) {
      return const ReaderPrefs();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kSize, fontSize);
      await prefs.setString(_kTheme, theme.name);
      await prefs.setDouble(_kTtsRate, ttsRate);
      await prefs.setString(_kWidth, width.name);
      await prefs.setBool(_kDyslexia, dyslexiaFriendly);
      await prefs.setBool(_kRuler, readingRuler);
      await prefs.setString(_kVoice, ttsVoiceName);
    } catch (_) {}
  }
}

class _ThemeColors {
  const _ThemeColors(this.background, this.text, this.muted, this.accent);
  final Color background;
  final Color text;
  final Color muted;
  final Color accent;
}

_ThemeColors _colorsFor(ReaderTheme t) {
  switch (t) {
    case ReaderTheme.sepia:
      return const _ThemeColors(
        Color(0xFFF4ECD8),
        Color(0xFF3B2F22),
        Color(0xFF7A6A55),
        Color(0xFF8A5A2B),
      );
    case ReaderTheme.light:
      return const _ThemeColors(
        Color(0xFFFFFFFF),
        Color(0xFF111114),
        Color(0xFF6B6B73),
        Color(0xFF1F5FBF),
      );
    case ReaderTheme.dark:
      return _ThemeColors(
        Color(0xFF121214),
        Color(0xFFE2E2E6),
        Color(0xFF8E8E96),
        OxideColors.accentPrimary,
      );
  }
}

/// Reader body. [article] null with [failed] true shows the fallback message.
/// Stateful so block keys and the fallback scroll controller stay stable across
/// rebuilds instead of being recreated in build, which orphaned the outline's keys.
class ReaderView extends StatefulWidget {
  const ReaderView({
    super.key,
    required this.article,
    required this.loading,
    required this.fallbackTitle,
    required this.fallbackHost,
    required this.prefs,
    required this.onPrefsChanged,
    required this.onBackToPage,
    this.scrollController,
    this.backLabel = 'Back to page',
    this.onOpenUrl,
    this.onClearSiteData,
  });

  /// Opens a site-declared alternate / library link in the tab.
  /// Null on offline copies (nothing to navigate).
  final ValueChanged<String>? onOpenUrl;

  /// Clears this site's cookies + site data and reloads (fresh free
  /// preview where the site allows one). Null in Private/Tor and on
  /// offline copies; the caller confirms before clearing.
  final VoidCallback? onClearSiteData;

  final ReaderArticle? article;
  final bool loading;
  final String fallbackTitle;
  final String fallbackHost;
  final ReaderPrefs prefs;
  final ValueChanged<ReaderPrefs> onPrefsChanged;
  final VoidCallback onBackToPage;
  final ScrollController? scrollController;

  /// Label for the back action: "Back to page" over a live tab, or
  /// "Back to list" for a Reading List offline copy.
  final String backLabel;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  ScrollController? _ownController;
  ReaderArticle? _keysFor;
  Map<int, GlobalKey> _blockKeys = const {};

  // Listen (Reader TTS): Android TextToSpeech via PlatformService.
  String _ttsState = 'idle'; // idle | playing | paused
  int _ttsIndex = 0;
  List<TtsChunk> _ttsChunks = const [];
  StreamSubscription<Map<String, dynamic>>? _ttsSub;
  bool _ttsNoteShown = false;
  double _rulerFraction = 0.42; // reading-ruler band centre, 0.1 of height

  ScrollController get _controller =>
      widget.scrollController ?? (_ownController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    PlatformService.instance.listenForNativeCalls();
    _ttsSub = PlatformService.instance.ttsState.listen((event) {
      if (!mounted || _ttsState == 'idle') return;
      final state = '${event['state'] ?? ''}';
      setState(() {
        _ttsIndex = (event['index'] as num?)?.toInt() ?? _ttsIndex;
        switch (state) {
          case 'playing':
            _ttsState = 'playing';
          case 'paused':
            _ttsState = 'paused';
          case 'done':
          case 'stopped':
            _ttsState = 'idle';
            _ttsIndex = 0;
          case 'error':
            _ttsState = 'idle';
            _ttsIndex = 0;
            OxideToast.show(
              context,
              'Text-to-speech is not available on this phone.',
            );
        }
      });
    });
  }

  @override
  void didUpdateWidget(ReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A new article (or leaving Reader) stops the old narration.
    if (!identical(oldWidget.article, widget.article) && _ttsState != 'idle') {
      _stopTts();
    }
  }

  @override
  void dispose() {
    if (_ttsState != 'idle') PlatformService.instance.ttsStop();
    _ttsSub?.cancel();
    _ownController?.dispose();
    super.dispose();
  }

  Future<void> _startTts() async {
    final art = widget.article;
    if (art == null) return;
    final chunks = readerTtsChunks(
      title: art.title.isEmpty ? widget.fallbackTitle : art.title,
      blocks: [for (final b in art.blocks) (kind: b.kind, text: b.text)],
    );
    if (chunks.isEmpty) {
      OxideToast.show(context, 'Nothing to read aloud here.');
      return;
    }
    if (!_ttsNoteShown) {
      _ttsNoteShown = true;
      OxideToast.show(
        context,
        'Listening uses your phone\'s voice service, which may process '
        'text in its own cloud.',
      );
    }
    setState(() {
      _ttsChunks = chunks;
      _ttsIndex = 0;
      _ttsState = 'playing';
    });
    final res = await PlatformService.instance.ttsSpeak(
      [for (final c in chunks) c.text],
      widget.prefs.ttsRate,
      voiceName: widget.prefs.ttsVoiceName.isEmpty
          ? null
          : widget.prefs.ttsVoiceName,
    );
    if (!mounted) return;
    if (res['ok'] != true) {
      setState(() => _ttsState = 'idle');
      OxideToast.show(
        context,
        'Text-to-speech is not available on this phone.',
      );
    }
  }

  void _stopTts() {
    PlatformService.instance.ttsStop();
    if (mounted) {
      setState(() {
        _ttsState = 'idle';
        _ttsIndex = 0;
      });
    }
  }

  int? get _ttsBlockIndex =>
      _ttsState != 'idle' && _ttsIndex < _ttsChunks.length
      ? _ttsChunks[_ttsIndex].blockIndex
      : null;

  Widget _ttsControls(_ThemeColors c) {
    final playing = _ttsState == 'playing';
    final paused = _ttsState == 'paused';
    final rateLabel =
        '${widget.prefs.ttsRate.toStringAsFixed(widget.prefs.ttsRate % 1 == 0 ? 0 : 2)}×';
    Widget btn(String icon, String label, VoidCallback onTap) =>
        TextButton.icon(
          onPressed: onTap,
          icon: OxideIcon(icon, size: 16, color: c.accent),
          label: Text(
            label.tr,
            style: TextStyle(
              color: c.accent,
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            minimumSize: const Size(44, 44),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
        );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 2,
      children: [
        if (!playing && !paused)
          btn('volume', 'Listen', _startTts)
        else ...[
          if (playing)
            btn('pause', 'Pause', () => PlatformService.instance.ttsPause())
          else
            btn('play', 'Resume', () async {
              setState(() => _ttsState = 'playing');
              final res = await PlatformService.instance.ttsResume();
              if (res['ok'] != true && mounted) _startTts();
            }),
          btn('stop', 'Stop', _stopTts),
          Text(
            '${_ttsIndex + 1}/${_ttsChunks.length}',
            style: TextStyle(
              color: c.muted,
              fontFamily: OxideTypography.ui,
              fontSize: 12,
            ),
          ),
        ],
        TextButton(
          onPressed: () {
            const rates = [0.75, 1.0, 1.25, 1.5, 2.0];
            final next = rates.firstWhere(
              (r) => r > widget.prefs.ttsRate + 0.01,
              orElse: () => rates.first,
            );
            widget.onPrefsChanged(widget.prefs.copyWith(ttsRate: next));
            PlatformService.instance.ttsSetRate(next);
          },
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            minimumSize: const Size(44, 44),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          child: Text(
            rateLabel,
            style: TextStyle(
              color: c.muted,
              fontFamily: OxideTypography.ui,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        btn(
          'volume',
          widget.prefs.ttsVoiceName.isEmpty ? 'Voice' : 'Voice ✓',
          () => _pickVoice(c),
        ),
      ],
    );
  }

  /// TTS voice picker: lists the phone engine's voices, marking
  /// network voices so one is never picked unknowingly. Default = engine's
  /// own choice. Applies from the next Listen.
  Future<void> _pickVoice(_ThemeColors c) async {
    final res = await PlatformService.instance.ttsVoices();
    if (!mounted) return;
    final raw = res['voices'];
    final voices = <({String name, String locale, bool network})>[
      if (raw is List)
        for (final v in raw)
          if (v is Map && v['name'] is String)
            (
              name: v['name'] as String,
              locale: '${v['locale'] ?? ''}',
              network: v['network'] == true,
            ),
    ];
    if (voices.isEmpty) {
      OxideToast.show(context, 'No speech voices found on this phone.');
      return;
    }
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: c.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          children: [
            Center(child: OxideSheetDragHandle(onDismiss: () => Navigator.of(ctx).pop())),
            Text(
              'Listen voice'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              ('Voices come from your phone\'s voice service. '
                      'Online voices may send text to that service\'s cloud.')
                  .tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                color: c.muted,
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                'Default voice'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 14,
                  color: c.text,
                ),
              ),
              trailing: widget.prefs.ttsVoiceName.isEmpty
                  ? OxideIcon('check', size: 18, color: c.accent)
                  : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
            for (final v in voices)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  v.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: c.text,
                  ),
                ),
                subtitle: Text(
                  v.network ? '{0} · network voice'.trf([v.locale]) : v.locale,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    color: v.network ? c.accent : c.muted,
                  ),
                ),
                trailing: widget.prefs.ttsVoiceName == v.name
                    ? OxideIcon('check', size: 18, color: c.accent)
                    : null,
                onTap: () => Navigator.pop(ctx, v.name),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    widget.onPrefsChanged(widget.prefs.copyWith(ttsVoiceName: chosen));
  }

  /// One stable key per block for the current article. Keys for every block, not
  /// just headings, let the outline jump tell which blocks are built and which way to move.
  Map<int, GlobalKey> _keysForArticle(ReaderArticle? art) {
    if (!identical(_keysFor, art)) {
      _keysFor = art;
      _blockKeys = {
        if (art != null)
          for (var i = 0; i < art.blocks.length; i++) i: GlobalKey(),
      };
    }
    return _blockKeys;
  }

  @override
  Widget build(BuildContext context) {
    final c = _colorsFor(widget.prefs.theme);
    final size = widget.prefs.fontSize;
    final art = widget.article;
    final headings = art?.headings ?? const [];
    final headingKeys = _keysForArticle(art);
    final metaParts = <String>[
      if (art != null && art.byline.isNotEmpty) art.byline,
      if (art != null) (art.host.isEmpty ? widget.fallbackHost : art.host),
      if (art != null)
        '${art.wordCount} words · ~${art.readingMinutes} min read',
    ];
    return ColoredBox(
      color: c.background,
      child: widget.loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : art == null
          ? _fallback(c)
          : Stack(
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: readerWidthCap(widget.prefs.width),
                    ),
                    child: ListView(
                      controller: _controller,
                      padding: const EdgeInsets.fromLTRB(22, 24, 22, 140),
                      children: [
                        _chip(context, c, headings, headingKeys),
                        const SizedBox(height: 16),
                        SelectableText(
                          art.title.isEmpty ? widget.fallbackTitle : art.title,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: size + 12,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                            color: c.text,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          metaParts.join('  ·  '),
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 12,
                            color: c.muted,
                          ),
                        ),
                        if (art.gated) ...[
                          const SizedBox(height: 12),
                          _gatedCard(c, art),
                        ],
                        const SizedBox(height: 10),
                        _ttsControls(c),
                        const SizedBox(height: 12),
                        Divider(color: c.muted.withValues(alpha: 0.3)),
                        const SizedBox(height: 18),
                        for (var i = 0; i < art.blocks.length; i++)
                          _block(
                            art.blocks[i],
                            c,
                            size,
                            key: headingKeys[i],
                            highlighted: _ttsBlockIndex == i,
                          ),
                        const SizedBox(height: 12),
                        _settingsRow(c),
                      ],
                    ),
                  ),
                ),
                if (widget.prefs.readingRuler) _readingRuler(c),
                const CoachMarkOverlay(
                  surface: 'reader',
                  steps: kReaderCoachSteps,
                  bottomInset: 110,
                ),
              ],
            ),
    );
  }

  /// Gated-article card: honest note plus the legal routes the site
  /// itself offers — its AMP/print/feed version, a gift/friend link
  /// already in the URL, library sign-in, or clearing site data for
  /// a fresh free preview. Nothing here fetches an unlocked copy.
  Widget _gatedCard(_ThemeColors c, ReaderArticle art) {
    final gift = art.access.any((a) => a.kind == 'gift');
    final library = art.access
        .where((a) => a.kind == 'library' && a.url.isNotEmpty)
        .firstOrNull;
    Widget action(String icon, String label, VoidCallback onTap) =>
        OutlinedButton.icon(
          onPressed: onTap,
          icon: OxideIcon(icon, size: 15, color: c.accent),
          label: Text(
            label,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.accent,
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: c.accent.withValues(alpha: 0.55)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            minimumSize: const Size(0, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.muted.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.muted.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This page showed a subscribe or sign-in prompt. '
                    'Reader Mode shows only the article text the '
                    'page loaded; anything the site held back '
                    'will not be here.'
                .tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 12.5,
              height: 1.45,
              color: c.muted,
            ),
          ),
          if (gift) ...[
            const SizedBox(height: 8),
            Text(
              'This looks like a gift link. The full article should '
                      'open on the page itself.'
                  .tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12.5,
                height: 1.45,
                color: c.text,
              ),
            ),
          ],
          if ((widget.onOpenUrl != null &&
                  (art.alternates.isNotEmpty || library != null)) ||
              widget.onClearSiteData != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onOpenUrl != null)
                  for (final alt in art.alternates)
                    action(
                      alt.kind == 'print' ? 'print' : 'external_link',
                      alt.label,
                      () => widget.onOpenUrl!(alt.url),
                    ),
                if (widget.onOpenUrl != null && library != null)
                  action(
                    'reader',
                    'Library sign-in'.tr,
                    () => widget.onOpenUrl!(library.url),
                  ),
                if (widget.onClearSiteData != null)
                  action(
                    'trash',
                    'Clear site data'.tr,
                    widget.onClearSiteData!,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Reading ruler: dims above/below a clear band; drag the
  /// handle (or the band edge) to move it. The dim layers ignore touches
  /// so scrolling/selection still work through them.
  Widget _readingRuler(_ThemeColors c) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final h = constraints.maxHeight;
        const band = 64.0;
        final centre = (_rulerFraction * h).clamp(band / 2, h - band / 2);
        final top = centre - band / 2;
        Widget dim(double height) => IgnorePointer(
          child: Container(
            height: height,
            color: c.background.withValues(alpha: 0.62),
          ),
        );
        return Stack(
          children: [
            Positioned(top: 0, left: 0, right: 0, child: dim(top)),
            Positioned(
              top: top + band,
              left: 0,
              right: 0,
              child: dim(h - top - band),
            ),
            Positioned(
              top: top,
              left: 0,
              right: 0,
              height: band,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.symmetric(
                      horizontal: BorderSide(
                        color: c.accent.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: centre - 22,
              right: 6,
              child: GestureDetector(
                key: const ValueKey('reader-ruler-handle'),
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate: (d) => setState(() {
                  _rulerFraction = ((_rulerFraction * h + d.delta.dy) / h)
                      .clamp(0.0, 1.0);
                }),
                child: Container(
                  width: 34,
                  height: 44,
                  decoration: BoxDecoration(
                    color: c.accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.accent.withValues(alpha: 0.55)),
                  ),
                  child: OxideIcon('move_vertical', size: 18, color: c.accent),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _chip(
    BuildContext context,
    _ThemeColors c,
    List<({int blockIndex, String heading})> headings,
    Map<int, GlobalKey> headingKeys,
  ) =>
      // Wrap, not Row, so on narrow screens / large fonts the buttons flow onto a
      // second line instead of overflowing and clipping "Back to page".
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: c.accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              'READER MODE'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: c.accent,
                letterSpacing: 1.0,
              ),
            ),
          ),
          if (headings.isNotEmpty)
            TextButton(
              onPressed: () => _showOutline(context, c, headings, headingKeys),
              child: Text(
                'Outline (${headings.length})',
                style: TextStyle(
                  color: c.muted,
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                ),
              ),
            ),
          TextButton(
            onPressed: () {
              if (_ttsState != 'idle') _stopTts();
              widget.onBackToPage();
            },
            child: Text(
              widget.backLabel,
              style: TextStyle(
                color: c.accent,
                fontFamily: OxideTypography.ui,
                fontSize: 13,
              ),
            ),
          ),
        ],
      );

  Future<void> _showOutline(
    BuildContext context,
    _ThemeColors c,
    List<({int blockIndex, String heading})> headings,
    Map<int, GlobalKey> headingKeys,
  ) async {
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: c.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          children: [
            Center(child: OxideSheetDragHandle(onDismiss: () => Navigator.of(ctx).pop())),
            Text(
              'Article Outline'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 8),
            for (final h in headings)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  h.heading,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: c.text,
                  ),
                ),
                onTap: () => Navigator.pop(ctx, h.blockIndex),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await _jumpToBlock(chosen);
  }

  /// Scrolls to a block even when it is far off-screen and not built yet (the lazy
  /// ListView only builds the viewport plus cache extent, so the heading's key has no
  /// context and ensureVisible alone silently did nothing). First jump to an offset
  /// estimated from the share of article text before the block, then refine using which
  /// blocks are actually built, and finish with ensureVisible once the target exists.
  Future<void> _jumpToBlock(int chosen) async {
    final art = widget.article;
    if (art == null || art.blocks.isEmpty) return;
    Future<bool> reveal() async {
      final ctx = _blockKeys[chosen]?.currentContext;
      if (ctx == null || !ctx.mounted) return false;
      await Scrollable.ensureVisible(
        ctx,
        alignment: 0.02,
        duration: OxideMotion.dIn(context, const Duration(milliseconds: 240)),
        curve: Curves.easeOutCubic,
      );
      return true;
    }

    if (await reveal()) return;
    if (!_controller.hasClients) return;
    var totalChars = 0;
    var beforeChars = 0;
    for (var i = 0; i < art.blocks.length; i++) {
      totalChars += art.blocks[i].text.length;
      if (i < chosen) beforeChars += art.blocks[i].text.length;
    }
    final fraction = totalChars == 0
        ? chosen / art.blocks.length
        : beforeChars / totalChars;
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!mounted || !_controller.hasClients) return;
      final pos = _controller.position;
      final double target;
      if (attempt == 0) {
        target = fraction * pos.maxScrollExtent;
      } else {
        final built = [
          for (final e in _blockKeys.entries)
            if (e.value.currentContext != null) e.key,
        ];
        if (built.isEmpty) return;
        built.sort();
        // Move by roughly the unbuilt gap's share of the whole scroll extent.
        final gap = chosen > built.last
            ? chosen - built.last
            : chosen - built.first;
        if (gap == 0) return;
        target = pos.pixels + gap / art.blocks.length * pos.maxScrollExtent;
      }
      final clamped = target
          .clamp(pos.minScrollExtent, pos.maxScrollExtent)
          .toDouble();
      if ((clamped - pos.pixels).abs() < 1 && attempt > 0) break;
      _controller.jumpTo(clamped);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      if (await reveal()) return;
    }
  }

  Widget _block(
    ReaderBlock b,
    _ThemeColors c,
    double size, {
    Key? key,
    bool highlighted = false,
  }) {
    final inner = _blockInner(b, c, size);
    if (!highlighted) return KeyedSubtree(key: key, child: inner);
    // The block being read aloud (Listen) gets a soft accent wash.
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
      decoration: BoxDecoration(
        color: c.accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: inner,
    );
  }

  /// Body text style; dyslexia-friendly mode widens letter/word spacing
  /// and line height (no dyslexia font is bundled — spacing only).
  TextStyle _bodyStyle(_ThemeColors c, double size, {bool italic = false}) {
    final d = widget.prefs.dyslexiaFriendly;
    return TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: size,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      height: d ? 1.95 : 1.7,
      letterSpacing: d ? 0.7 : 0,
      wordSpacing: d ? 2.5 : 0,
      color: italic ? c.muted : c.text,
    );
  }

  Widget _blockInner(ReaderBlock b, _ThemeColors c, double size) {
    switch (b.kind) {
      case 'h':
        return Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 12),
          child: SelectableText(
            b.text,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: size + 4,
              fontWeight: FontWeight.w700,
              height: 1.3,
              color: c.text,
            ),
          ),
        );
      case 'q':
        return Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.only(left: 14),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: c.accent, width: 3)),
          ),
          child: SelectableText(
            b.text,
            style: _bodyStyle(c, size, italic: true),
          ),
        );
      case 'c':
        return Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.muted.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            b.text,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: size - 3,
              height: 1.5,
              color: c.text,
            ),
          ),
        );
      default:
        return Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: SelectableText(b.text, style: _bodyStyle(c, size)),
        );
    }
  }

  Widget _settingsRow(_ThemeColors c) {
    Widget themeChip(ReaderTheme t, String label) {
      final active = widget.prefs.theme == t;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label.tr),
          selected: active,
          onSelected: (_) =>
              widget.onPrefsChanged(widget.prefs.copyWith(theme: t)),
        ),
      );
    }

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          onPressed: widget.prefs.fontSize <= ReaderPrefs.minSize
              ? null
              : () => widget.onPrefsChanged(
                  widget.prefs.copyWith(fontSize: widget.prefs.fontSize - 2),
                ),
          child: Text(
            'A-'.tr,
            style: TextStyle(
              color: c.text,
              fontFamily: OxideTypography.ui,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Text(
          '${widget.prefs.fontSize.round()} px',
          style: TextStyle(
            color: c.muted,
            fontFamily: OxideTypography.ui,
            fontSize: 12,
          ),
        ),
        TextButton(
          onPressed: widget.prefs.fontSize >= ReaderPrefs.maxSize
              ? null
              : () => widget.onPrefsChanged(
                  widget.prefs.copyWith(fontSize: widget.prefs.fontSize + 2),
                ),
          child: Text(
            'A+'.tr,
            style: TextStyle(
              color: c.text,
              fontFamily: OxideTypography.ui,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        themeChip(ReaderTheme.dark, 'Dark'),
        themeChip(ReaderTheme.sepia, 'Sepia'),
        themeChip(ReaderTheme.light, 'Light'),
        const SizedBox(width: 8),
        // Width cap cycles Narrow → Standard → Wide (foldable/tablet).
        ChoiceChip(
          label: Text('Width: ${readerWidthLabel(widget.prefs.width)}'),
          selected: widget.prefs.width != ReaderWidth.standard,
          onSelected: (_) {
            final next =
                ReaderWidth.values[(widget.prefs.width.index + 1) %
                    ReaderWidth.values.length];
            widget.onPrefsChanged(widget.prefs.copyWith(width: next));
          },
        ),
        const SizedBox(width: 8),
        ChoiceChip(
          label: Text('Dyslexia spacing'.tr),
          selected: widget.prefs.dyslexiaFriendly,
          onSelected: (v) =>
              widget.onPrefsChanged(widget.prefs.copyWith(dyslexiaFriendly: v)),
        ),
        const SizedBox(width: 8),
        ChoiceChip(
          label: Text('Reading ruler'.tr),
          selected: widget.prefs.readingRuler,
          onSelected: (v) =>
              widget.onPrefsChanged(widget.prefs.copyWith(readingRuler: v)),
        ),
      ],
    );
  }

  Widget _fallback(_ThemeColors c) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'No article found on this page'.tr,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: c.text,
              fontFamily: OxideTypography.ui,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Reader Mode works on articles. Try it on a news story or a blog post.'
                .tr,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: c.muted,
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: widget.onBackToPage,
            child: Text(widget.backLabel),
          ),
        ],
      ),
    ),
  );
}

/// Reading List offline article: renders the extracted article stored
/// with the saved item. No page is loaded and nothing is fetched, so it
/// works with no connection. [onOpenOriginal] (when given) leaves for
/// the live page; the caller owns tab creation and navigation.
class OfflineReaderScreen extends StatefulWidget {
  const OfflineReaderScreen({
    super.key,
    required this.article,
    required this.fallbackTitle,
    required this.fallbackHost,
    this.onOpenOriginal,
  });

  final ReaderArticle article;
  final String fallbackTitle;
  final String fallbackHost;
  final VoidCallback? onOpenOriginal;

  @override
  State<OfflineReaderScreen> createState() => _OfflineReaderScreenState();
}

class _OfflineReaderScreenState extends State<OfflineReaderScreen> {
  ReaderPrefs _prefs = const ReaderPrefs();

  @override
  void initState() {
    super.initState();
    ReaderPrefs.load().then((p) {
      if (mounted) setState(() => _prefs = p);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _colorsFor(_prefs.theme);
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Back to Reading List'.tr,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: OxideIcon('back', color: c.text),
                ),
                Expanded(
                  child: Text(
                    'Saved offline'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.muted,
                    ),
                  ),
                ),
                if (widget.onOpenOriginal != null)
                  IconButton(
                    tooltip: 'Open original page'.tr,
                    onPressed: widget.onOpenOriginal,
                    icon: OxideIcon('external_link', size: 20, color: c.text),
                  ),
              ],
            ),
            Expanded(
              child: ReaderView(
                article: widget.article,
                loading: false,
                fallbackTitle: widget.fallbackTitle,
                fallbackHost: widget.fallbackHost,
                prefs: _prefs,
                backLabel: 'Back to list',
                onPrefsChanged: (p) {
                  setState(() => _prefs = p);
                  p.save();
                },
                onBackToPage: () => Navigator.of(context).maybePop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
