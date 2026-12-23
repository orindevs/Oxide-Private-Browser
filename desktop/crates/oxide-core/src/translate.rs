//! Page translation, local-first (Oxide rule: offline Bergamot is the
//! eventual local engine; Google Translate is an opt-in exception with
//! a privacy warning, never in private/Tor tabs).
//!
//! What lives here now:
//! - Language detection heuristic (stopwords + diacritics) for
//!   EN/ES/FR/DE — enough to offer "Translate this page?" correctly
//!   most of the time, not a general language identifier.
//! - Small built-in glossary packs ES/FR/DE -> EN (common words +
//!   phrases). This is a stopgap word-for-word aid with honest
//!   coverage reporting, NOT machine translation: grammar, word order
//!   and unknown words pass through untouched. Bergamot pack
//!   management (manifest/verify/install/availability) lives in
//!   [`crate::bergamot`] — no models are bundled or downloaded by
//!   core — and the shell swaps the engine in behind the same
//!   `Translation` shape when packs are installed.
//! - The Google opt-in gate: `authorize` is the single checkpoint the
//!   shell must call before sending any page text to Google. It
//!   refuses private/Tor profiles unconditionally and standard
//!   profiles unless the user explicitly opted in. No network code
//!   lives in this module.

use crate::error::{DataError, Result};
use crate::ProfileKind;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Lang {
    En,
    Es,
    Fr,
    De,
    Unknown,
}

