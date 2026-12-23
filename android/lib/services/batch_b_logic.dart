// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

/// Pure logic: Reader TTS chunking, full-page screenshot
/// planning, QR capacity, and fingerprint self-test evaluation.
/// Kept free of platform calls so it is unit-testable.

/// One utterance for Android TextToSpeech, tied to a Reader block index
/// (1 for the title) so the UI can highlight what is being read.
class TtsChunk {
  const TtsChunk(this.text, this.blockIndex);
  final String text;
  final int blockIndex;
}

/// Android's TextToSpeech.getMaxSpeechInputLength() is 4000 on current
/// versions; stay well under it.
const int kTtsMaxChunkChars = 1200;

/// Splits [text] into speakable chunks on sentence boundaries where
/// possible, never exceeding [maxChars] and never dropping words.
List<String> splitForTts(String text, {int maxChars = kTtsMaxChunkChars}) {
  final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return const [];
  if (clean.length <= maxChars) return [clean];
  final chunks = <String>[];
  var rest = clean;
  while (rest.length > maxChars) {
    final window = rest.substring(0, maxChars);
    var cut = -1;
    // Prefer the last sentence end in the window, then clause, then space.
    for (final pattern in [RegExp(r'[.!?…]\s'), RegExp(r'[,;:]\s')]) {
      for (final m in pattern.allMatches(window)) {
        if (m.start > maxChars ~/ 3) cut = m.end;
      }
      if (cut > 0) break;
    }
    if (cut <= 0) cut = window.lastIndexOf(' ');
    if (cut <= 0) cut = maxChars; // one very long word: hard split
    chunks.add(rest.substring(0, cut).trim());
    rest = rest.substring(cut).trim();
  }
  if (rest.isNotEmpty) chunks.add(rest);
  return chunks.where((c) => c.isNotEmpty).toList();
}

/// Builds the utterance list for a Reader article: title first, then each
/// block. Code blocks are skipped (reading code aloud helps nobody).
List<TtsChunk> readerTtsChunks({
  required String title,
  required List<({String kind, String text})> blocks,
}) {
  final out = <TtsChunk>[];
  for (final c in splitForTts(title)) {
    out.add(TtsChunk(c, -1));
  }
  for (var i = 0; i < blocks.length; i++) {
    if (blocks[i].kind == 'c') continue;
    for (final c in splitForTts(blocks[i].text)) {
      out.add(TtsChunk(c, i));
    }
  }
  return out;
}

/// Scroll offsets (CSS px) for a stitched full-page screenshot, plus
/// whether the page had to be truncated to the caps. The native side
/// mirrors these caps; this is the tested specification of them.
({List<int> offsets, bool truncated}) screenshotPlan({
  required int pageHeightCss,
  required int viewportCss,
  int maxShots = 30,
  int maxHeightCss = 30000,
}) {
  if (viewportCss <= 0 || pageHeightCss <= viewportCss) {
    return (offsets: const [0], truncated: false);
  }
  final cappedHeight = pageHeightCss > maxHeightCss
      ? maxHeightCss
      : pageHeightCss;
  final offsets = <int>[];
  var y = 0;
  while (y + viewportCss < cappedHeight && offsets.length < maxShots - 1) {
    offsets.add(y);
    y += viewportCss;
  }
  offsets.add(cappedHeight - viewportCss);
  return (
    offsets: offsets,
    truncated: pageHeightCss > maxHeightCss || offsets.length >= maxShots,
  );
}

/// QR codes top out around 2,953 bytes (version 40, low correction);
/// qr_flutter auto-version fails well before that for long URLs, so the
/// share sheet uses this conservative bound for its fallback message.
bool qrCanEncode(String data) => data.isNotEmpty && data.length <= 2000;

enum FpVerdict { protected, exposed, info }

class FpResult {
  const FpResult(this.name, this.value, this.verdict, this.note);
  final String name;
  final String value;
  final FpVerdict verdict;
  final String note;
}

