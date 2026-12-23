/// Language choice for Chrome/Brave-style one-tap translation.
/// Google Translate is on by default (owner decision) and is
/// never used in private/Tor tabs; it can be turned off in Translation
/// settings, leaving the offline Bergamot packs as the private choice.
/// When it is on, the target is the user's saved preference, or the first
/// usable device language when no preference has been saved. The page
/// language is detected locally by the translate extension; no page text is
/// sent to Google merely to decide whether to show the offer bar.
library;

class TranslateLanguage {
  const TranslateLanguage(this.code, this.name);

  final String code;
  final String name;
}

/// Languages offered as a saved Google Translate preference. This is wider
/// than the Bergamot pack list because Google does not need a local pack.
/// Device languages outside this list still work as the automatic target;
/// they simply display by code until a name is added here.
const translateLanguages = <TranslateLanguage>[
  TranslateLanguage('en', 'English'),
  TranslateLanguage('ar', 'Arabic'),
  TranslateLanguage('bn', 'Bengali'),
  TranslateLanguage('bg', 'Bulgarian'),
  TranslateLanguage('ca', 'Catalan'),
  TranslateLanguage('zh-Hans', 'Chinese (Simplified)'),
  TranslateLanguage('zh-Hant', 'Chinese (Traditional)'),
  TranslateLanguage('hr', 'Croatian'),
  TranslateLanguage('cs', 'Czech'),
  TranslateLanguage('da', 'Danish'),
  TranslateLanguage('nl', 'Dutch'),
  TranslateLanguage('et', 'Estonian'),
  TranslateLanguage('tl', 'Filipino'),
  TranslateLanguage('fi', 'Finnish'),
  TranslateLanguage('fr', 'French'),
  TranslateLanguage('de', 'German'),
  TranslateLanguage('el', 'Greek'),
  TranslateLanguage('gu', 'Gujarati'),
  TranslateLanguage('he', 'Hebrew'),
  TranslateLanguage('hi', 'Hindi'),
  TranslateLanguage('hu', 'Hungarian'),
  TranslateLanguage('id', 'Indonesian'),
  TranslateLanguage('it', 'Italian'),
  TranslateLanguage('ja', 'Japanese'),
  TranslateLanguage('kn', 'Kannada'),
  TranslateLanguage('ko', 'Korean'),
  TranslateLanguage('lv', 'Latvian'),
  TranslateLanguage('lt', 'Lithuanian'),
  TranslateLanguage('ms', 'Malay'),
  TranslateLanguage('ml', 'Malayalam'),
  TranslateLanguage('mr', 'Marathi'),
  TranslateLanguage('nb', 'Norwegian'),
  TranslateLanguage('fa', 'Persian'),
  TranslateLanguage('pl', 'Polish'),
  TranslateLanguage('pt', 'Portuguese'),
  TranslateLanguage('pa', 'Punjabi'),
  TranslateLanguage('ro', 'Romanian'),
  TranslateLanguage('ru', 'Russian'),
  TranslateLanguage('sr', 'Serbian'),
  TranslateLanguage('sk', 'Slovak'),
  TranslateLanguage('sl', 'Slovenian'),
  TranslateLanguage('es', 'Spanish'),
  TranslateLanguage('sw', 'Swahili'),
  TranslateLanguage('sv', 'Swedish'),
  TranslateLanguage('ta', 'Tamil'),
  TranslateLanguage('te', 'Telugu'),
  TranslateLanguage('th', 'Thai'),
  TranslateLanguage('tr', 'Turkish'),
  TranslateLanguage('uk', 'Ukrainian'),
  TranslateLanguage('ur', 'Urdu'),
  TranslateLanguage('vi', 'Vietnamese'),
];

final _languageTag = RegExp(r'^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})*$');

/// Normalises BCP-47-ish tags from Android, HTML `lang`, and Google to the
/// codes Oxide uses internally. Returns '' for missing/undetermined tags.
String normalizeTranslateLanguage(String? raw) {
  final value = (raw ?? '').trim().replaceAll('_', '-');
  if (value.isEmpty || !_languageTag.hasMatch(value)) return '';
  final lower = value.toLowerCase();
  if (lower == 'und' || lower.startsWith('und-')) return '';
  if (lower == 'zh' ||
      lower.startsWith('zh-hans') ||
      lower == 'zh-cn' ||
      lower == 'zh-sg' ||
      lower == 'zh-my') {
    return 'zh-Hans';
  }
  if (lower.startsWith('zh-hant') ||
      lower == 'zh-tw' ||
      lower == 'zh-hk' ||
      lower == 'zh-mo') {
    return 'zh-Hant';
  }
  final primary = lower.split('-').first;
  return switch (primary) {
    'iw' => 'he',
    'in' => 'id',
    'fil' => 'tl',
    'no' || 'nn' || 'nb' => 'nb',
    _ => primary,
  };
}

bool sameTranslateLanguage(String? a, String? b) {
  final left = normalizeTranslateLanguage(a);
  final right = normalizeTranslateLanguage(b);
  return left.isNotEmpty && left == right;
}

String translateLanguageName(String? raw) {
  final code = normalizeTranslateLanguage(raw);
  if (code.isEmpty) return 'Unknown';
  for (final language in translateLanguages) {
    if (language.code == code) return language.name;
  }
  return code.toUpperCase();
}

/// Resolves the one-tap target: saved preference first, then the device's
/// ordered locales, then English. [preferred] is '' for "device language".
String preferredTranslateLanguage({
  String preferred = '',
  Iterable<String> deviceLocales = const [],
}) {
  final saved = normalizeTranslateLanguage(preferred);
  if (saved.isNotEmpty) return saved;
  for (final locale in deviceLocales) {
    final code = normalizeTranslateLanguage(locale);
    if (code.isNotEmpty) return code;
  }
  return 'en';
}

/// Whether the foreign-language offer bar should appear. Detection itself is
/// local; this gate additionally enforces the privacy contract before any
/// Google request can be made.
bool shouldOfferGoogleTranslation({
  required bool enabled,
  required bool isPrivate,
  required bool isWebPage,
  required bool alreadyTranslated,
  required bool dismissed,
  required String? pageLanguage,
  required String targetLanguage,
  double confidence = 1,
}) {
  if (!enabled || isPrivate || !isWebPage || alreadyTranslated || dismissed) {
    return false;
  }
  final source = normalizeTranslateLanguage(pageLanguage);
  final target = normalizeTranslateLanguage(targetLanguage);
  return source.isNotEmpty &&
      target.isNotEmpty &&
      source != target &&
      confidence >= 0.45;
}