impl Lang {
    pub fn code(self) -> &'static str {
        match self {
            Lang::En => "en",
            Lang::Es => "es",
            Lang::Fr => "fr",
            Lang::De => "de",
            Lang::Unknown => "und",
        }
    }
    pub fn from_code(code: &str) -> Lang {
        match code.trim().to_ascii_lowercase().split('-').next().unwrap_or("") {
            "en" => Lang::En,
            "es" => Lang::Es,
            "fr" => Lang::Fr,
            "de" => Lang::De,
            _ => Lang::Unknown,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Detection {
    pub lang: Lang,
    /// 0.0..=1.0 share of stopword hits won by `lang` (0 if none).
    pub confidence: f32,
}

const STOPWORDS: [(Lang, &[&str]); 4] = [
    (Lang::En, &["the", "and", "of", "to", "in", "is", "you", "that", "it", "for", "on", "are", "with", "as", "this", "have", "from", "or", "an", "by"]),
    (Lang::Es, &["el", "la", "de", "que", "y", "en", "los", "del", "se", "las", "por", "un", "para", "con", "no", "una", "su", "al", "es", "lo"]),
    (Lang::Fr, &["le", "la", "de", "des", "et", "à", "un", "une", "du", "est", "dans", "que", "qui", "pour", "pas", "sur", "plus", "par", "au", "ce"]),
    (Lang::De, &["der", "die", "und", "in", "den", "von", "zu", "mit", "sich", "des", "auf", "für", "ist", "im", "ein", "eine", "als", "auch", "es", "an"]),
];

/// Heuristic detection over the first ~200 words. Diacritics break
/// ties (ñ/¡/¿ -> ES, ß/ä/ö/ü -> DE, ç/ê/à -> FR).
pub fn detect_language(text: &str) -> Detection {
    let words: Vec<String> = text
        .split(|c: char| !c.is_alphabetic())
        .filter(|w| !w.is_empty())
        .take(200)
        .map(|w| w.to_lowercase())
        .collect();
    if words.is_empty() {
        return Detection { lang: Lang::Unknown, confidence: 0.0 };
    }
    let mut scores = [0f32; 4];
    for (i, (_, stops)) in STOPWORDS.iter().enumerate() {
        scores[i] = words.iter().filter(|w| stops.contains(&w.as_str())).count() as f32;
    }
    let lower = text.to_lowercase();
    let bonus = |chars: &str| lower.chars().filter(|c| chars.contains(*c)).count() as f32 * 0.5;
    scores[1] += bonus("ñ¡¿"); // ES
    scores[2] += bonus("çêàè"); // FR
    scores[3] += bonus("ßäöü"); // DE
    let total: f32 = scores.iter().sum();
    if total < 2.0 {
        return Detection { lang: Lang::Unknown, confidence: 0.0 };
    }
    let (best, &score) = scores
        .iter()
        .enumerate()
        .max_by(|a, b| a.1.partial_cmp(b.1).unwrap_or(std::cmp::Ordering::Equal))
        .unwrap();
    Detection {
        lang: STOPWORDS[best].0,
        confidence: (score / total).clamp(0.0, 1.0),
    }
}

// ------------------------------------------------------------- glossaries
// Word/phrase -> English. Phrases (with spaces) are matched first,
// longest wins. Deliberately small starter packs; coverage is reported
// so the UI can be honest about quality.

const ES_EN: &[(&str, &str)] = &[
    ("buenos días", "good morning"), ("buenas noches", "good night"),
    ("muchas gracias", "thank you very much"), ("por favor", "please"),
    ("de nada", "you're welcome"), ("hasta luego", "see you later"),
    ("hola", "hello"), ("gracias", "thank you"), ("sí", "yes"), ("no", "no"),
    ("el", "the"), ("la", "the"), ("los", "the"), ("las", "the"),
    ("un", "a"), ("una", "a"), ("de", "of"), ("en", "in"), ("y", "and"),
    ("es", "is"), ("está", "is"), ("son", "are"), ("con", "with"),
    ("para", "for"), ("por", "for"), ("que", "that"), ("se", "itself"),
    ("su", "his/her"), ("al", "to the"), ("del", "of the"), ("lo", "it"),
    ("como", "as"), ("más", "more"), ("pero", "but"), ("sus", "their"),
    ("este", "this"), ("esta", "this"), ("esto", "this"), ("ese", "that"),
    ("muy", "very"), ("también", "also"), ("cuando", "when"), ("donde", "where"),
    ("quién", "who"), ("qué", "what"), ("cómo", "how"), ("porque", "because"),
    ("casa", "house"), ("tiempo", "time"), ("año", "year"), ("día", "day"),
    ("hombre", "man"), ("mujer", "woman"), ("niño", "child"), ("mundo", "world"),
    ("vida", "life"), ("mano", "hand"), ("parte", "part"), ("lugar", "place"),
    ("semana", "week"), ("caso", "case"), ("punto", "point"), ("gobierno", "government"),
    ("empresa", "company"), ("sistema", "system"), ("programa", "program"),
    ("pregunta", "question"), ("trabajo", "work"), ("noche", "night"),
    ("ciudad", "city"), ("país", "country"), ("agua", "water"), ("comida", "food"),
    ("libro", "book"), ("escuela", "school"), ("nuevo", "new"), ("grande", "big"),
    ("pequeño", "small"), ("bueno", "good"), ("malo", "bad"), ("primero", "first"),
    ("último", "last"), ("mismo", "same"), ("otro", "other"), ("cada", "each"),
    ("todo", "all"), ("todos", "all"), ("nada", "nothing"), ("algo", "something"),
    ("hoy", "today"), ("mañana", "tomorrow"), ("ayer", "yesterday"), ("ahora", "now"),
    ("siempre", "always"), ("nunca", "never"), ("aquí", "here"), ("allí", "there"),
    ("bien", "well"), ("mal", "badly"), ("puede", "can"), ("tiene", "has"),
    ("hacer", "to do"), ("decir", "to say"), ("ir", "to go"), ("ver", "to see"),
    ("saber", "to know"), ("querer", "to want"), ("llegar", "to arrive"),
    ("pasar", "to pass"), ("deber", "must"), ("poner", "to put"), ("salir", "to leave"),
];

const FR_EN: &[(&str, &str)] = &[
    ("bonjour", "hello"), ("merci beaucoup", "thank you very much"),
    ("s'il vous plaît", "please"), ("au revoir", "goodbye"),
    ("bonne nuit", "good night"), ("merci", "thank you"), ("oui", "yes"),
    ("non", "no"), ("le", "the"), ("la", "the"), ("les", "the"),
    ("un", "a"), ("une", "a"), ("de", "of"), ("des", "some"), ("du", "of the"),
    ("et", "and"), ("est", "is"), ("dans", "in"), ("que", "that"),
    ("qui", "who"), ("pour", "for"), ("pas", "not"), ("sur", "on"),
    ("plus", "more"), ("par", "by"), ("au", "to the"), ("ce", "this"),
    ("cette", "this"), ("il", "he"), ("elle", "she"), ("nous", "we"),
    ("vous", "you"), ("ils", "they"), ("je", "I"), ("tu", "you"),
    ("avec", "with"), ("sans", "without"), ("sous", "under"), ("chez", "at"),
    ("mais", "but"), ("ou", "or"), ("si", "if"), ("comme", "as"),
    ("très", "very"), ("aussi", "also"), ("quand", "when"), ("où", "where"),
    ("pourquoi", "why"), ("comment", "how"), ("quoi", "what"),
    ("maison", "house"), ("temps", "time"), ("année", "year"), ("jour", "day"),
    ("homme", "man"), ("femme", "woman"), ("enfant", "child"), ("monde", "world"),
    ("vie", "life"), ("main", "hand"), ("partie", "part"), ("lieu", "place"),
    ("semaine", "week"), ("gouvernement", "government"), ("entreprise", "company"),
    ("système", "system"), ("question", "question"), ("travail", "work"),
    ("nuit", "night"), ("ville", "city"), ("pays", "country"), ("eau", "water"),
    ("nourriture", "food"), ("livre", "book"), ("école", "school"),
    ("nouveau", "new"), ("grand", "big"), ("petit", "small"), ("bon", "good"),
    ("mauvais", "bad"), ("premier", "first"), ("dernier", "last"), ("même", "same"),
    ("autre", "other"), ("chaque", "each"), ("tout", "all"), ("tous", "all"),
    ("rien", "nothing"), ("quelque", "some"), ("aujourd'hui", "today"),
    ("demain", "tomorrow"), ("hier", "yesterday"), ("maintenant", "now"),
    ("toujours", "always"), ("jamais", "never"), ("ici", "here"), ("là", "there"),
    ("bien", "well"), ("peut", "can"), ("être", "to be"), ("avoir", "to have"),
    ("faire", "to do"), ("dire", "to say"), ("aller", "to go"), ("voir", "to see"),
    ("savoir", "to know"), ("vouloir", "to want"), ("venir", "to come"),
];

const DE_EN: &[(&str, &str)] = &[
    ("guten morgen", "good morning"), ("gute nacht", "good night"),
    ("vielen dank", "thank you very much"), ("auf wiedersehen", "goodbye"),
    ("hallo", "hello"), ("danke", "thank you"), ("bitte", "please"),
    ("ja", "yes"), ("nein", "no"), ("der", "the"), ("die", "the"),
    ("das", "the"), ("und", "and"), ("in", "in"), ("den", "the"),
    ("von", "of"), ("zu", "to"), ("mit", "with"), ("sich", "itself"),
    ("des", "of the"), ("auf", "on"), ("für", "for"), ("ist", "is"),
    ("im", "in the"), ("ein", "a"), ("eine", "a"), ("als", "as"),
    ("auch", "also"), ("es", "it"), ("an", "at"), ("er", "he"),
    ("sie", "she"), ("wir", "we"), ("ich", "I"), ("du", "you"),
    ("nicht", "not"), ("aber", "but"), ("oder", "or"), ("wenn", "if"),
    ("sehr", "very"), ("wann", "when"), ("wo", "where"), ("wer", "who"),
    ("was", "what"), ("wie", "how"), ("warum", "why"), ("weil", "because"),
    ("haus", "house"), ("zeit", "time"), ("jahr", "year"), ("tag", "day"),
    ("mann", "man"), ("frau", "woman"), ("kind", "child"), ("welt", "world"),
    ("leben", "life"), ("hand", "hand"), ("teil", "part"), ("ort", "place"),
    ("woche", "week"), ("regierung", "government"), ("unternehmen", "company"),
    ("system", "system"), ("frage", "question"), ("arbeit", "work"),
    ("nacht", "night"), ("stadt", "city"), ("land", "country"), ("wasser", "water"),
    ("essen", "food"), ("buch", "book"), ("schule", "school"),
    ("neu", "new"), ("groß", "big"), ("klein", "small"), ("gut", "good"),
    ("schlecht", "bad"), ("erste", "first"), ("letzte", "last"), ("gleiche", "same"),
    ("andere", "other"), ("jede", "each"), ("alle", "all"), ("nichts", "nothing"),
    ("etwas", "something"), ("heute", "today"), ("morgen", "tomorrow"),
    ("gestern", "yesterday"), ("jetzt", "now"), ("immer", "always"),
    ("nie", "never"), ("hier", "here"), ("dort", "there"), ("kann", "can"),
    ("sein", "to be"), ("haben", "to have"), ("machen", "to do"),
    ("sagen", "to say"), ("gehen", "to go"), ("sehen", "to see"),
    ("wissen", "to know"), ("wollen", "to want"), ("kommen", "to come"),
];

fn glossary(from: Lang) -> Option<&'static [(&'static str, &'static str)]> {
    match from {
        Lang::Es => Some(ES_EN),
        Lang::Fr => Some(FR_EN),
        Lang::De => Some(DE_EN),
        _ => None,
    }
}

/// Languages with a local pack (target is always English for now).
pub fn local_packs() -> &'static [Lang] {
    &[Lang::Es, Lang::Fr, Lang::De]
}