/// Evaluates an identity probe (values as strings from the page script)
/// against what Identity Shield should produce. A surface whose
/// protection is off is reported as info, not as a failure.
List<FpResult> evaluateFingerprintProbe(
  Map<String, String> v, {
  required bool master,
  required bool canvas,
  required bool webgl,
  required bool fonts,
  required bool hardware,
  required bool timezoneUtc,
  bool deviceModel = false,
  String expectedUserAgent = '',
  String expectedRenderer = '',
  String expectedVendor = '',
  int expectedCores = 4,
  int expectedMemoryGb = 4,
  bool screen = false,
  String expectedScreen = '',
  bool language = false,
  String expectedLanguage = '',
  bool battery = false,
  bool hideExtensions = false,
  bool navigatorDetails = false,
  bool mediaDevices = false,
  bool speechVoices = false,
}) {
  String get(String k) => (v[k] ?? '').trim();
  final out = <FpResult>[];

  FpResult judged(
    String name,
    String value,
    bool protectionOn,
    bool ok,
    String okNote,
    String badNote,
  ) => FpResult(
    name,
    value.isEmpty ? '—' : value,
    !master || !protectionOn
        ? FpVerdict.info
        : (ok ? FpVerdict.protected : FpVerdict.exposed),
    !master
        ? 'Identity Shield is off.'
        : !protectionOn
        ? 'This protection is off in settings.'
        : (ok ? okNote : badNote),
  );

  final hash1 = get('canvasHash');
  final hash2 = get('canvasHashRepeat');
  out.add(
    judged(
      'Canvas readback',
      hash1,
      canvas,
      hash1.isNotEmpty && hash1 == hash2,
      'Noised, and stable within the page so it cannot be averaged out. '
          'It changes on the next load.',
      'Repeated reads differ or returned nothing; noise may not be applied.',
    ),
  );
  final renderer = get('webglRenderer');
  out.add(
    judged(
      'WebGL renderer',
      renderer,
      webgl,
      expectedRenderer.isNotEmpty
          ? renderer == expectedRenderer
          : renderer.isNotEmpty && !renderer.contains('Intel'),
      'Matches the chosen phone.',
      'Real GPU renderer is visible to sites.',
    ),
  );
  out.add(
    judged(
      'WebGL vendor',
      get('webglVendor'),
      webgl,
      expectedVendor.isNotEmpty
          ? get('webglVendor') == expectedVendor
          : get('webglVendor').contains('Google Inc.'),
      'Matches the chosen phone.',
      'Real GPU vendor is visible to sites.',
    ),
  );
  out.add(
    judged(
      'CPU cores (hardwareConcurrency)',
      get('hardwareConcurrency'),
      hardware,
      get('hardwareConcurrency') == '$expectedCores',
      'Matches the chosen phone.',
      'Real core count is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Device memory',
      get('deviceMemory'),
      hardware,
      get('deviceMemory').isEmpty || get('deviceMemory') == '$expectedMemoryGb',
      'Hidden, or matches the chosen phone.',
      'Real memory class is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Font enumeration',
      get('fonts'),
      fonts,
      get('fonts').contains('hidden'),
      'Non-standard fonts report as unavailable.',
      'Installed fonts can be probed.',
    ),
  );
  out.add(
    judged(
      'Timezone',
      get('timezone'),
      timezoneUtc,
      get('timezone') == 'UTC',
      'Reported as UTC.',
      'Your real timezone is visible (normal outside onion/Strict).',
    ),
  );
  out.add(
    judged(
      'Browser identity',
      get('userAgent'),
      deviceModel,
      expectedUserAgent.isNotEmpty && get('userAgent') == expectedUserAgent,
      'The chosen phone identity is sent to sites.',
      'The real browser identity is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Screen',
      get('screen'),
      screen,
      expectedScreen.isNotEmpty && get('screen') == expectedScreen,
      'Reported screen matches the chosen phone.',
      'Your real screen size is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Languages',
      get('languages'),
      language,
      expectedLanguage.isNotEmpty &&
          get('languages').split(',').first.trim() == expectedLanguage,
      'Sites see the chosen language.',
      'Your language list is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Battery',
      get('battery'),
      battery,
      get('battery').isEmpty || get('battery') == '100%, charging',
      'Battery level is hidden from sites.',
      'Your real battery level is visible to sites.',
    ),
  );
  out.add(
    judged(
      'Extensions visible',
      get('extensionResources'),
      hideExtensions,
      get('extensionResources') == '0',
      'No extension addresses in page timing.',
      'Extension addresses can be seen by the page.',
    ),
  );
  out.add(
    judged(
      'Platform & plugins',
      '${get('platform')} · ${get('plugins')} plugins',
      navigatorDetails,
      get('plugins') == '0' && get('platform').isNotEmpty,
      'Common phone values, no plugins.',
      'Real platform or plugin details are visible.',
    ),
  );
  out.add(
    judged(
      'Camera & microphone list',
      get('mediaDevices'),
      mediaDevices,
      get('mediaDevices').isNotEmpty && !get('mediaDevices').contains('('),
      'One generic camera, microphone and speaker.',
      'Real device names may be visible.',
    ),
  );
  out.add(
    judged(
      'Speech voices',
      get('voices'),
      speechVoices,
      get('voices') == '1',
      'One generic voice.',
      'Your installed voices can be listed.',
    ),
  );
  // Surfaces Oxide never mocks: honest info rows.
  for (final (name, key, note) in [
    ('Touch points', 'touchPoints', 'Touch support is visible to sites.'),
    (
      'Audio sample rate',
      'audioSampleRate',
      'Audio is noised, but the sample rate itself is visible.',
    ),
    ('Do Not Track', 'doNotTrack', 'Header value sites can read.'),
    (
      'Cookies & IP address',
      'userAgent',
      'Never mocked. Use containers, Tor or a VPN for those.',
    ),
  ]) {
    final value = key == 'userAgent' ? 'not mocked' : get(key);
    if (value.isNotEmpty) {
      out.add(FpResult(name, value, FpVerdict.info, note));
    }
  }
  return out;
}