#[derive(Debug, Clone, PartialEq)]
pub struct Translation {
    pub text: String,
    pub from: Lang,
    pub to: Lang,
    /// Words replaced from the glossary / total words seen.
    pub translated_words: usize,
    pub total_words: usize,
}

impl Translation {
    pub fn coverage(&self) -> f32 {
        if self.total_words == 0 {
            1.0
        } else {
            self.translated_words as f32 / self.total_words as f32
        }
    }
}

/// Word-for-word local translation to English. Punctuation, spacing
/// and capitalisation (sentence-initial) are preserved approximately;
/// unknown words pass through unchanged. English/unknown input is
/// returned as-is with zero coverage claimed.
pub fn translate_local(text: &str, from: Lang) -> Translation {
    let Some(pack) = glossary(from) else {
        return Translation {
            text: text.to_string(),
            from,
            to: Lang::En,
            translated_words: 0,
            total_words: text.split_whitespace().count(),
        };
    };
    // Tokenise into words and separators, keeping separators verbatim.
    let mut tokens: Vec<(bool, String)> = Vec::new(); // (is_word, text)
    let mut cur = String::new();
    let mut cur_word: Option<bool> = None;
    for ch in text.chars() {
        let is_word = ch.is_alphabetic() || ch == '\'';
        match cur_word {
            Some(w) if w == is_word => cur.push(ch),
            Some(w) => {
                tokens.push((w, std::mem::take(&mut cur)));
                cur.push(ch);
                cur_word = Some(is_word);
            }
            None => {
                cur.push(ch);
                cur_word = Some(is_word);
            }
        }
    }
    if let Some(w) = cur_word {
        tokens.push((w, cur));
    }

    let lookup = |phrase: &str| -> Option<&str> {
        pack.iter().find(|(k, _)| *k == phrase).map(|(_, v)| *v)
    };

    let mut out = String::with_capacity(text.len());
    let (mut translated, mut total) = (0usize, 0usize);
    let mut i = 0;
    // Capitalisation is only carried over at sentence starts, so
    // German noun capitals don't leak into English mid-sentence.
    let mut sentence_start = true;
    while i < tokens.len() {
        if !tokens[i].0 {
            if tokens[i].1.contains(['.', '!', '?', '\n']) {
                sentence_start = true;
            }
            out.push_str(&tokens[i].1);
            i += 1;
            continue;
        }
        // Try 3-, 2-word phrases (single-space separated), then 1 word.
        let mut matched: Option<(usize, &str)> = None;
        for span in [3usize, 2, 1] {
            let end = i + (span - 1) * 2;
            if end >= tokens.len() {
                continue;
            }
            let mut phrase = String::new();
            let mut ok = true;
            for k in 0..span {
                let (is_word, tok) = &tokens[i + k * 2];
                if !is_word {
                    ok = false;
                    break;
                }
                if k > 0 {
                    if tokens[i + k * 2 - 1].1 != " " {
                        ok = false;
                        break;
                    }
                    phrase.push(' ');
                }
                phrase.push_str(&tok.to_lowercase());
            }
            if ok {
                if let Some(en) = lookup(&phrase) {
                    matched = Some((span, en));
                    break;
                }
            }
        }
        total += 1;
        match matched {
            Some((span, en)) => {
                translated += span;
                total += span - 1;
                out.push_str(&match_case(&tokens[i].1, en, sentence_start));
                i += (span - 1) * 2 + 1;
            }
            None => {
                out.push_str(&tokens[i].1);
                i += 1;
            }
        }
        sentence_start = false;
    }
    Translation { text: out, from, to: Lang::En, translated_words: translated, total_words: total }
}

fn match_case(source: &str, translated: &str, sentence_start: bool) -> String {
    let mut chars = source.chars();
    match chars.next() {
        Some(c) if sentence_start && c.is_uppercase() => {
            let mut t = translated.to_string();
            if let Some(first) = t.get_mut(0..1) {
                first.make_ascii_uppercase();
            }
            t
        }
        _ => translated.to_string(),
    }
}

// --------------------------------------------------------- Google gate

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TranslateEngine {
    /// On-device (glossary now, Bergamot later). Always allowed.
    Local,
    /// Sends page text to Google. Opt-in only, never private/Tor.
    Google,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TranslatePolicy {
    /// User explicitly enabled Google Translate in settings after
    /// seeing `GOOGLE_PRIVACY_WARNING`.
    pub google_opted_in: bool,
}

pub const GOOGLE_PRIVACY_WARNING: &str =
    "Google Translate sends the page text to Google's servers to translate it. \
     It is never used in private or Tor tabs. Local translation stays on your device.";

/// The single checkpoint before any translation runs. Local is always
/// fine; Google requires opt-in AND a non-private, non-Tor profile.
/// Container profiles count as standard here (they persist), but the
/// shell may still warn per-container.
pub fn authorize(engine: TranslateEngine, profile: ProfileKind, policy: TranslatePolicy) -> Result<()> {
    match engine {
        TranslateEngine::Local => Ok(()),
        TranslateEngine::Google => {
            if matches!(profile, ProfileKind::Private | ProfileKind::Tor) {
                return Err(DataError::Invalid(
                    "Google Translate is never available in private or Tor tabs".into(),
                ));
            }
            if !policy.google_opted_in {
                return Err(DataError::Invalid(
                    "Google Translate requires explicit opt-in".into(),
                ));
            }
            Ok(())
        }
    }
}

/// Pick an engine for a page: local when a pack exists (or the page is
/// already English/unknown), Google only when authorised and needed.
pub fn plan(from: Lang, profile: ProfileKind, policy: TranslatePolicy) -> Option<TranslateEngine> {
    if from == Lang::En || from == Lang::Unknown {
        return None;
    }
    if glossary(from).is_some() {
        return Some(TranslateEngine::Local);
    }
    authorize(TranslateEngine::Google, profile, policy).ok().map(|_| TranslateEngine::Google)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_languages() {
        assert_eq!(detect_language("The quick brown fox and the lazy dog are in the house").lang, Lang::En);
        assert_eq!(detect_language("El perro y el gato están en la casa de la mujer").lang, Lang::Es);
        assert_eq!(detect_language("Le chat et le chien sont dans la maison de la femme").lang, Lang::Fr);
        assert_eq!(detect_language("Der Hund und die Katze sind in dem Haus der Frau").lang, Lang::De);
        assert_eq!(detect_language("xyzzy plugh").lang, Lang::Unknown);
        assert_eq!(detect_language("").lang, Lang::Unknown);
        let d = detect_language("El niño come en la casa y la mujer también está en el lugar");
        assert_eq!(d.lang, Lang::Es);
        assert!(d.confidence > 0.5);
    }

    #[test]
    fn glossary_translation_with_phrases_and_case() {
        let t = translate_local("Hola, buenos días. Muchas gracias por la casa.", Lang::Es);
        assert_eq!(t.text, "Hello, good morning. Thank you very much for the house.");
        assert!(t.coverage() > 0.9, "coverage {}", t.coverage());
        let fr = translate_local("Bonjour, merci beaucoup pour le livre.", Lang::Fr);
        assert_eq!(fr.text, "Hello, thank you very much for the book.");
        let de = translate_local("Hallo, vielen Dank für das Buch.", Lang::De);
        assert_eq!(de.text, "Hello, thank you very much for the book.");
    }

    #[test]
    fn unknown_words_pass_through_and_coverage_is_honest() {
        let t = translate_local("El zorroglifo come queso.", Lang::Es);
        assert!(t.text.contains("zorroglifo"));
        assert!(t.coverage() < 1.0 && t.coverage() > 0.0);
        let en = translate_local("Already English.", Lang::En);
        assert_eq!(en.text, "Already English.");
        assert_eq!(en.translated_words, 0);
    }

    #[test]
    fn google_gate_never_private_or_tor() {
        let opted = TranslatePolicy { google_opted_in: true };
        let not_opted = TranslatePolicy::default();
        // Local always allowed, everywhere.
        for p in [ProfileKind::Standard, ProfileKind::Private, ProfileKind::Tor, ProfileKind::Container(1)] {
            assert!(authorize(TranslateEngine::Local, p, not_opted).is_ok());
        }
        // Google: opt-in + standard/container only.
        assert!(authorize(TranslateEngine::Google, ProfileKind::Standard, opted).is_ok());
        assert!(authorize(TranslateEngine::Google, ProfileKind::Container(2), opted).is_ok());
        assert!(authorize(TranslateEngine::Google, ProfileKind::Standard, not_opted).is_err());
        assert!(authorize(TranslateEngine::Google, ProfileKind::Private, opted).is_err());
        assert!(authorize(TranslateEngine::Google, ProfileKind::Tor, opted).is_err());
        assert!(authorize(TranslateEngine::Google, ProfileKind::Tor, not_opted).is_err());
    }

    #[test]
    fn plan_prefers_local() {
        let opted = TranslatePolicy { google_opted_in: true };
        assert_eq!(plan(Lang::Es, ProfileKind::Tor, opted), Some(TranslateEngine::Local));
        assert_eq!(plan(Lang::En, ProfileKind::Standard, opted), None);
        assert_eq!(plan(Lang::Unknown, ProfileKind::Standard, opted), None);
    }

    #[test]
    fn lang_codes() {
        assert_eq!(Lang::from_code("es-ES"), Lang::Es);
        assert_eq!(Lang::from_code("FR"), Lang::Fr);
        assert_eq!(Lang::from_code("ja"), Lang::Unknown);
        assert_eq!(Lang::De.code(), "de");
    }
}
