//! Android-compatible LAN sync (wire format v3, payload v1).
//!
//! This module speaks the protocol Android Oxide already ships
//! (`SyncTransport.kt` + `Bip39.kt` + `lib/services/sync_engine.dart`
//! in the Android tree), so a desktop build can join the same sync
//! chain as a phone. It deliberately does NOT reuse the desktop-only
//! design in [`crate::sync`] / [`crate::sync_transport`] /
//! [`crate::mdns`]: that design is wire-incompatible with Android at
//! every layer (custom 256-word phrase vs BIP-39, ChaCha20+HMAC vs
//! AES-256-GCM, typed frames vs bare length-prefixed frames,
//! `_oxide-sync._tcp` vs `_oxidesync._tcp`, LWW tombstone records vs
//! the union-merge payload below). See `docs/SYNC-ANDROID-COMPAT.md`
//! for the full audit and the remaining shell-side gaps (mDNS socket,
//! round orchestration, applying a plan to desktop stores).
//!
//! Android protocol, as implemented here:
//!
//! 1. Phrase: BIP-39, 24 words, 256-bit entropy + 8-bit SHA-256
//!    checksum, official English wordlist (embedded below; the same
//!    list Android ships as `assets/bip39/english.txt`).
//! 2. Key: PBKDF2-HMAC-SHA256, 100 000 iterations, salt
//!    `oxide-sync-v1`, password = the phrase normalised to trimmed,
//!    single-spaced, lower-case. (Java's `PBEKeySpec` char-to-byte
//!    conversion is encoding-dependent in general, but BIP-39 words
//!    and spaces are ASCII, so every ASCII-compatible conversion —
//!    including Android's — yields the same password bytes.)
//! 3. Discovery: mDNS service type `_oxidesync._tcp`, instance name
//!    `oxide-<tag>` where `tag` is the first 8 bytes of
//!    `SHA-256(key || "tag")` in hex, TXT `id=<run id>` (16 hex
//!    chars, fresh per round, so a device can skip its own advert).
//!    Only the constants/helpers live here; the multicast socket is
//!    the shell's, exactly as with [`crate::mdns`].
//! 4. Exchange: one TCP connection, three symmetric phases. Each
//!    phase both sides write one frame while reading the peer's, so
//!    neither can deadlock the other. A frame is a big-endian `u32`
//!    length (payload only, no type byte) followed by the payload.
//!    - hello (plaintext, ≤1024 B): JSON `{"v":3,"chal":"<32 hex>"}`
//!      with a fresh 16-byte random challenge.
//!    - auth (≤4096 B): an encrypted envelope (below) with
//!      `kind="auth"`, `data=""`, bound to both challenges. A peer
//!      that cannot decrypt/verify it never receives a payload.
//!    - data (≤4 MiB): an encrypted envelope with `kind="data"` and
//!      `data` = the payload JSON string (see below).
//!    Envelope encryption is AES-256-GCM, 12-byte random IV prepended,
//!    16-byte tag appended, AAD `oxide-sync-v3`. The envelope
//!    plaintext is JSON `{rid, ts, kind, chal, peer, data}` where
//!    `chal` is the *recipient's* challenge, `peer` is the sender's,
//!    `rid` is the sender's run id and `ts` is epoch milliseconds.
//!    Receivers reject: wrong kind, challenge mismatch, own `rid`,
//!    `|now - ts| > 300 s`, and any `(rid, IV)` seen before in this
//!    process (replay defence in depth behind challenge binding).
//! 5. Payload: JSON `v=1` with `types` plus one section per enabled
//!    type (`bookmarks`, `speed_dial`, `settings`+`settingsAt`,
//!    `tabs`, `reading_list`, `shield_exceptions`, `history`).
//!    [`build_payload`], [`parse_payload`] and [`plan_merge`] mirror
//!    `sync_engine.dart` validation and merge rules exactly,
//!    including caps and the settings allowlist: bookmarks/dials/
//!    reading/shield/history union by URL/host (deletions do NOT
//!    sync), settings newest-wins as a whole, tabs are a display
//!    list only, and a type applies only when both sides enabled it.
//!
//! Limits, honestly:
//! - AES-256-GCM is hand-rolled here (encrypt-only AES + GHASH),
//!   because oxide-core admits no new dependencies for this and
//!   `crypto.rs` sets the same precedent. It is verified against
//!   FIPS-197 / NIST SP 800-38D vectors and an independently
//!   generated Android-format frame in the tests, but it is not an
//!   audited library and makes no side-channel guarantees beyond
//!   constant-time tag comparison. Prefer a vetted AEAD crate if
//!   one is ever admitted to the core.
//! - Randomness comes from [`crate::crypto::random_bytes`]: OS RNG
//!   on Unix, a non-cryptographic fallback elsewhere. The Windows
//!   shell must supply OS entropy before this ships there (same
//!   caveat as vault/sync in `crypto.rs`).
//! - No forward secrecy and no per-device identity: the phrase key
//!   is a shared secret, so any chain member can impersonate any
//!   other, and a captured frame plus a later phrase leak decrypts
//!   it. That matches Android's trust model; it is not a downgrade.
//! - One [`AndroidSync::exchange`] is one connection. A full Android
//!   "Sync now" round (advertise + browse + connect to every peer
//!   with the same tag for ~12 s, dedupe self, cap attempts and
//!   received payloads) is shell orchestration; the caps are
//!   exported as constants below.

use crate::crypto::{
    constant_time_eq, pbkdf2_hmac_sha256, random_bytes, sha256, to_hex, wipe,
};
use crate::error::{DataError, Result};
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

// ------------------------------------------------------------- constants

/// mDNS service type Android advertises/browses (`_oxidesync._tcp.`
/// in NsdManager form; no trailing dot here, `.local` is implied).
pub const ANDROID_SERVICE_TYPE: &str = "_oxidesync._tcp";
/// Wire protocol version in the hello frame.
pub const ANDROID_WIRE_VERSION: i64 = 3;
/// Payload JSON version (`"v"` in the sync payload).
pub const ANDROID_PAYLOAD_VERSION: i64 = 1;

const PBKDF2_SALT: &[u8] = b"oxide-sync-v1";
const PBKDF2_ITERATIONS: u32 = 100_000;
const SYNC_AAD: &[u8] = b"oxide-sync-v3";

pub const MAX_HELLO_FRAME: usize = 1024;
pub const MAX_AUTH_FRAME: usize = 4096;
pub const MAX_DATA_FRAME: usize = 4 * 1024 * 1024;
/// Per-phase deadline in Android (`SOCKET_TIMEOUT_MS`).
pub const PHASE_TIMEOUT: Duration = Duration::from_millis(15_000);
pub const CONNECT_TIMEOUT: Duration = Duration::from_millis(5_000);
/// Envelope timestamp freshness window (`REPLAY_WINDOW_MS`).
pub const REPLAY_WINDOW_MS: i64 = 300_000;
const MAX_SEEN_NONCES: usize = 1024;

/// Round caps Android applies across all peers of one Sync-now round;
/// the shell's round orchestration should enforce the same.
pub const MAX_ROUND_EXCHANGES: usize = 32;
pub const MAX_ROUND_RECEIVED: usize = 8;
pub const MAX_ROUND_RECEIVED_CHARS: usize = 16 * 1024 * 1024;
/// Default round length Android requests (`syncNow` seconds = 12,
/// clamped to 3..=60 natively).
pub const DEFAULT_ROUND_SECONDS: u64 = 12;

fn invalid(message: impl Into<String>) -> DataError {
    DataError::Invalid(message.into())
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Dart `String.length` counts UTF-16 code units; several Android
/// caps are expressed in those units, so mirror them exactly.
fn utf16_len(s: &str) -> usize {
    s.encode_utf16().count()
}

// ------------------------------------------------------------ BIP-39 phrase

pub const PHRASE_WORDS: usize = 24;
/// 256-bit entropy; the 24th word carries the last entropy bits plus
/// an 8-bit SHA-256 checksum.
pub const PHRASE_ENTROPY_BYTES: usize = 32;
/// Official BIP-39 English wordlist, in order (order is part of
/// the format: index = 11 bits). Identical to the list Android
/// ships (`assets/bip39/english.txt`, sha256 2f5eed53…bda).
pub const BIP39_WORDS: [&str; 2048] = [
    "abandon", "ability", "able", "about", "above", "absent", "absorb", "abstract",
    "absurd", "abuse", "access", "accident", "account", "accuse", "achieve", "acid",
    "acoustic", "acquire", "across", "act", "action", "actor", "actress", "actual",
    "adapt", "add", "addict", "address", "adjust", "admit", "adult", "advance",
    "advice", "aerobic", "affair", "afford", "afraid", "again", "age", "agent",
    "agree", "ahead", "aim", "air", "airport", "aisle", "alarm", "album",
    "alcohol", "alert", "alien", "all", "alley", "allow", "almost", "alone",
    "alpha", "already", "also", "alter", "always", "amateur", "amazing", "among",
    "amount", "amused", "analyst", "anchor", "ancient", "anger", "angle", "angry",
    "animal", "ankle", "announce", "annual", "another", "answer", "antenna", "antique",
    "anxiety", "any", "apart", "apology", "appear", "apple", "approve", "april",
    "arch", "arctic", "area", "arena", "argue", "arm", "armed", "armor",
    "army", "around", "arrange", "arrest", "arrive", "arrow", "art", "artefact",
    "artist", "artwork", "ask", "aspect", "assault", "asset", "assist", "assume",
    "asthma", "athlete", "atom", "attack", "attend", "attitude", "attract", "auction",
    "audit", "august", "aunt", "author", "auto", "autumn", "average", "avocado",
    "avoid", "awake", "aware", "away", "awesome", "awful", "awkward", "axis",
    "baby", "bachelor", "bacon", "badge", "bag", "balance", "balcony", "ball",
    "bamboo", "banana", "banner", "bar", "barely", "bargain", "barrel", "base",
    "basic", "basket", "battle", "beach", "bean", "beauty", "because", "become",
    "beef", "before", "begin", "behave", "behind", "believe", "below", "belt",
    "bench", "benefit", "best", "betray", "better", "between", "beyond", "bicycle",
    "bid", "bike", "bind", "biology", "bird", "birth", "bitter", "black",
    "blade", "blame", "blanket", "blast", "bleak", "bless", "blind", "blood",
    "blossom", "blouse", "blue", "blur", "blush", "board", "boat", "body",
    "boil", "bomb", "bone", "bonus", "book", "boost", "border", "boring",
    "borrow", "boss", "bottom", "bounce", "box", "boy", "bracket", "brain",
    "brand", "brass", "brave", "bread", "breeze", "brick", "bridge", "brief",
    "bright", "bring", "brisk", "broccoli", "broken", "bronze", "broom", "brother",
    "brown", "brush", "bubble", "buddy", "budget", "buffalo", "build", "bulb",
    "bulk", "bullet", "bundle", "bunker", "burden", "burger", "burst", "bus",
    "business", "busy", "butter", "buyer", "buzz", "cabbage", "cabin", "cable",
    "cactus", "cage", "cake", "call", "calm", "camera", "camp", "can",
    "canal", "cancel", "candy", "cannon", "canoe", "canvas", "canyon", "capable",
    "capital", "captain", "car", "carbon", "card", "cargo", "carpet", "carry",
    "cart", "case", "cash", "casino", "castle", "casual", "cat", "catalog",
    "catch", "category", "cattle", "caught", "cause", "caution", "cave", "ceiling",
    "celery", "cement", "census", "century", "cereal", "certain", "chair", "chalk",
    "champion", "change", "chaos", "chapter", "charge", "chase", "chat", "cheap",
    "check", "cheese", "chef", "cherry", "chest", "chicken", "chief", "child",
    "chimney", "choice", "choose", "chronic", "chuckle", "chunk", "churn", "cigar",
    "cinnamon", "circle", "citizen", "city", "civil", "claim", "clap", "clarify",
    "claw", "clay", "clean", "clerk", "clever", "click", "client", "cliff",
    "climb", "clinic", "clip", "clock", "clog", "close", "cloth", "cloud",
    "clown", "club", "clump", "cluster", "clutch", "coach", "coast", "coconut",
    "code", "coffee", "coil", "coin", "collect", "color", "column", "combine",
    "come", "comfort", "comic", "common", "company", "concert", "conduct", "confirm",
    "congress", "connect", "consider", "control", "convince", "cook", "cool", "copper",
    "copy", "coral", "core", "corn", "correct", "cost", "cotton", "couch",
    "country", "couple", "course", "cousin", "cover", "coyote", "crack", "cradle",
    "craft", "cram", "crane", "crash", "crater", "crawl", "crazy", "cream",
    "credit", "creek", "crew", "cricket", "crime", "crisp", "critic", "crop",
    "cross", "crouch", "crowd", "crucial", "cruel", "cruise", "crumble", "crunch",
    "crush", "cry", "crystal", "cube", "culture", "cup", "cupboard", "curious",
    "current", "curtain", "curve", "cushion", "custom", "cute", "cycle", "dad",
    "damage", "damp", "dance", "danger", "daring", "dash", "daughter", "dawn",
    "day", "deal", "debate", "debris", "decade", "december", "decide", "decline",
    "decorate", "decrease", "deer", "defense", "define", "defy", "degree", "delay",
    "deliver", "demand", "demise", "denial", "dentist", "deny", "depart", "depend",
    "deposit", "depth", "deputy", "derive", "describe", "desert", "design", "desk",
    "despair", "destroy", "detail", "detect", "develop", "device", "devote", "diagram",
    "dial", "diamond", "diary", "dice", "diesel", "diet", "differ", "digital",
    "dignity", "dilemma", "dinner", "dinosaur", "direct", "dirt", "disagree", "discover",
    "disease", "dish", "dismiss", "disorder", "display", "distance", "divert", "divide",
    "divorce", "dizzy", "doctor", "document", "dog", "doll", "dolphin", "domain",
    "donate", "donkey", "donor", "door", "dose", "double", "dove", "draft",
    "dragon", "drama", "drastic", "draw", "dream", "dress", "drift", "drill",
    "drink", "drip", "drive", "drop", "drum", "dry", "duck", "dumb",
    "dune", "during", "dust", "dutch", "duty", "dwarf", "dynamic", "eager",
    "eagle", "early", "earn", "earth", "easily", "east", "easy", "echo",
    "ecology", "economy", "edge", "edit", "educate", "effort", "egg", "eight",
    "either", "elbow", "elder", "electric", "elegant", "element", "elephant", "elevator",
    "elite", "else", "embark", "embody", "embrace", "emerge", "emotion", "employ",
    "empower", "empty", "enable", "enact", "end", "endless", "endorse", "enemy",
    "energy", "enforce", "engage", "engine", "enhance", "enjoy", "enlist", "enough",
    "enrich", "enroll", "ensure", "enter", "entire", "entry", "envelope", "episode",
    "equal", "equip", "era", "erase", "erode", "erosion", "error", "erupt",
    "escape", "essay", "essence", "estate", "eternal", "ethics", "evidence", "evil",
    "evoke", "evolve", "exact", "example", "excess", "exchange", "excite", "exclude",
    "excuse", "execute", "exercise", "exhaust", "exhibit", "exile", "exist", "exit",
    "exotic", "expand", "expect", "expire", "explain", "expose", "express", "extend",
    "extra", "eye", "eyebrow", "fabric", "face", "faculty", "fade", "faint",
    "faith", "fall", "false", "fame", "family", "famous", "fan", "fancy",
    "fantasy", "farm", "fashion", "fat", "fatal", "father", "fatigue", "fault",
    "favorite", "feature", "february", "federal", "fee", "feed", "feel", "female",
    "fence", "festival", "fetch", "fever", "few", "fiber", "fiction", "field",
    "figure", "file", "film", "filter", "final", "find", "fine", "finger",
    "finish", "fire", "firm", "first", "fiscal", "fish", "fit", "fitness",
    "fix", "flag", "flame", "flash", "flat", "flavor", "flee", "flight",
    "flip", "float", "flock", "floor", "flower", "fluid", "flush", "fly",
    "foam", "focus", "fog", "foil", "fold", "follow", "food", "foot",
    "force", "forest", "forget", "fork", "fortune", "forum", "forward", "fossil",
    "foster", "found", "fox", "fragile", "frame", "frequent", "fresh", "friend",
    "fringe", "frog", "front", "frost", "frown", "frozen", "fruit", "fuel",
    "fun", "funny", "furnace", "fury", "future", "gadget", "gain", "galaxy",
    "gallery", "game", "gap", "garage", "garbage", "garden", "garlic", "garment",
    "gas", "gasp", "gate", "gather", "gauge", "gaze", "general", "genius",
    "genre", "gentle", "genuine", "gesture", "ghost", "giant", "gift", "giggle",
    "ginger", "giraffe", "girl", "give", "glad", "glance", "glare", "glass",
    "glide", "glimpse", "globe", "gloom", "glory", "glove", "glow", "glue",
    "goat", "goddess", "gold", "good", "goose", "gorilla", "gospel", "gossip",
    "govern", "gown", "grab", "grace", "grain", "grant", "grape", "grass",
    "gravity", "great", "green", "grid", "grief", "grit", "grocery", "group",
    "grow", "grunt", "guard", "guess", "guide", "guilt", "guitar", "gun",
    "gym", "habit", "hair", "half", "hammer", "hamster", "hand", "happy",
    "harbor", "hard", "harsh", "harvest", "hat", "have", "hawk", "hazard",
    "head", "health", "heart", "heavy", "hedgehog", "height", "hello", "helmet",
    "help", "hen", "hero", "hidden", "high", "hill", "hint", "hip",
    "hire", "history", "hobby", "hockey", "hold", "hole", "holiday", "hollow",
    "home", "honey", "hood", "hope", "horn", "horror", "horse", "hospital",
    "host", "hotel", "hour", "hover", "hub", "huge", "human", "humble",
    "humor", "hundred", "hungry", "hunt", "hurdle", "hurry", "hurt", "husband",
    "hybrid", "ice", "icon", "idea", "identify", "idle", "ignore", "ill",
    "illegal", "illness", "image", "imitate", "immense", "immune", "impact", "impose",
    "improve", "impulse", "inch", "include", "income", "increase", "index", "indicate",
    "indoor", "industry", "infant", "inflict", "inform", "inhale", "inherit", "initial",
    "inject", "injury", "inmate", "inner", "innocent", "input", "inquiry", "insane",
    "insect", "inside", "inspire", "install", "intact", "interest", "into", "invest",
    "invite", "involve", "iron", "island", "isolate", "issue", "item", "ivory",
    "jacket", "jaguar", "jar", "jazz", "jealous", "jeans", "jelly", "jewel",
    "job", "join", "joke", "journey", "joy", "judge", "juice", "jump",
    "jungle", "junior", "junk", "just", "kangaroo", "keen", "keep", "ketchup",
    "key", "kick", "kid", "kidney", "kind", "kingdom", "kiss", "kit",
    "kitchen", "kite", "kitten", "kiwi", "knee", "knife", "knock", "know",
    "lab", "label", "labor", "ladder", "lady", "lake", "lamp", "language",
    "laptop", "large", "later", "latin", "laugh", "laundry", "lava", "law",
    "lawn", "lawsuit", "layer", "lazy", "leader", "leaf", "learn", "leave",
    "lecture", "left", "leg", "legal", "legend", "leisure", "lemon", "lend",
    "length", "lens", "leopard", "lesson", "letter", "level", "liar", "liberty",
    "library", "license", "life", "lift", "light", "like", "limb", "limit",
    "link", "lion", "liquid", "list", "little", "live", "lizard", "load",
    "loan", "lobster", "local", "lock", "logic", "lonely", "long", "loop",
    "lottery", "loud", "lounge", "love", "loyal", "lucky", "luggage", "lumber",
    "lunar", "lunch", "luxury", "lyrics", "machine", "mad", "magic", "magnet",
    "maid", "mail", "main", "major", "make", "mammal", "man", "manage",
    "mandate", "mango", "mansion", "manual", "maple", "marble", "march", "margin",
    "marine", "market", "marriage", "mask", "mass", "master", "match", "material",
    "math", "matrix", "matter", "maximum", "maze", "meadow", "mean", "measure",
    "meat", "mechanic", "medal", "media", "melody", "melt", "member", "memory",
    "mention", "menu", "mercy", "merge", "merit", "merry", "mesh", "message",
    "metal", "method", "middle", "midnight", "milk", "million", "mimic", "mind",
    "minimum", "minor", "minute", "miracle", "mirror", "misery", "miss", "mistake",
    "mix", "mixed", "mixture", "mobile", "model", "modify", "mom", "moment",
    "monitor", "monkey", "monster", "month", "moon", "moral", "more", "morning",
    "mosquito", "mother", "motion", "motor", "mountain", "mouse", "move", "movie",
    "much", "muffin", "mule", "multiply", "muscle", "museum", "mushroom", "music",
    "must", "mutual", "myself", "mystery", "myth", "naive", "name", "napkin",
    "narrow", "nasty", "nation", "nature", "near", "neck", "need", "negative",
    "neglect", "neither", "nephew", "nerve", "nest", "net", "network", "neutral",
    "never", "news", "next", "nice", "night", "noble", "noise", "nominee",
    "noodle", "normal", "north", "nose", "notable", "note", "nothing", "notice",
    "novel", "now", "nuclear", "number", "nurse", "nut", "oak", "obey",
    "object", "oblige", "obscure", "observe", "obtain", "obvious", "occur", "ocean",
    "october", "odor", "off", "offer", "office", "often", "oil", "okay",
    "old", "olive", "olympic", "omit", "once", "one", "onion", "online",
    "only", "open", "opera", "opinion", "oppose", "option", "orange", "orbit",
    "orchard", "order", "ordinary", "organ", "orient", "original", "orphan", "ostrich",
    "other", "outdoor", "outer", "output", "outside", "oval", "oven", "over",
    "own", "owner", "oxygen", "oyster", "ozone", "pact", "paddle", "page",
    "pair", "palace", "palm", "panda", "panel", "panic", "panther", "paper",
    "parade", "parent", "park", "parrot", "party", "pass", "patch", "path",
    "patient", "patrol", "pattern", "pause", "pave", "payment", "peace", "peanut",
    "pear", "peasant", "pelican", "pen", "penalty", "pencil", "people", "pepper",
    "perfect", "permit", "person", "pet", "phone", "photo", "phrase", "physical",
    "piano", "picnic", "picture", "piece", "pig", "pigeon", "pill", "pilot",
    "pink", "pioneer", "pipe", "pistol", "pitch", "pizza", "place", "planet",
    "plastic", "plate", "play", "please", "pledge", "pluck", "plug", "plunge",
    "poem", "poet", "point", "polar", "pole", "police", "pond", "pony",
    "pool", "popular", "portion", "position", "possible", "post", "potato", "pottery",
    "poverty", "powder", "power", "practice", "praise", "predict", "prefer", "prepare",
    "present", "pretty", "prevent", "price", "pride", "primary", "print", "priority",
    "prison", "private", "prize", "problem", "process", "produce", "profit", "program",
    "project", "promote", "proof", "property", "prosper", "protect", "proud", "provide",
    "public", "pudding", "pull", "pulp", "pulse", "pumpkin", "punch", "pupil",
    "puppy", "purchase", "purity", "purpose", "purse", "push", "put", "puzzle",
    "pyramid", "quality", "quantum", "quarter", "question", "quick", "quit", "quiz",
    "quote", "rabbit", "raccoon", "race", "rack", "radar", "radio", "rail",
    "rain", "raise", "rally", "ramp", "ranch", "random", "range", "rapid",
    "rare", "rate", "rather", "raven", "raw", "razor", "ready", "real",
    "reason", "rebel", "rebuild", "recall", "receive", "recipe", "record", "recycle",
    "reduce", "reflect", "reform", "refuse", "region", "regret", "regular", "reject",
    "relax", "release", "relief", "rely", "remain", "remember", "remind", "remove",
    "render", "renew", "rent", "reopen", "repair", "repeat", "replace", "report",
    "require", "rescue", "resemble", "resist", "resource", "response", "result", "retire",
    "retreat", "return", "reunion", "reveal", "review", "reward", "rhythm", "rib",
    "ribbon", "rice", "rich", "ride", "ridge", "rifle", "right", "rigid",
    "ring", "riot", "ripple", "risk", "ritual", "rival", "river", "road",
    "roast", "robot", "robust", "rocket", "romance", "roof", "rookie", "room",
    "rose", "rotate", "rough", "round", "route", "royal", "rubber", "rude",
    "rug", "rule", "run", "runway", "rural", "sad", "saddle", "sadness",
    "safe", "sail", "salad", "salmon", "salon", "salt", "salute", "same",
    "sample", "sand", "satisfy", "satoshi", "sauce", "sausage", "save", "say",
    "scale", "scan", "scare", "scatter", "scene", "scheme", "school", "science",
    "scissors", "scorpion", "scout", "scrap", "screen", "script", "scrub", "sea",
    "search", "season", "seat", "second", "secret", "section", "security", "seed",
    "seek", "segment", "select", "sell", "seminar", "senior", "sense", "sentence",
    "series", "service", "session", "settle", "setup", "seven", "shadow", "shaft",
    "shallow", "share", "shed", "shell", "sheriff", "shield", "shift", "shine",
    "ship", "shiver", "shock", "shoe", "shoot", "shop", "short", "shoulder",
    "shove", "shrimp", "shrug", "shuffle", "shy", "sibling", "sick", "side",
    "siege", "sight", "sign", "silent", "silk", "silly", "silver", "similar",
    "simple", "since", "sing", "siren", "sister", "situate", "six", "size",
    "skate", "sketch", "ski", "skill", "skin", "skirt", "skull", "slab",
    "slam", "sleep", "slender", "slice", "slide", "slight", "slim", "slogan",
    "slot", "slow", "slush", "small", "smart", "smile", "smoke", "smooth",
    "snack", "snake", "snap", "sniff", "snow", "soap", "soccer", "social",
    "sock", "soda", "soft", "solar", "soldier", "solid", "solution", "solve",
    "someone", "song", "soon", "sorry", "sort", "soul", "sound", "soup",
    "source", "south", "space", "spare", "spatial", "spawn", "speak", "special",
    "speed", "spell", "spend", "sphere", "spice", "spider", "spike", "spin",
    "spirit", "split", "spoil", "sponsor", "spoon", "sport", "spot", "spray",
    "spread", "spring", "spy", "square", "squeeze", "squirrel", "stable", "stadium",
    "staff", "stage", "stairs", "stamp", "stand", "start", "state", "stay",
    "steak", "steel", "stem", "step", "stereo", "stick", "still", "sting",
    "stock", "stomach", "stone", "stool", "story", "stove", "strategy", "street",
    "strike", "strong", "struggle", "student", "stuff", "stumble", "style", "subject",
    "submit", "subway", "success", "such", "sudden", "suffer", "sugar", "suggest",
    "suit", "summer", "sun", "sunny", "sunset", "super", "supply", "supreme",
    "sure", "surface", "surge", "surprise", "surround", "survey", "suspect", "sustain",
    "swallow", "swamp", "swap", "swarm", "swear", "sweet", "swift", "swim",
    "swing", "switch", "sword", "symbol", "symptom", "syrup", "system", "table",
    "tackle", "tag", "tail", "talent", "talk", "tank", "tape", "target",
    "task", "taste", "tattoo", "taxi", "teach", "team", "tell", "ten",
    "tenant", "tennis", "tent", "term", "test", "text", "thank", "that",
    "theme", "then", "theory", "there", "they", "thing", "this", "thought",
    "three", "thrive", "throw", "thumb", "thunder", "ticket", "tide", "tiger",
    "tilt", "timber", "time", "tiny", "tip", "tired", "tissue", "title",
    "toast", "tobacco", "today", "toddler", "toe", "together", "toilet", "token",
    "tomato", "tomorrow", "tone", "tongue", "tonight", "tool", "tooth", "top",
    "topic", "topple", "torch", "tornado", "tortoise", "toss", "total", "tourist",
    "toward", "tower", "town", "toy", "track", "trade", "traffic", "tragic",
    "train", "transfer", "trap", "trash", "travel", "tray", "treat", "tree",
    "trend", "trial", "tribe", "trick", "trigger", "trim", "trip", "trophy",
    "trouble", "truck", "true", "truly", "trumpet", "trust", "truth", "try",
    "tube", "tuition", "tumble", "tuna", "tunnel", "turkey", "turn", "turtle",
    "twelve", "twenty", "twice", "twin", "twist", "two", "type", "typical",
    "ugly", "umbrella", "unable", "unaware", "uncle", "uncover", "under", "undo",
    "unfair", "unfold", "unhappy", "uniform", "unique", "unit", "universe", "unknown",
    "unlock", "until", "unusual", "unveil", "update", "upgrade", "uphold", "upon",
    "upper", "upset", "urban", "urge", "usage", "use", "used", "useful",
    "useless", "usual", "utility", "vacant", "vacuum", "vague", "valid", "valley",
    "valve", "van", "vanish", "vapor", "various", "vast", "vault", "vehicle",
    "velvet", "vendor", "venture", "venue", "verb", "verify", "version", "very",
    "vessel", "veteran", "viable", "vibrant", "vicious", "victory", "video", "view",
    "village", "vintage", "violin", "virtual", "virus", "visa", "visit", "visual",
    "vital", "vivid", "vocal", "voice", "void", "volcano", "volume", "vote",
    "voyage", "wage", "wagon", "wait", "walk", "wall", "walnut", "want",
    "warfare", "warm", "warrior", "wash", "wasp", "waste", "water", "wave",
    "way", "wealth", "weapon", "wear", "weasel", "weather", "web", "wedding",
    "weekend", "weird", "welcome", "west", "wet", "whale", "what", "wheat",
    "wheel", "when", "where", "whip", "whisper", "wide", "width", "wife",
    "wild", "will", "win", "window", "wine", "wing", "wink", "winner",
    "winter", "wire", "wisdom", "wise", "wish", "witness", "wolf", "woman",
    "wonder", "wood", "wool", "word", "work", "world", "worry", "worth",
    "wrap", "wreck", "wrestle", "wrist", "write", "wrong", "yard", "year",
    "yellow", "you", "young", "youth", "zebra", "zero", "zone", "zoo",
];

/// Android's phrase normalisation before key derivation: trim,
/// collapse any whitespace run to one space, lower-case. (Kotlin
/// `lowercase()` is locale-invariant; BIP-39 words are ASCII, so
/// ASCII lower-casing here is equivalent for any valid phrase.)
pub fn normalize_phrase(phrase: &str) -> String {
    phrase
        .split_whitespace()
        .map(|w| w.to_ascii_lowercase())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Entropy -> 24-word BIP-39 phrase (Android `Bip39.encodeWith`).
pub fn phrase_from_entropy(entropy: &[u8; PHRASE_ENTROPY_BYTES]) -> String {
    let checksum = sha256(entropy)[0];
    // 264 bits: 256 entropy bits then the 8 checksum bits, MSB first.
    let bit = |i: usize| -> u16 {
        if i < 256 {
            ((entropy[i / 8] >> (7 - (i % 8))) & 1) as u16
        } else {
            ((checksum >> (7 - (i - 256))) & 1) as u16
        }
    };
    (0..PHRASE_WORDS)
        .map(|w| {
            let mut index = 0u16;
            for b in 0..11 {
                index = (index << 1) | bit(w * 11 + b);
            }
            BIP39_WORDS[index as usize]
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// New random chain phrase. Show once; it is the only credential.
pub fn generate_phrase() -> String {
    let bytes = random_bytes(PHRASE_ENTROPY_BYTES);
    let mut entropy = [0u8; PHRASE_ENTROPY_BYTES];
    entropy.copy_from_slice(&bytes);
    let phrase = phrase_from_entropy(&entropy);
    wipe(&mut entropy);
    phrase
}

/// Parse + validate a phrase (word count, wordlist membership and
/// checksum), as Android does when joining a chain. Returns the
/// normalised phrase, which is what key derivation consumes.
pub fn validate_phrase(phrase: &str) -> Result<String> {
    let normalized = normalize_phrase(phrase);
    let words: Vec<&str> = normalized.split(' ').filter(|w| !w.is_empty()).collect();
    if words.len() != PHRASE_WORDS {
        return Err(invalid(format!(
            "sync phrase must be {PHRASE_WORDS} words (got {})",
            words.len()
        )));
    }
    let mut indexes = [0u16; PHRASE_WORDS];
    for (i, word) in words.iter().enumerate() {
        indexes[i] = BIP39_WORDS
            .iter()
            .position(|w| w == word)
            .ok_or_else(|| invalid(format!("word {} is not in the BIP-39 wordlist", i + 1)))?
            as u16;
    }
    let mut entropy = [0u8; PHRASE_ENTROPY_BYTES];
    for i in 0..256 {
        let word = indexes[i / 11];
        let bit = ((word >> (10 - (i % 11))) & 1) as u8;
        entropy[i / 8] |= bit << (7 - (i % 8));
    }
    let rebuilt = phrase_from_entropy(&entropy);
    wipe(&mut entropy);
    if rebuilt != normalized {
        return Err(invalid(
            "sync phrase checksum mismatch — check for a mistyped word",
        ));
    }
    Ok(normalized)
}

/// Chain key from a phrase (Android `SyncTransport.deriveKey`).
/// Like Android, this does not itself validate the phrase — call
/// [`validate_phrase`] first when the phrase came from the user.
pub fn key_from_phrase(phrase: &str) -> [u8; 32] {
    let normalized = normalize_phrase(phrase);
    let derived = pbkdf2_hmac_sha256(
        normalized.as_bytes(),
        PBKDF2_SALT,
        PBKDF2_ITERATIONS,
        32,
    );
    let mut key = [0u8; 32];
    key.copy_from_slice(&derived);
    key
}

/// Discovery tag for a chain key: first 8 bytes of
/// `SHA-256(key || "tag")`, hex. Anyone on the LAN who sees the
/// advert learns this tag; it identifies the chain, not a device,
/// and cannot be reversed to the key.
pub fn service_tag(key: &[u8; 32]) -> String {
    let mut material = Vec::with_capacity(35);
    material.extend_from_slice(key);
    material.extend_from_slice(b"tag");
    to_hex(&sha256(&material)[..8])
}

/// mDNS instance name Android advertises: `oxide-<tag>`. Android
/// may append a conflict suffix (e.g. `oxide-<tag> (2)`); its
/// discovery accepts any instance name with this prefix, and a
/// desktop browser of the service must do the same.
pub fn service_instance_name(key: &[u8; 32]) -> String {
    format!("oxide-{}", service_tag(key))
}

// ------------------------------------------------- AES-256-GCM (hand-rolled)
//
// Encrypt-only AES-256 (GCM never decrypts blocks) + GHASH, per
// FIPS-197 and NIST SP 800-38D. The S-box is generated from its
// algebraic definition once, so there is no 256-entry table to
// mistype. See the module docs for the audit caveat.

fn gf_mul(mut a: u8, mut b: u8) -> u8 {
    let mut product = 0u8;
    while b != 0 {
        if b & 1 != 0 {
            product ^= a;
        }
        let carry = a & 0x80;
        a <<= 1;
        if carry != 0 {
            a ^= 0x1b;
        }
        b >>= 1;
    }
    product
}

fn sbox() -> &'static [u8; 256] {
    static SBOX: std::sync::OnceLock<[u8; 256]> = std::sync::OnceLock::new();
    SBOX.get_or_init(|| {
        let mut table = [0u8; 256];
        for (i, slot) in table.iter_mut().enumerate() {
            // Multiplicative inverse in GF(2^8) (0 maps to 0), then
            // the AES affine transform.
            let x = i as u8;
            let inverse = if x == 0 {
                0
            } else {
                let mut result = 1u8;
                let mut base = x;
                let mut exponent = 254u16;
                while exponent > 0 {
                    if exponent & 1 == 1 {
                        result = gf_mul(result, base);
                    }
                    base = gf_mul(base, base);
                    exponent >>= 1;
                }
                result
            };
            *slot = inverse
                ^ inverse.rotate_left(1)
                ^ inverse.rotate_left(2)
                ^ inverse.rotate_left(3)
                ^ inverse.rotate_left(4)
                ^ 0x63;
        }
        table
    })
}

struct Aes256 {
    round_keys: [[u8; 16]; 15],
}

impl Aes256 {
    fn new(key: &[u8; 32]) -> Self {
        let sbox = sbox();
        // Key expansion: 60 words (Nk=8, Nr=14).
        let mut words = [[0u8; 4]; 60];
        for i in 0..8 {
            words[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]];
        }
        const RCON: [u8; 7] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40];
        for i in 8..60 {
            let mut temp = words[i - 1];
            if i % 8 == 0 {
                temp = [
                    sbox[temp[1] as usize] ^ RCON[i / 8 - 1],
                    sbox[temp[2] as usize],
                    sbox[temp[3] as usize],
                    sbox[temp[0] as usize],
                ];
            } else if i % 8 == 4 {
                temp = [
                    sbox[temp[0] as usize],
                    sbox[temp[1] as usize],
                    sbox[temp[2] as usize],
                    sbox[temp[3] as usize],
                ];
            }
            for j in 0..4 {
                words[i][j] = words[i - 8][j] ^ temp[j];
            }
        }
        let mut round_keys = [[0u8; 16]; 15];
        for round in 0..15 {
            for word in 0..4 {
                round_keys[round][4 * word..4 * word + 4]
                    .copy_from_slice(&words[4 * round + word]);
            }
        }
        Aes256 { round_keys }
    }

    fn encrypt_block(&self, block: &[u8; 16]) -> [u8; 16] {
        let sbox = sbox();
        // State is column-major: state[row + 4*col], as in FIPS-197.
        let mut state = *block;
        let add_round_key = |state: &mut [u8; 16], round: usize| {
            for i in 0..16 {
                state[i] ^= self.round_keys[round][i];
            }
        };
        add_round_key(&mut state, 0);
        for round in 1..14 {
            for byte in state.iter_mut() {
                *byte = sbox[*byte as usize];
            }
            shift_rows(&mut state);
            mix_columns(&mut state);
            add_round_key(&mut state, round);
        }
        for byte in state.iter_mut() {
            *byte = sbox[*byte as usize];
        }
        shift_rows(&mut state);
        add_round_key(&mut state, 14);
        state
    }
}

fn shift_rows(state: &mut [u8; 16]) {
    let old = *state;
    for row in 0..4 {
        for col in 0..4 {
            state[row + 4 * col] = old[row + 4 * ((col + row) % 4)];
        }
    }
}

fn mix_columns(state: &mut [u8; 16]) {
    for col in 0..4 {
        let i = 4 * col;
        let (a, b, c, d) = (state[i], state[i + 1], state[i + 2], state[i + 3]);
        state[i] = gf_mul(a, 2) ^ gf_mul(b, 3) ^ c ^ d;
        state[i + 1] = a ^ gf_mul(b, 2) ^ gf_mul(c, 3) ^ d;
        state[i + 2] = a ^ b ^ gf_mul(c, 2) ^ gf_mul(d, 3);
        state[i + 3] = gf_mul(a, 3) ^ b ^ c ^ gf_mul(d, 2);
    }
}

/// GHASH multiplication in GF(2^128) (SP 800-38D Algorithm 2,
/// bit-reflected representation).
fn ghash_mul(x: &[u8; 16], h: &[u8; 16]) -> [u8; 16] {
    let mut z = [0u8; 16];
    let mut v = *h;
    for i in 0..128 {
        if (x[i / 8] >> (7 - (i % 8))) & 1 == 1 {
            for j in 0..16 {
                z[j] ^= v[j];
            }
        }
        let lsb = v[15] & 1;
        for j in (1..16).rev() {
            v[j] = (v[j] >> 1) | (v[j - 1] << 7);
        }
        v[0] >>= 1;
        if lsb == 1 {
            v[0] ^= 0xe1;
        }
    }
    z
}

fn ghash(h: &[u8; 16], aad: &[u8], ciphertext: &[u8]) -> [u8; 16] {
    let mut y = [0u8; 16];
    let absorb = |y: &mut [u8; 16], data: &[u8]| {
        for chunk in data.chunks(16) {
            for (i, byte) in chunk.iter().enumerate() {
                y[i] ^= byte;
            }
            *y = ghash_mul(y, h);
        }
    };
    absorb(&mut y, aad);
    absorb(&mut y, ciphertext);
    let mut lengths = [0u8; 16];
    lengths[..8].copy_from_slice(&((aad.len() as u64) * 8).to_be_bytes());
    lengths[8..].copy_from_slice(&((ciphertext.len() as u64) * 8).to_be_bytes());
    for i in 0..16 {
        y[i] ^= lengths[i];
    }
    ghash_mul(&y, h)
}

/// AES-256-GCM seal with a caller-supplied IV. Output is
/// `ciphertext || tag(16)`; the caller prepends the IV (Android's
/// frame layout). NEVER reuse an IV under one key.
fn aes256_gcm_seal(key: &[u8; 32], iv: &[u8; 12], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
    let aes = Aes256::new(key);
    let h = aes.encrypt_block(&[0u8; 16]);
    let mut j0 = [0u8; 16];
    j0[..12].copy_from_slice(iv);
    j0[15] = 1;
    let mut ciphertext = Vec::with_capacity(plaintext.len() + 16);
    let mut counter = 1u32;
    for chunk in plaintext.chunks(16) {
        counter = counter.wrapping_add(1);
        let mut counter_block = j0;
        counter_block[12..].copy_from_slice(&counter.to_be_bytes());
        let keystream = aes.encrypt_block(&counter_block);
        ciphertext.extend(chunk.iter().zip(keystream.iter()).map(|(a, b)| a ^ b));
    }
    let s = ghash(&h, aad, &ciphertext);
    let mask = aes.encrypt_block(&j0);
    ciphertext.extend(s.iter().zip(mask.iter()).map(|(a, b)| a ^ b));
    ciphertext
}

/// Open `ciphertext || tag(16)`. The tag is verified (constant-time)
/// before any decryption; every failure is the same opaque error.
fn aes256_gcm_open(
    key: &[u8; 32],
    iv: &[u8; 12],
    sealed: &[u8],
    aad: &[u8],
) -> Result<Vec<u8>> {
    if sealed.len() < 16 {
        return Err(invalid("sealed frame too short"));
    }
    let (ciphertext, tag) = sealed.split_at(sealed.len() - 16);
    let aes = Aes256::new(key);
    let h = aes.encrypt_block(&[0u8; 16]);
    let mut j0 = [0u8; 16];
    j0[..12].copy_from_slice(iv);
    j0[15] = 1;
    let s = ghash(&h, aad, ciphertext);
    let mask = aes.encrypt_block(&j0);
    let expected: Vec<u8> = s.iter().zip(mask.iter()).map(|(a, b)| a ^ b).collect();
    if !constant_time_eq(&expected, tag) {
        return Err(invalid("authentication failed"));
    }
    let mut plaintext = Vec::with_capacity(ciphertext.len());
    let mut counter = 1u32;
    for chunk in ciphertext.chunks(16) {
        counter = counter.wrapping_add(1);
        let mut counter_block = j0;
        counter_block[12..].copy_from_slice(&counter.to_be_bytes());
        let keystream = aes.encrypt_block(&counter_block);
        plaintext.extend(chunk.iter().zip(keystream.iter()).map(|(a, b)| a ^ b));
    }
    Ok(plaintext)
}

// ------------------------------------------------------- envelope + session

/// org.json `optString` coercion: strings as-is, numbers/booleans
/// stringified, anything else (incl. missing/null) empty.
fn json_opt_string(v: &Value, key: &str) -> String {
    match v.get(key) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Bool(b)) => b.to_string(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

/// org.json `optLong`/`optInt` coercion: numbers truncate toward
/// zero, numeric strings parse, anything else is the fallback.
fn json_opt_i64(v: &Value, key: &str) -> i64 {
    match v.get(key) {
        Some(Value::Number(n)) => n.as_i64().unwrap_or_else(|| n.as_f64().unwrap_or(0.0) as i64),
        Some(Value::String(s)) => s.parse::<i64>().unwrap_or(0),
        _ => 0,
    }
}

/// One chain membership for a sync round: the derived key, this
/// round's run id (advertised in TXT `id=` and sent as envelope
/// `rid`), and the process-wide replay cache. Android keeps the
/// seen-nonce cache in a static shared by every round of the
/// process; a desktop shell should likewise keep ONE `AndroidSync`
/// (or share one via `Arc`) for the process lifetime rather than
/// constructing a fresh one per round, or replay defence resets.
/// The run id, however, is per-round on Android — call
/// [`AndroidSync::rotate_run_id`] at the start of each round.
pub struct AndroidSync {
    key: [u8; 32],
    run_id: Mutex<String>,
    seen_nonces: Mutex<HashMap<String, i64>>,
}

impl std::fmt::Debug for AndroidSync {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AndroidSync")
            .field("service_instance", &self.service_instance_name())
            .finish_non_exhaustive()
    }
}

impl AndroidSync {
    /// Join a chain from the user-entered phrase (validated first,
    /// so a typo is reported instead of silently syncing with
    /// nobody).
    pub fn from_phrase(phrase: &str) -> Result<Self> {
        let normalized = validate_phrase(phrase)?;
        Ok(Self::with_key(key_from_phrase(&normalized)))
    }

    /// From an already-derived key (e.g. one the shell stored in the
    /// OS keychain so the phrase itself is never persisted).
    pub fn with_key(key: [u8; 32]) -> Self {
        AndroidSync {
            key,
            run_id: Mutex::new(to_hex(&random_bytes(8))),
            seen_nonces: Mutex::new(HashMap::new()),
        }
    }

    pub fn service_tag(&self) -> String {
        service_tag(&self.key)
    }

    /// Instance name to advertise/browse for (`oxide-<tag>` prefix).
    pub fn service_instance_name(&self) -> String {
        service_instance_name(&self.key)
    }

    /// TXT `id=` value for this round; peers skip an advert whose
    /// id equals their own run id (that is themselves).
    pub fn run_id(&self) -> String {
        self.run_id.lock().unwrap().clone()
    }

    pub fn rotate_run_id(&self) {
        *self.run_id.lock().unwrap() = to_hex(&random_bytes(8));
    }

    /// True if a discovered advert is our own (same TXT id). Android
    /// additionally skips an advert pointing at its own address and
    /// listening port; the shell should apply that check too, since
    /// it owns the addresses.
    pub fn is_own_advert(&self, txt_id: Option<&str>) -> bool {
        txt_id == Some(self.run_id().as_str())
    }

    /// Encrypt one envelope frame (`iv || ciphertext || tag`).
    /// `chal` is the recipient's challenge, `peer` is ours —
    /// Android's field naming, kept so frames are identical.
    fn encrypt_envelope(
        &self,
        kind: &str,
        recipient_chal: &str,
        own_chal: &str,
        data: &str,
        ts_ms: i64,
    ) -> Vec<u8> {
        let iv_bytes = random_bytes(12);
        let mut iv = [0u8; 12];
        iv.copy_from_slice(&iv_bytes);
        self.encrypt_envelope_with_iv(kind, recipient_chal, own_chal, data, ts_ms, &iv)
    }

    fn encrypt_envelope_with_iv(
        &self,
        kind: &str,
        recipient_chal: &str,
        own_chal: &str,
        data: &str,
        ts_ms: i64,
        iv: &[u8; 12],
    ) -> Vec<u8> {
        let envelope = json!({
            "rid": self.run_id(),
            "ts": ts_ms,
            "kind": kind,
            "chal": recipient_chal,
            "peer": own_chal,
            "data": data,
        });
        let mut frame = iv.to_vec();
        frame.extend(aes256_gcm_seal(
            &self.key,
            iv,
            envelope.to_string().as_bytes(),
            SYNC_AAD,
        ));
        frame
    }

    /// Decrypt and authenticate one envelope frame for this
    /// connection, mirroring Android `decrypt`: right kind, bound to
    /// our challenge and the peer's hello challenge, not our own
    /// run id, fresh timestamp, `(rid, IV)` not seen before.
    /// Returns the `data` string; `None` for every failure, so a
    /// caller cannot build an oracle out of error kinds.
    fn decrypt_envelope(
        &self,
        frame: &[u8],
        kind: &str,
        own_chal: &str,
        peer_chal: &str,
        now: i64,
    ) -> Option<String> {
        if frame.len() < 13 {
            return None;
        }
        let (iv_bytes, sealed) = frame.split_at(12);
        let mut iv = [0u8; 12];
        iv.copy_from_slice(iv_bytes);
        let plain = aes256_gcm_open(&self.key, &iv, sealed, SYNC_AAD).ok()?;
        let json: Value = serde_json::from_slice(&plain).ok()?;
        let rid = json_opt_string(&json, "rid");
        let ts = json_opt_i64(&json, "ts");
        if rid.is_empty() || rid == self.run_id() {
            return None;
        }
        if json_opt_string(&json, "kind") != kind {
            return None;
        }
        if json_opt_string(&json, "chal") != own_chal
            || json_opt_string(&json, "peer") != peer_chal
        {
            return None;
        }
        if (now - ts).abs() > REPLAY_WINDOW_MS {
            return None;
        }
        let iv_tag = format!("{rid}:{}", to_hex(iv_bytes));
        {
            let mut seen = self.seen_nonces.lock().unwrap();
            seen.retain(|_, seen_ts| now - *seen_ts <= REPLAY_WINDOW_MS);
            if seen.contains_key(&iv_tag) {
                return None;
            }
            if seen.len() >= MAX_SEEN_NONCES {
                // Only authenticated frames reach here; evict the
                // oldest rather than rejecting a legitimate peer.
                if let Some(oldest) = seen
                    .iter()
                    .min_by_key(|(_, ts)| **ts)
                    .map(|(k, _)| k.clone())
                {
                    seen.remove(&oldest);
                }
            }
            seen.insert(iv_tag, ts);
        }
        // Android: `data` must be present and a JSON string.
        match json.get("data") {
            Some(Value::String(s)) => Some(s.clone()),
            _ => None,
        }
    }

    /// Connect to a discovered peer and run one exchange.
    pub fn connect_and_exchange(&self, addr: SocketAddr, payload: &str) -> Result<String> {
        let stream = TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT)
            .map_err(|e| io_err(&addr.to_string(), e))?;
        self.exchange(stream, payload)
    }

    /// One authenticated exchange over a connected stream (either
    /// direction: Android runs the identical steps whether it
    /// dialled or accepted). Sends `payload` (a [`build_payload`]
    /// string) and returns the peer's payload string for
    /// [`parse_payload`]. The stream is consumed and closed.
    pub fn exchange(&self, stream: TcpStream, payload: &str) -> Result<String> {
        self.exchange_at(stream, payload, now_ms())
    }

    fn exchange_at(&self, stream: TcpStream, payload: &str, now: i64) -> Result<String> {
        // Obvious oversize fails before the handshake; the exact
        // frame size is checked again once the envelope is built.
        if payload.len() > MAX_DATA_FRAME {
            return Err(invalid(format!(
                "sync payload of {} bytes exceeds the {MAX_DATA_FRAME}-byte frame cap; \
                 send fewer types or items",
                payload.len()
            )));
        }
        let _ = stream.set_nodelay(true);
        let own_chal = to_hex(&random_bytes(16));
        let hello = json!({ "v": ANDROID_WIRE_VERSION, "chal": own_chal })
            .to_string()
            .into_bytes();
        let peer_hello = phase(&stream, &hello, MAX_HELLO_FRAME)?;
        let peer_json: Value = serde_json::from_slice(&peer_hello)
            .map_err(|_| invalid("sync peer hello is not JSON"))?;
        if json_opt_i64(&peer_json, "v") != ANDROID_WIRE_VERSION {
            return Err(invalid("sync peer is not speaking wire format v3"));
        }
        let peer_chal = json_opt_string(&peer_json, "chal");
        if peer_chal.len() != 32
            || peer_chal == own_chal
            || !peer_chal
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        {
            return Err(invalid("sync peer sent an invalid challenge"));
        }
        // Auth first: prove the phrase both ways before any payload.
        let auth = self.encrypt_envelope("auth", &peer_chal, &own_chal, "", now);
        let peer_auth = phase(&stream, &auth, MAX_AUTH_FRAME)?;
        if self
            .decrypt_envelope(&peer_auth, "auth", &own_chal, &peer_chal, now)
            .is_none()
        {
            return Err(invalid("sync peer failed phrase authentication"));
        }
        let outgoing = self.encrypt_envelope("data", &peer_chal, &own_chal, payload, now);
        if outgoing.len() > MAX_DATA_FRAME {
            return Err(invalid(format!(
                "sync payload frame of {} bytes exceeds the {MAX_DATA_FRAME}-byte cap; \
                 send fewer types or items",
                outgoing.len()
            )));
        }
        let frame = phase(&stream, &outgoing, MAX_DATA_FRAME)?;
        self.decrypt_envelope(&frame, "data", &own_chal, &peer_chal, now)
            .ok_or_else(|| invalid("sync peer payload failed authentication"))
    }
}

impl Drop for AndroidSync {
    fn drop(&mut self) {
        wipe(&mut self.key);
    }
}

fn io_err(context: &str, source: io::Error) -> DataError {
    DataError::io(PathBuf::from(format!("android-sync://{context}")), source)
}

/// Write one length-prefixed frame (`u32` BE payload length, no
/// type byte — Android `DataOutputStream.writeInt`).
fn write_frame<W: Write>(w: &mut W, payload: &[u8]) -> io::Result<()> {
    w.write_all(&(payload.len() as u32).to_be_bytes())?;
    w.write_all(payload)?;
    w.flush()
}

/// One symmetric phase: write our frame on a helper thread while
/// reading the peer's, under one deadline, so a slow-drip or
/// non-reading peer cannot pin us past it (Android `phase`).
fn phase(stream: &TcpStream, outgoing: &[u8], max_frame: usize) -> Result<Vec<u8>> {
    let deadline = Instant::now() + PHASE_TIMEOUT;
    let mut writer_stream = stream
        .try_clone()
        .map_err(|e| io_err("phase setup", e))?;
    let outgoing = outgoing.to_vec();
    let writer = std::thread::Builder::new()
        .name("oxide-android-sync-writer".into())
        .spawn(move || write_frame(&mut writer_stream, &outgoing))
        .map_err(|e| io_err("writer thread", e))?;

    let read_result = read_frame(stream, max_frame, deadline);
    let frame = match read_result {
        Ok(frame) => frame,
        Err(e) => {
            // Unblock a writer stuck on a peer that is not reading.
            let _ = stream.shutdown(Shutdown::Both);
            let _ = writer.join();
            return Err(e);
        }
    };
    // Our frame must also be fully written within the deadline;
    // poll the writer rather than joining past it.
    loop {
        if writer.is_finished() {
            return match writer.join() {
                Ok(Ok(())) => Ok(frame),
                Ok(Err(e)) => Err(io_err("write", e)),
                Err(_) => Err(invalid("sync writer thread panicked")),
            };
        }
        if Instant::now() >= deadline {
            let _ = stream.shutdown(Shutdown::Both);
            let _ = writer.join();
            return Err(invalid("sync peer did not read our frame in time"));
        }
        std::thread::sleep(Duration::from_millis(2));
    }
}

fn read_frame(stream: &TcpStream, max_frame: usize, deadline: Instant) -> Result<Vec<u8>> {
    let mut reader = stream;
    let mut header = [0u8; 4];
    read_exact_before(&mut reader, stream, &mut header, deadline)?;
    let len = u32::from_be_bytes(header) as usize;
    // Android accepts 1..=maxFrame (a signed readInt, so lengths
    // with the top bit set are negative and rejected there too).
    if len == 0 || len > max_frame {
        return Err(invalid(format!(
            "sync frame length {len} outside 1..={max_frame}"
        )));
    }
    let mut payload = vec![0u8; len];
    read_exact_before(&mut reader, stream, &mut payload, deadline)?;
    Ok(payload)
}

fn read_exact_before(
    reader: &mut &TcpStream,
    stream: &TcpStream,
    buf: &mut [u8],
    deadline: Instant,
) -> Result<()> {
    let mut filled = 0;
    while filled < buf.len() {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(invalid("sync phase deadline exceeded"));
        }
        stream
            .set_read_timeout(Some(remaining.min(PHASE_TIMEOUT)))
            .map_err(|e| io_err("read setup", e))?;
        match reader.read(&mut buf[filled..]) {
            Ok(0) => return Err(invalid("sync peer closed mid-frame")),
            Ok(n) => filled += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(io_err("read", e)),
        }
    }
    Ok(())
}

// ------------------------------------------------------------ payload v1
//
// Mirror of Android `sync_engine.dart`. Items stay as JSON objects
// (`Map<String, Value>`) with exactly Android's field names, so a
// payload built here is byte-for-byte the same shape Android builds
// (key order aside, which neither side depends on) and a plan can
// be applied by the shell without a translation layer.

/// Sync data types (Android `SyncTypes`). Each has its own switch;
/// shield exceptions and history are privacy-sensitive and default
/// OFF on Android — keep that default on desktop too.
pub mod types {
    pub const BOOKMARKS: &str = "bookmarks";
    pub const TABS: &str = "tabs";
    pub const SETTINGS: &str = "settings";
    pub const SPEED_DIAL: &str = "speed_dial";
    pub const READING_LIST: &str = "reading_list";
    pub const SHIELD_EXCEPTIONS: &str = "shield_exceptions";
    pub const HISTORY: &str = "history";
    /// Send-to-device (Chrome/Brave style): tabs/links explicitly
    /// sent to a paired device on the same Wi-Fi. No server.
    pub const SEND_TO_DEVICE: &str = "send_to_device";
    pub const ALL: [&str; 8] = [
        BOOKMARKS,
        TABS,
        SETTINGS,
        SPEED_DIAL,
        READING_LIST,
        SHIELD_EXCEPTIONS,
        HISTORY,
        SEND_TO_DEVICE,
    ];
    pub const DEFAULT_ON: [&str; 6] = [
        BOOKMARKS, TABS, SETTINGS, SPEED_DIAL, READING_LIST, SEND_TO_DEVICE,
    ];
}

pub const MAX_ITEMS: usize = 5000;
pub const MAX_PAYLOAD_CHARS: usize = 10_000_000;
pub const MAX_CLOCK_SKEW_MS: i64 = 5 * 60 * 1000;
const MAX_URL_CHARS: usize = 8192;
const MAX_TITLE_CHARS: usize = 512;
const MAX_TABS: usize = 100;
const MAX_HISTORY_SYNC: usize = 500;
const MAX_READING_SYNC: usize = 500;
const MAX_SHIELD_HOSTS: usize = 1000;
pub const MAX_SENT_TABS: usize = 20;

pub type Item = Map<String, Value>;

/// A payload received from another device, after checks.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AndroidPeerPayload {
    pub types: HashSet<String>,
    pub bookmarks: Vec<Item>,
    pub speed_dials: Vec<Item>,
    pub settings: Option<Item>,
    pub settings_at: i64,
    pub tabs: Vec<Item>,
    pub reading_list: Vec<Item>,
    pub shield_exceptions: Vec<String>,
    pub history: Vec<Item>,
    pub sent_tabs: Vec<Item>,
}

/// What to apply locally after a merge (Android `SyncPlan`).
/// `tabs` is `None` when tabs did not sync, `Some` (possibly empty)
/// when they did — the list replaces the "tabs from other devices"
/// display, it is never merged into local tabs.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AndroidSyncPlan {
    pub bookmarks: Vec<Item>,
    pub speed_dials: Vec<Item>,
    pub settings: Option<Item>,
    pub settings_at: i64,
    pub tabs: Option<Vec<Item>>,
    pub reading_list: Vec<Item>,
    pub shield_exceptions: Vec<String>,
    pub history: Vec<Item>,
    /// Sent tabs to surface (inbox/notification). Dedupe by `id`
    /// against persisted seen-ids is the shell's job.
    pub sent_tabs: Vec<Item>,
}

/// Local data offered to [`build_payload`]. Only sections whose type
/// is enabled are read. Private/Tor tabs and onion URLs must never
/// be put in `tabs` by the caller (Android filters them before
/// building; the sanitisers here also drop onion reading/history
/// rows, but tab filtering is the caller's duty as on Android).
#[derive(Debug)]
pub struct AndroidPayloadInput<'a> {
    pub types: &'a HashSet<String>,
    pub bookmarks: &'a [Item],
    pub speed_dials: &'a [Item],
    pub settings: &'a Item,
    pub settings_at: i64,
    pub tabs: &'a [Item],
    pub reading_list: &'a [Item],
    pub shield_exceptions: &'a [String],
    pub history: &'a [Item],
    pub sent_tabs: &'a [Item],
    pub now_ms: i64,
}

impl<'a> Default for AndroidPayloadInput<'a> {
    fn default() -> Self {
        static EMPTY_SET: std::sync::OnceLock<HashSet<String>> = std::sync::OnceLock::new();
        static EMPTY_ITEM: std::sync::OnceLock<Item> = std::sync::OnceLock::new();
        AndroidPayloadInput {
            types: EMPTY_SET.get_or_init(HashSet::new),
            bookmarks: &[],
            speed_dials: &[],
            settings: EMPTY_ITEM.get_or_init(Item::new),
            settings_at: 0,
            tabs: &[],
            reading_list: &[],
            shield_exceptions: &[],
            history: &[],
            sent_tabs: &[],
            now_ms: 0,
        }
    }
}

/// Build the payload JSON string for other devices. Sanitisation is
/// applied on the way out exactly as Android does, so what we send
/// is exactly what a receiver would apply.
pub fn build_payload(input: &AndroidPayloadInput<'_>) -> String {
    let mut enabled: Vec<&str> = types::ALL
        .iter()
        .copied()
        .filter(|t| input.types.contains(*t))
        .collect();
    enabled.sort_unstable();
    let mut out = Map::new();
    out.insert("v".into(), json!(ANDROID_PAYLOAD_VERSION));
    out.insert("at".into(), json!(input.now_ms));
    out.insert("types".into(), json!(enabled));
    let has = |t: &str| input.types.contains(t);
    if has(types::BOOKMARKS) {
        out.insert(
            "bookmarks".into(),
            Value::Array(items_to_values(sanitise_bookmarks(input.bookmarks, input.now_ms))),
        );
    }
    if has(types::SPEED_DIAL) {
        out.insert(
            "speed_dial".into(),
            Value::Array(items_to_values(sanitise_dials(input.speed_dials))),
        );
    }
    if has(types::SETTINGS) {
        out.insert(
            "settings".into(),
            Value::Object(sanitise_settings(input.settings)),
        );
        out.insert("settingsAt".into(), json!(input.settings_at.max(0)));
    }
    if has(types::TABS) {
        out.insert(
            "tabs".into(),
            Value::Array(items_to_values(sanitise_tabs(input.tabs))),
        );
    }
    if has(types::READING_LIST) {
        out.insert(
            "reading_list".into(),
            Value::Array(items_to_values(sanitise_reading(
                input.reading_list,
                input.now_ms,
            ))),
        );
    }
    if has(types::SHIELD_EXCEPTIONS) {
        out.insert(
            "shield_exceptions".into(),
            json!(sanitise_hosts(input.shield_exceptions)),
        );
    }
    if has(types::SEND_TO_DEVICE) {
        out.insert(
            "sent_tabs".into(),
            Value::Array(items_to_values(sanitise_sent_tabs(
                input.sent_tabs,
                input.now_ms,
            ))),
        );
    }
    if has(types::HISTORY) {
        out.insert(
            "history".into(),
            Value::Array(items_to_values(sanitise_history(
                input.history,
                input.now_ms,
            ))),
        );
    }
    Value::Object(out).to_string()
}

fn items_to_values(items: Vec<Item>) -> Vec<Value> {
    items.into_iter().map(Value::Object).collect()
}

/// Parse and check a peer payload. `None` when it is not a version 1
/// Oxide payload. Every field is type/range checked per entry; a
/// malformed entry is dropped, never passed through. A `settingsAt`
/// more than [`MAX_CLOCK_SKEW_MS`] in the future drops the settings
/// (other data still syncs); a within-skew future stamp is clamped
/// to `now_ms`.
pub fn parse_payload(raw: &str, now_ms: i64) -> Option<AndroidPeerPayload> {
    if utf16_len(raw) > MAX_PAYLOAD_CHARS {
        return None;
    }
    let parsed: Value = serde_json::from_str(raw).ok()?;
    let root = parsed.as_object()?;
    // Dart: `m['v'] != 1` with numeric equality, so 1.0 also passes.
    if root.get("v").and_then(Value::as_f64) != Some(ANDROID_PAYLOAD_VERSION as f64) {
        return None;
    }
    let peer_types: HashSet<String> = root
        .get("types")
        .and_then(Value::as_array)
        .map(|list| {
            list.iter()
                .take(16)
                .filter_map(Value::as_str)
                .filter(|t| types::ALL.contains(t))
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();

    let raw_items = |key: &str| -> Vec<Item> {
        root.get(key)
            .and_then(Value::as_array)
            .map(|list| {
                list.iter()
                    .filter_map(Value::as_object)
                    .take(MAX_ITEMS)
                    .cloned()
                    .collect()
            })
            .unwrap_or_default()
    };

    let (mut settings, mut settings_at) = (None, 0i64);
    if let (Some(raw_settings), Some(raw_at)) = (
        root.get("settings").and_then(Value::as_object),
        root.get("settingsAt").and_then(Value::as_f64),
    ) {
        if raw_at.is_finite() && raw_at >= 0.0 {
            let at = raw_at as i64;
            if at <= now_ms + MAX_CLOCK_SKEW_MS {
                let clean = sanitise_settings(raw_settings);
                if !clean.is_empty() {
                    settings = Some(clean);
                    settings_at = at.min(now_ms);
                }
            }
        }
    }

    let shield_raw: Vec<String> = root
        .get("shield_exceptions")
        .and_then(Value::as_array)
        .map(|list| {
            list.iter()
                .filter_map(Value::as_str)
                .take(MAX_ITEMS)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();

    Some(AndroidPeerPayload {
        types: peer_types,
        bookmarks: sanitise_bookmarks(&raw_items("bookmarks"), now_ms),
        speed_dials: sanitise_dials(&raw_items("speed_dial")),
        settings,
        settings_at,
        tabs: sanitise_tabs(&raw_items("tabs")),
        reading_list: sanitise_reading(&raw_items("reading_list"), now_ms),
        shield_exceptions: sanitise_hosts(&shield_raw),
        history: sanitise_history(&raw_items("history"), now_ms),
        sent_tabs: sanitise_sent_tabs(&raw_items("sent_tabs"), now_ms),
    })
}

/// Local state a peer payload is planned against.
#[derive(Debug)]
pub struct AndroidLocalState<'a> {
    pub types: &'a HashSet<String>,
    pub bookmarks: &'a [Item],
    pub speed_dials: &'a [Item],
    pub settings_at: i64,
    pub reading_list: &'a [Item],
    pub shield_exceptions: &'a HashSet<String>,
    pub history: &'a [Item],
    pub now_ms: i64,
}

impl<'a> Default for AndroidLocalState<'a> {
    fn default() -> Self {
        static EMPTY_SET: std::sync::OnceLock<HashSet<String>> = std::sync::OnceLock::new();
        AndroidLocalState {
            types: EMPTY_SET.get_or_init(HashSet::new),
            bookmarks: &[],
            speed_dials: &[],
            settings_at: 0,
            reading_list: &[],
            shield_exceptions: EMPTY_SET.get_or_init(HashSet::new),
            history: &[],
            now_ms: 0,
        }
    }
}

/// Merge plan, mirroring Android `SyncEngine.plan`: union by URL
/// (deletions do not sync), settings newer-wins as a whole, tabs
/// display-only, reading read-state OR-ed in, history rows that are
/// new or newer locally. A type applies only when both sides have
/// it enabled. Peer data is re-sanitised here even though
/// [`parse_payload`] already did, because a payload struct can also
/// be built directly.
pub fn plan_merge(peer: &AndroidPeerPayload, local: &AndroidLocalState<'_>) -> AndroidSyncPlan {
    let both = |t: &str| local.types.contains(t) && peer.types.contains(t);
    let now = local.now_ms;
    let mut plan = AndroidSyncPlan {
        settings_at: local.settings_at,
        ..Default::default()
    };

    if both(types::BOOKMARKS) {
        let mut known: HashSet<Value> = local
            .bookmarks
            .iter()
            .filter_map(|b| b.get("url").cloned())
            .collect();
        for bookmark in sanitise_bookmarks(&peer.bookmarks, now) {
            if known.insert(bookmark["url"].clone()) {
                plan.bookmarks.push(bookmark);
            }
        }
    }

    if both(types::SPEED_DIAL) {
        let mut known_urls: HashSet<Value> = local
            .speed_dials
            .iter()
            .filter_map(|d| d.get("url").cloned())
            .collect();
        let mut used_ids: HashSet<String> = local
            .speed_dials
            .iter()
            .filter_map(|d| d.get("id").and_then(Value::as_str).map(str::to_string))
            .collect();
        for raw in &peer.speed_dials {
            let Some(mut dial) = normalise_speed_dial(raw) else {
                continue;
            };
            if !known_urls.insert(dial["url"].clone()) {
                continue;
            }
            // A peer id colliding with an existing dial is re-keyed
            // deterministically from its URL (Android OX-171).
            let id = dial["id"].as_str().unwrap_or_default().to_string();
            if used_ids.contains(&id) {
                let url = dial["url"].as_str().unwrap_or_default();
                let base = format!("sync-{}-{}", url_host(url).unwrap_or_default(), url_hash(url));
                let mut candidate = base.clone();
                let mut n = 2;
                while used_ids.contains(&candidate) {
                    candidate = format!("{base}-{n}");
                    n += 1;
                }
                dial.insert("id".into(), json!(candidate.clone()));
                used_ids.insert(candidate);
            } else {
                used_ids.insert(id);
            }
            plan.speed_dials.push(dial);
        }
    }

    if both(types::SETTINGS)
        && peer.settings.is_some()
        && peer.settings_at > local.settings_at
        && peer.settings_at <= now + MAX_CLOCK_SKEW_MS
    {
        let clean = sanitise_settings(peer.settings.as_ref().unwrap());
        if !clean.is_empty() {
            plan.settings = Some(clean);
            plan.settings_at = peer.settings_at.min(now);
        }
    }

    if both(types::TABS) {
        plan.tabs = Some(sanitise_tabs(&peer.tabs));
    }

    if both(types::READING_LIST) {
        let local_by_url: HashMap<&Value, &Item> = local
            .reading_list
            .iter()
            .filter_map(|r| r.get("url").map(|u| (u, r)))
            .collect();
        for row in sanitise_reading(&peer.reading_list, now) {
            match local_by_url.get(&row["url"]) {
                None => plan.reading_list.push(row),
                Some(local_row)
                    if local_row.get("readAt").is_none() && row.get("readAt").is_some() =>
                {
                    plan.reading_list.push(row)
                }
                _ => {}
            }
        }
    }

    if both(types::SHIELD_EXCEPTIONS) {
        plan.shield_exceptions = sanitise_hosts(&peer.shield_exceptions)
            .into_iter()
            .filter(|h| !local.shield_exceptions.contains(h))
            .collect();
    }

    if both(types::SEND_TO_DEVICE) {
        plan.sent_tabs = sanitise_sent_tabs(&peer.sent_tabs, now);
    }

    if both(types::HISTORY) {
        let local_at: HashMap<&Value, i64> = local
            .history
            .iter()
            .filter_map(|h| {
                h.get("url").map(|u| {
                    (
                        u,
                        h.get("at").and_then(Value::as_f64).map(|n| n as i64).unwrap_or(0),
                    )
                })
            })
            .collect();
        for row in sanitise_history(&peer.history, now) {
            let row_at = row["at"].as_i64().unwrap_or(0);
            if local_at.get(&row["url"]).copied().unwrap_or(-1) < row_at {
                plan.history.push(row);
            }
        }
    }

    plan
}

// ------------------------------------------------------ payload validation

/// Web URL check mirroring Android `SyncEngine.isWebUrl`: http/https
/// only, non-empty host, no whitespace/control characters, no
/// embedded credentials, port in range. (Dart's `Uri.tryParse`
/// normalises some exotic inputs differently; anything this accepts
/// that Dart would reject is still re-checked by Android on receipt,
/// and vice versa a URL Android accepts is accepted here unless it
/// relies on Dart-specific leniency such as a missing `//`.)
pub fn is_web_url(url: &Value) -> bool {
    url.as_str().map(is_web_url_str).unwrap_or(false)
}

fn is_web_url_str(url: &str) -> bool {
    if url.is_empty() || utf16_len(url) > MAX_URL_CHARS {
        return false;
    }
    if url.chars().any(|c| (c as u32) <= 0x20 || c == '\u{7f}') {
        return false;
    }
    let Some((scheme, rest)) = url.split_once("://") else {
        return false;
    };
    if !scheme.eq_ignore_ascii_case("https") && !scheme.eq_ignore_ascii_case("http") {
        return false;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() {
        return false;
    }
    // Embedded credentials must never smuggle userinfo into storage.
    let host_port = match authority.rsplit_once('@') {
        Some((userinfo, host_port)) => {
            if !userinfo.is_empty() {
                return false;
            }
            host_port
        }
        None => authority,
    };
    let (host, port) = split_host_port(host_port);
    if host.is_empty() {
        return false;
    }
    match port {
        None => true,
        Some(port) => {
            !port.is_empty()
                && port.bytes().all(|b| b.is_ascii_digit())
                && port
                    .parse::<u32>()
                    .map(|p| (1..=65535).contains(&p))
                    .unwrap_or(false)
        }
    }
}

fn split_host_port(host_port: &str) -> (&str, Option<&str>) {
    if let Some(rest) = host_port.strip_prefix('[') {
        // IPv6 literal: [host] or [host]:port.
        return match rest.split_once(']') {
            Some((host, "")) => (host, None),
            Some((host, tail)) => (host, tail.strip_prefix(':')),
            None => ("", None),
        };
    }
    match host_port.rsplit_once(':') {
        Some((host, port)) => (host, Some(port)),
        None => (host_port, None),
    }
}

/// Lower-cased host of a URL (Dart `Uri.host` normalisation), for
/// onion checks and speed-dial fallback ids.
fn url_host(url: &str) -> Option<String> {
    let (_, rest) = url.split_once("://")?;
    let authority = rest.split(['/', '?', '#']).next()?;
    let host_port = authority.rsplit_once('@').map(|(_, hp)| hp).unwrap_or(authority);
    let (host, _) = split_host_port(host_port);
    if host.is_empty() {
        None
    } else {
        Some(host.to_ascii_lowercase())
    }
}

fn is_onion(url: &Value) -> bool {
    url.as_str()
        .and_then(url_host)
        .map(|h| h.ends_with(".onion"))
        .unwrap_or(false)
}

/// Cap by Unicode scalar count (Dart `_cap` over runes).
fn cap(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        s.to_string()
    } else {
        s.chars().take(max).collect()
    }
}

fn str_field(item: &Item, key: &str, max: usize) -> String {
    item.get(key)
        .and_then(Value::as_str)
        .map(|s| cap(s, max))
        .unwrap_or_default()
}

/// Timestamp field: finite, non-negative, not beyond clock skew.
fn at_field(item: &Item, key: &str, now: i64) -> i64 {
    match item.get(key).and_then(Value::as_f64) {
        Some(n) if n.is_finite() && n >= 0.0 && n <= (now + MAX_CLOCK_SKEW_MS) as f64 => {
            n as i64
        }
        _ => 0,
    }
}

fn sanitise_bookmarks(items: &[Item], now: i64) -> Vec<Item> {
    let mut out = Vec::new();
    for b in items {
        if out.len() >= MAX_ITEMS {
            break;
        }
        if !is_web_url(&b.get("url").cloned().unwrap_or(Value::Null)) {
            continue;
        }
        let mut tags: Vec<String> = Vec::new();
        if let Some(raw_tags) = b.get("tags").and_then(Value::as_array) {
            for t in raw_tags {
                if tags.len() >= 32 {
                    break;
                }
                if let Some(t) = t.as_str() {
                    if !t.is_empty() && !tags.contains(&cap(t, 64)) {
                        tags.push(cap(t, 64));
                    }
                }
            }
        }
        let mut item = Map::new();
        item.insert("url".into(), b["url"].clone());
        item.insert("title".into(), json!(str_field(b, "title", MAX_TITLE_CHARS)));
        item.insert("folder".into(), json!(str_field(b, "folder", 128)));
        item.insert("tags".into(), json!(tags));
        item.insert("at".into(), json!(at_field(b, "at", now)));
        out.push(item);
    }
    out
}

fn sanitise_reading(items: &[Item], now: i64) -> Vec<Item> {
    let mut out = Vec::new();
    let mut seen: HashSet<Value> = HashSet::new();
    for r in items {
        if out.len() >= MAX_READING_SYNC {
            break;
        }
        let url = r.get("url").cloned().unwrap_or(Value::Null);
        if !is_web_url(&url) || is_onion(&url) || !seen.insert(url.clone()) {
            continue;
        }
        let mut item = Map::new();
        item.insert("url".into(), url);
        item.insert("title".into(), json!(str_field(r, "title", MAX_TITLE_CHARS)));
        item.insert("at".into(), json!(at_field(r, "at", now)));
        // Article text never syncs; readAt only when present+valid.
        if r.get("readAt").map(|v| !v.is_null()).unwrap_or(false) {
            let read_at = at_field(r, "readAt", now);
            if read_at > 0 {
                item.insert("readAt".into(), json!(read_at));
            }
        }
        out.push(item);
    }
    out
}

fn sanitise_history(items: &[Item], now: i64) -> Vec<Item> {
    let mut rows = Vec::new();
    let mut seen: HashSet<Value> = HashSet::new();
    for h in items {
        let url = h.get("url").cloned().unwrap_or(Value::Null);
        if !is_web_url(&url) || is_onion(&url) || !seen.insert(url.clone()) {
            continue;
        }
        let mut item = Map::new();
        item.insert("url".into(), url);
        item.insert("title".into(), json!(str_field(h, "title", MAX_TITLE_CHARS)));
        item.insert("at".into(), json!(at_field(h, "at", now)));
        rows.push(item);
    }
    // Newest first, capped. (Dart's sort is unstable; a stable sort
    // here only makes ties deterministic, which Android tolerates.)
    rows.sort_by_key(|r| std::cmp::Reverse(r["at"].as_i64().unwrap_or(0)));
    rows.truncate(MAX_HISTORY_SYNC);
    rows
}

fn is_valid_shield_host(host: &str) -> bool {
    // ^(?=.{1,253}$)(label)(\.label)+$ with label =
    // [a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?
    if host.is_empty() || host.len() > 253 || !host.contains('.') {
        return false;
    }
    host.split('.').all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && label
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
            && !label.starts_with('-')
            && !label.ends_with('-')
    })
}

/// Shield-exception hosts: bare hostnames only — no scheme, port,
/// path, wildcard, IP literal, or onion host can lower shields via
/// a peer.
fn sanitise_hosts(hosts: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for raw in hosts {
        if out.len() >= MAX_SHIELD_HOSTS {
            break;
        }
        let host = raw.trim().to_ascii_lowercase();
        if host.ends_with(".onion") || !is_valid_shield_host(&host) {
            continue;
        }
        if host.bytes().all(|b| b.is_ascii_digit() || b == b'.') {
            continue;
        }
        if !out.contains(&host) {
            out.push(host);
        }
    }
    out.sort();
    out
}

fn sanitise_tabs(items: &[Item]) -> Vec<Item> {
    let mut out = Vec::new();
    let mut seen: HashSet<Value> = HashSet::new();
    for t in items {
        if out.len() >= MAX_TABS {
            break;
        }
        let url = t.get("url").cloned().unwrap_or(Value::Null);
        if !is_web_url(&url) || !seen.insert(url.clone()) {
            continue;
        }
        let mut item = Map::new();
        item.insert("url".into(), url);
        item.insert("title".into(), json!(str_field(t, "title", MAX_TITLE_CHARS)));
        out.push(item);
    }
    out
}

/// Sent tabs: explicit user sends only. http/https, no onion, no
/// userinfo (via is_web_url), dedupe by id, cap 20, `at` clamped to
/// [0, now+skew], id/from capped. Private/Tor exclusion is the
/// sender UI's duty; onion URLs are dropped here regardless.
pub fn sanitise_sent_tabs(items: &[Item], now_ms: i64) -> Vec<Item> {
    let mut out = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for t in items {
        if out.len() >= MAX_SENT_TABS { break; }
        let url = t.get("url").cloned().unwrap_or(Value::Null);
        if !is_web_url(&url) { continue; }
        let url_s = url.as_str().unwrap_or_default();
        if url_host(url_s).map(|h| h.ends_with(".onion")).unwrap_or(true) { continue; }
        let id = str_field(t, "id", 64);
        if id.trim().is_empty() || !seen.insert(id.clone()) { continue; }
        let at = t.get("at").and_then(Value::as_f64)
            .filter(|n| n.is_finite())
            .map(|n| (n as i64).clamp(0, now_ms + MAX_CLOCK_SKEW_MS))
            .unwrap_or(now_ms);
        let mut item = Map::new();
        item.insert("id".into(), json!(id));
        item.insert("url".into(), url);
        item.insert("title".into(), json!(str_field(t, "title", MAX_TITLE_CHARS)));
        item.insert("at".into(), json!(at));
        item.insert("from".into(), json!(str_field(t, "from", 64)));
        out.push(item);
    }
    out
}

fn sanitise_dials(items: &[Item]) -> Vec<Item> {
    let mut out = Vec::new();
    for d in items {
        if out.len() >= MAX_ITEMS {
            break;
        }
        if let Some(dial) = normalise_speed_dial(d) {
            out.push(dial);
        }
    }
    out
}

/// FNV-1a 32-bit over UTF-16 code units (Dart `codeUnits`), hex.
fn url_hash(url: &str) -> String {
    let mut hash: u32 = 0x811c_9dc5;
    for unit in url.encode_utf16() {
        hash ^= unit as u32;
        hash = hash.wrapping_mul(0x0100_0193);
    }
    format!("{hash:08x}")
}

/// Speed dial with non-empty id, one-letter initial and ARGB colour,
/// filling missing fields from the URL. `None` for a non-web URL.
pub fn normalise_speed_dial(d: &Item) -> Option<Item> {
    let url = d.get("url").and_then(Value::as_str)?;
    if !is_web_url_str(url) {
        return None;
    }
    let host = url_host(url).unwrap_or_default();
    let title = match d.get("title").and_then(Value::as_str) {
        Some(t) if !t.trim().is_empty() => cap(t.trim(), MAX_TITLE_CHARS),
        _ => host.clone(),
    };
    let id = match d.get("id").and_then(Value::as_str) {
        Some(raw) if !raw.trim().is_empty() && utf16_len(raw) <= 64 => raw.trim().to_string(),
        _ => format!("sync-{host}-{}", url_hash(url)),
    };
    let initial = match d.get("initial").and_then(Value::as_str) {
        Some(raw) if !raw.trim().is_empty() => first_letter(raw.trim()),
        _ => first_letter(&title),
    };
    // Dart `is int`: a JSON 1.0 decodes as double there and is
    // rejected; serde_json likewise keeps it a float, so as_i64
    // mirrors that.
    let color = match d.get("color").and_then(Value::as_i64) {
        Some(c) if (0..=0xffff_ffff).contains(&c) => c,
        _ => 0xfff4_f4f6,
    };
    let mut item = Map::new();
    item.insert("id".into(), json!(id));
    item.insert("title".into(), json!(title));
    item.insert("url".into(), json!(url));
    item.insert("initial".into(), json!(initial));
    item.insert("color".into(), json!(color));
    item.insert(
        "pinned".into(),
        json!(d.get("pinned").and_then(Value::as_bool).unwrap_or(false)),
    );
    Some(item)
}

fn first_letter(text: &str) -> String {
    match text.chars().next() {
        None => "?".to_string(),
        Some(c) => c.to_uppercase().collect(),
    }
}

/// The only settings a peer may change (Android
/// `SyncTypes.settingsAllowed`). Anything else — search/filter
/// endpoint URLs, custom rules, Burn on exit, WebRTC policy,
/// encrypted-DNS provider, Tor setup, login options, per-site
/// overrides, container domain rules — never syncs in either
/// direction.
pub const SETTINGS_ALLOWED: &[&str] = &[
    "defaultEngine", "privateEngine", "torEngine", "shieldLevel",
    "httpsMode", "antiFingerprinting", "fingerprintStrict",
    "cookieBlocking", "globalPrivacyControl", "stripTrackingParams",
    "stripExif", "themeMode", "accentColor", "textScale", "tabLayout",
    "addressBarPosition", "animationSpeed", "glassStyle", "reduceMotion",
    "pullToRefresh", "swipeToSwitchTabs", "swipeDownOpensTabGrid",
    "showSearchSuggestions", "showShieldStatsOnHome", "showHomeButton",
    "filterEasyList", "filterEasyPrivacy", "filterFanboyAnnoyance",
    "filterPeterLowe", "filterPhishingDatabase", "filterUboBadware",
    "coreFilterLists", "filterAutoUpdate", "shieldStandDownWithUblock",
    "regionalFilterLists", "extCookieDismiss", "extDarkMode",
    "extSponsorBlock", "extBypassPaywalls", "containerNames",
    "containerColors", "containerIcons",
];

/// Enum-valued allowlisted settings. `searxng`/`custom` engines are
/// deliberately absent: their endpoint URL is device-local and never
/// synced, so a peer must not switch this device to an engine whose
/// address it did not (and cannot) supply.
fn enum_setting_values(key: &str) -> Option<&'static [&'static str]> {
    const ENGINES: &[&str] = &[
        "duckduckgo", "brave", "startpage", "qwant", "mojeek",
        "ecosia", "google", "kagi", "wikipedia", "ddgOnion",
    ];
    Some(match key {
        "defaultEngine" | "privateEngine" | "torEngine" => ENGINES,
        "shieldLevel" => &["aggressive", "standard", "disabled"],
        "httpsMode" => &["strict", "balanced", "off"],
        "cookieBlocking" => &["blockThirdParty", "blockAll", "crossSiteTrackers"],
        "themeMode" => &["oledDark", "pitchBlack", "system"],
        "accentColor" => &[
            "oxideEmber", "torViolet", "cobaltBlue", "emerald",
            "monochrome", "materialYou",
        ],
        "tabLayout" => &["grid2", "compactList", "cardStack"],
        "addressBarPosition" => &["top", "bottom"],
        "animationSpeed" => &["full", "fast", "reduced"],
        "glassStyle" => &["solid", "subtle", "vivid"],
        _ => return None,
    })
}

const BOOL_SETTINGS: &[&str] = &[
    "antiFingerprinting", "fingerprintStrict", "globalPrivacyControl",
    "stripTrackingParams", "stripExif", "reduceMotion", "pullToRefresh",
    "swipeToSwitchTabs", "swipeDownOpensTabGrid", "showSearchSuggestions",
    "showShieldStatsOnHome", "showHomeButton", "filterEasyList",
    "filterEasyPrivacy", "filterFanboyAnnoyance", "filterPeterLowe",
    "filterPhishingDatabase", "filterUboBadware", "filterAutoUpdate",
    "shieldStandDownWithUblock", "extCookieDismiss", "extDarkMode",
    "extSponsorBlock", "extBypassPaywalls",
];

const CORE_FILTER_IDS: &[&str] = &[
    "ubo_filters", "ubo_privacy", "ubo_quick_fixes", "ubo_unbreak",
    "brave_unbreak", "brave_specific", "brave_social",
    "brave_android_specific", "brave_firstparty",
];

const REGIONAL_FILTER_IDS: &[&str] = &["de", "fr", "it", "nl", "es", "ru", "zh"];

/// Keep only allowlisted settings whose value has the type/range the
/// receiver applies; drop everything else. Used for both sending
/// and receiving, so the two sides can never drift apart. A future
/// allowlisted key without a validator here is dropped — fail
/// closed rather than forwarding an unchecked value.
pub fn sanitise_settings(settings: &Item) -> Item {
    let mut out = Map::new();
    for key in SETTINGS_ALLOWED {
        let Some(value) = settings.get(*key) else {
            continue;
        };
        if let Some(allowed) = enum_setting_values(key) {
            if let Some(v) = value.as_str() {
                if allowed.contains(&v) {
                    out.insert(key.to_string(), json!(v));
                }
            }
        } else if BOOL_SETTINGS.contains(key) {
            if let Some(v) = value.as_bool() {
                out.insert(key.to_string(), json!(v));
            }
        } else if *key == "textScale" {
            if let Some(v) = value.as_f64() {
                if v.is_finite() {
                    out.insert(key.to_string(), json!(v.clamp(0.80, 2.00)));
                }
            }
        } else if *key == "coreFilterLists" || *key == "regionalFilterLists" {
            let known = if *key == "coreFilterLists" {
                CORE_FILTER_IDS
            } else {
                REGIONAL_FILTER_IDS
            };
            if let Some(v) = value.as_str() {
                if utf16_len(v) <= 256 {
                    let mut ids: Vec<&str> = Vec::new();
                    for id in v.split(',') {
                        let id = id.trim();
                        if known.contains(&id) && !ids.contains(&id) {
                            ids.push(id);
                        }
                    }
                    out.insert(key.to_string(), json!(ids.join(",")));
                }
            }
        } else if matches!(*key, "containerNames" | "containerColors" | "containerIcons") {
            // Exactly five slots. Names capped; colours/icons
            // allowlisted to Android's picker vocabularies, with
            // per-slot defaults for anything invalid.
            const COLORS: &[&str] = &["blue", "emerald", "amber", "violet", "rose"];
            const ICONS: &[&str] = &[
                "briefcase", "user", "shopping_bag", "landmark", "users",
                "house", "star", "gamepad_2", "plane", "heart",
            ];
            const DEFAULT_COLORS: [&str; 5] =
                ["blue", "emerald", "amber", "violet", "rose"];
            const DEFAULT_ICONS: [&str; 5] =
                ["briefcase", "user", "shopping_bag", "landmark", "users"];
            if let Some(list) = value.as_array() {
                let items: Vec<String> = (0..5)
                    .map(|slot| {
                        let raw = list.get(slot).and_then(Value::as_str);
                        match *key {
                            "containerNames" => {
                                raw.map(|s| cap(s.trim(), 20)).unwrap_or_default()
                            }
                            "containerColors" => match raw {
                                Some(c) if COLORS.contains(&c) => c.to_string(),
                                _ => DEFAULT_COLORS[slot].to_string(),
                            },
                            _ => match raw {
                                Some(i) if ICONS.contains(&i) => i.to_string(),
                                _ => DEFAULT_ICONS[slot].to_string(),
                            },
                        }
                    })
                    .collect();
                out.insert(key.to_string(), json!(items));
            }
        }
    }
    out
}

// ------------------------------------------------------------------ tests

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto::from_hex;
    use std::collections::HashSet as StdHashSet;
    use std::net::{Ipv4Addr, TcpListener};

    const NOW: i64 = 1_700_000_000_000;
    /// BIP-39 test vector: 32 zero bytes of entropy.
    const ZERO_PHRASE: &str = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art";

    fn item(json_text: &str) -> Item {
        serde_json::from_str::<Value>(json_text)
            .unwrap()
            .as_object()
            .unwrap()
            .clone()
    }

    #[test]
    fn bip39_wordlist_and_vectors() {
        assert_eq!(BIP39_WORDS.len(), 2048);
        assert_eq!(BIP39_WORDS.iter().collect::<StdHashSet<_>>().len(), 2048);
        assert_eq!(BIP39_WORDS[0], "abandon");
        assert_eq!(BIP39_WORDS[2047], "zoo");
        // Published BIP-39 vectors: 0x00.. and 0xff.. entropy.
        assert_eq!(phrase_from_entropy(&[0u8; 32]), ZERO_PHRASE);
        let zoo = format!("{}vote", "zoo ".repeat(23));
        assert_eq!(phrase_from_entropy(&[0xffu8; 32]), zoo);
        assert_eq!(validate_phrase(ZERO_PHRASE).unwrap(), ZERO_PHRASE);
        assert_eq!(validate_phrase(&zoo).unwrap(), zoo);
        // Case/whitespace tolerant; normalised form returned.
        assert_eq!(
            validate_phrase(&format!("  {}  ", ZERO_PHRASE.to_uppercase().replace(' ', "  ")))
                .unwrap(),
            ZERO_PHRASE
        );
        // Bad checksum, unknown word, wrong count all rejected.
        let bad_checksum = ZERO_PHRASE.replace("art", "zoo");
        assert!(validate_phrase(&bad_checksum).is_err());
        assert!(validate_phrase(&ZERO_PHRASE.replace("art", "notaword")).is_err());
        assert!(validate_phrase("abandon abandon").is_err());
        // Generated phrases validate and differ.
        let generated = generate_phrase();
        assert_eq!(generated.split(' ').count(), 24);
        assert!(validate_phrase(&generated).is_ok());
        assert_ne!(generate_phrase(), generate_phrase());
    }

    #[test]
    fn key_and_tag_match_android_derivation() {
        // Independently computed (Python hashlib.pbkdf2_hmac,
        // PBKDF2-HMAC-SHA256, salt "oxide-sync-v1", 100_000 iters)
        // for the zero-entropy phrase; tag = SHA256(key||"tag")[..8].
        let key = key_from_phrase(ZERO_PHRASE);
        assert_eq!(
            to_hex(&key),
            "6a5ffc159d0a33fe53effb5a8922ab3a1394ad4cd8f00aab4fe99aa0a250dfc4"
        );
        assert_eq!(service_tag(&key), "22bf52a6efdea9da");
        assert_eq!(service_instance_name(&key), "oxide-22bf52a6efdea9da");
        // Normalisation: case and extra whitespace derive the same key.
        assert_eq!(
            key_from_phrase(&ZERO_PHRASE.to_uppercase().replace(' ', " \t ")),
            key
        );
        assert_ne!(key_from_phrase(&generate_phrase()), key);
    }

    #[test]
    fn aes256_and_gcm_vectors() {
        // FIPS-197 AES-256 example.
        let mut key = [0u8; 32];
        for (i, b) in key.iter_mut().enumerate() {
            *b = i as u8;
        }
        let plaintext: [u8; 16] = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc,
            0xdd, 0xee, 0xff,
        ];
        assert_eq!(
            to_hex(&Aes256::new(&key).encrypt_block(&plaintext)),
            "8ea2b7ca516745bfeafc49904b496089"
        );
        // NIST SP 800-38D / McGrew-Viega AES-256-GCM, zero key+IV.
        let sealed = aes256_gcm_seal(&[0u8; 32], &[0u8; 12], &[], &[]);
        assert_eq!(to_hex(&sealed), "530f8afbc74536b9a963b4f1c4cb738b");
        let sealed = aes256_gcm_seal(&[0u8; 32], &[0u8; 12], &[0u8; 16], &[]);
        assert_eq!(
            to_hex(&sealed),
            "cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919"
        );
        assert_eq!(
            aes256_gcm_open(&[0u8; 32], &[0u8; 12], &sealed, &[]).unwrap(),
            vec![0u8; 16]
        );
        // Roundtrip with AAD, multi-block; tamper/AAD/key all fail.
        let key = key_from_phrase(ZERO_PHRASE);
        let iv = [7u8; 12];
        let message = vec![0xabu8; 5000];
        let sealed = aes256_gcm_seal(&key, &iv, &message, SYNC_AAD);
        assert_eq!(aes256_gcm_open(&key, &iv, &sealed, SYNC_AAD).unwrap(), message);
        for i in [0, 100, sealed.len() - 1] {
            let mut bad = sealed.clone();
            bad[i] ^= 1;
            assert!(aes256_gcm_open(&key, &iv, &bad, SYNC_AAD).is_err(), "byte {i}");
        }
        assert!(aes256_gcm_open(&key, &iv, &sealed, b"other").is_err());
        assert!(aes256_gcm_open(&[0u8; 32], &iv, &sealed, SYNC_AAD).is_err());
        assert!(aes256_gcm_open(&key, &iv, &sealed[..8], SYNC_AAD).is_err());
    }

    #[test]
    fn envelope_matches_independent_android_frame() {
        // Frame generated independently (Node crypto, AES-256-GCM,
        // AAD "oxide-sync-v3") for the zero-entropy phrase key,
        // IV 0102..0c, envelope {rid:"0123456789abcdef",
        // ts:1700000000000, kind:"data", chal:"aaa…", peer:"bbb…",
        // data:"{\"v\":1}"}. This is the exact byte layout Android's
        // Cipher produces/consumes: iv || ciphertext || tag.
        let frame = from_hex(
            "0102030405060708090a0b0cc32189d2940f92b8b64f7fb2398a8df101badcb99d9652dcdfbcb4a0ff0f9f06f440f3011eab2499739ba9e84e50c5403a7ffac75ce7131a3291a76e012cb24a225094efd11f455bfb9717e23e2cc93ab9b243d877a42caef0aef35d891810c460840787404edd3466f569b4a2966a19ca5f3833ac1547935c228ef9def1fa712a4179cf79604184c06ebfb75bf590caa5ae2650d84ddca22dcdc97c3288921672a22cbc3da4641ec41a18b7d025d6a96402",
        )
        .unwrap();
        let sync = AndroidSync::with_key(
            from_hex("6a5ffc159d0a33fe53effb5a8922ab3a1394ad4cd8f00aab4fe99aa0a250dfc4")
                .unwrap()
                .try_into()
                .unwrap(),
        );
        let own = "a".repeat(32);
        let peer = "b".repeat(32);
        assert_eq!(
            sync.decrypt_envelope(&frame, "data", &own, &peer, NOW).as_deref(),
            Some("{\"v\":1}")
        );
        // Replay of the same (rid, IV) is rejected.
        assert!(sync.decrypt_envelope(&frame, "data", &own, &peer, NOW).is_none());
        // Wrong kind / challenges / stale timestamp all rejected
        // (fresh session so the replay cache cannot mask them).
        let fresh = AndroidSync::with_key(sync.key);
        assert!(fresh.decrypt_envelope(&frame, "auth", &own, &peer, NOW).is_none());
        assert!(fresh.decrypt_envelope(&frame, "data", &peer, &own, NOW).is_none());
        assert!(
            fresh
                .decrypt_envelope(&frame, "data", &own, &peer, NOW + REPLAY_WINDOW_MS + 1)
                .is_none()
        );
        // Our own run id is rejected (reflection).
        let mine = sync.encrypt_envelope("data", &peer, &own, "x", NOW);
        assert!(sync.decrypt_envelope(&mine, "data", &own, &peer, NOW).is_none());
    }

    #[test]
    fn loopback_exchange_both_directions() {
        // Derive once (PBKDF2 is slow in debug builds); both ends
        // get the same key via with_key, as a shell storing the key
        // in the OS keychain would.
        let key = key_from_phrase(&generate_phrase());
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let sync = AndroidSync::with_key(key);
            sync.exchange_at(stream, "{\"v\":1,\"from\":\"server\"}", NOW)
        });
        let client = AndroidSync::with_key(key);
        let stream = TcpStream::connect(addr).unwrap();
        let received = client
            .exchange_at(stream, "{\"v\":1,\"from\":\"client\"}", NOW)
            .unwrap();
        assert_eq!(received, "{\"v\":1,\"from\":\"server\"}");
        assert_eq!(server.join().unwrap().unwrap(), "{\"v\":1,\"from\":\"client\"}");
        assert!(client.is_own_advert(Some(&client.run_id())));
        assert!(!client.is_own_advert(Some("0000000000000000")));
        assert!(!client.is_own_advert(None));
    }

    #[test]
    fn loopback_wrong_phrase_never_gets_payload() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let sync = AndroidSync::with_key([1u8; 32]);
            sync.exchange_at(stream, "server-secret-payload", NOW)
        });
        let client = AndroidSync::with_key([2u8; 32]);
        let stream = TcpStream::connect(addr).unwrap();
        assert!(client.exchange_at(stream, "client-payload", NOW).is_err());
        assert!(server.join().unwrap().is_err());
    }

    #[test]
    fn payload_build_parse_roundtrip() {
        let enabled: HashSet<String> = types::ALL.iter().map(|t| t.to_string()).collect();
        let bookmarks = vec![item(
            r#"{"url":"https://example.com/a","title":"A","folder":"Dev","tags":["x","x","y"],"at":1699999999000}"#,
        )];
        let dials = vec![item(r#"{"url":"https://news.example/path"}"#)];
        let settings = item(
            r#"{"themeMode":"oledDark","shieldLevel":"aggressive","textScale":9.0,
                "defaultEngine":"searxng","torBridgeLines":"secret","autoSignIn":true,
                "coreFilterLists":"ubo_filters,evil,ubo_privacy,ubo_filters",
                "containerNames":["Work"],"containerColors":["rose","bogus"]}"#,
        );
        let tabs = vec![
            item(r#"{"url":"https://example.com/","title":"Ex"}"#),
            item(r#"{"url":"https://example.com/","title":"Dupe"}"#),
            item(r#"{"url":"javascript:alert(1)","title":"Bad"}"#),
        ];
        let reading = vec![
            item(r#"{"url":"https://a.example/x","title":"A","at":1699999999000,"article":"secret"}"#),
            item(r#"{"url":"https://abc.onion/x","title":"O","at":1699999999000}"#),
        ];
        let shield = vec![
            "Example.COM".to_string(),
            "https://evil.example/path".to_string(),
            "*.example.com".to_string(),
            "192.168.1.1".to_string(),
            "abc.onion".to_string(),
        ];
        let history = vec![
            item(r#"{"url":"https://old.example/","title":"Old","at":1000}"#),
            item(r#"{"url":"https://new.example/","title":"New","at":1699999999000}"#),
            item(r#"{"url":"https://abc.onion/","title":"O","at":1699999999000}"#),
        ];
        let sent = vec![
            item(r#"{"id":"s1","url":"https://example.com/send","title":"Send me","at":1699999999000,"from":"Oxide Desktop"}"#),
            item(r#"{"id":"s1","url":"https://example.com/dupe","title":"Dupe id"}"#),
            item(r#"{"id":"s2","url":"https://abc.onion/x","title":"Onion"}"#),
            item(r#"{"id":"s3","url":"https://user:pass@example.com/","title":"Creds"}"#),
            item(r#"{"url":"https://example.com/noid","title":"No id"}"#),
        ];
        let raw = build_payload(&AndroidPayloadInput {
            types: &enabled,
            bookmarks: &bookmarks,
            speed_dials: &dials,
            settings: &settings,
            settings_at: NOW - 1000,
            tabs: &tabs,
            reading_list: &reading,
            shield_exceptions: &shield,
            history: &history,
            sent_tabs: &sent,
            now_ms: NOW,
        });
        let peer = parse_payload(&raw, NOW).expect("own payload parses");
        assert_eq!(peer.types.len(), 8);
        assert_eq!(peer.bookmarks.len(), 1);
        assert_eq!(peer.bookmarks[0]["tags"], json!(["x", "y"]));
        assert_eq!(peer.bookmarks[0]["folder"], json!("Dev"));
        // Dial filled from URL with deterministic fallback id.
        assert_eq!(peer.speed_dials.len(), 1);
        assert_eq!(peer.speed_dials[0]["title"], json!("news.example"));
        assert_eq!(peer.speed_dials[0]["initial"], json!("N"));
        assert!(peer.speed_dials[0]["id"]
            .as_str()
            .unwrap()
            .starts_with("sync-news.example-"));
        // Settings: allowlist only, clamped/filtered; secrets absent.
        let clean = peer.settings.as_ref().unwrap();
        assert_eq!(clean["themeMode"], json!("oledDark"));
        assert_eq!(clean["textScale"], json!(2.0));
        assert_eq!(clean["coreFilterLists"], json!("ubo_filters,ubo_privacy"));
        assert_eq!(clean["containerNames"], json!(["Work", "", "", "", ""]));
        assert_eq!(
            clean["containerColors"],
            json!(["rose", "emerald", "amber", "violet", "rose"])
        );
        assert!(!clean.contains_key("defaultEngine"), "searxng must not sync");
        assert!(!clean.contains_key("torBridgeLines"));
        assert!(!clean.contains_key("autoSignIn"));
        assert_eq!(peer.settings_at, NOW - 1000);
        assert_eq!(peer.tabs.len(), 1, "deduped, non-web dropped");
        assert_eq!(peer.reading_list.len(), 1);
        assert!(!peer.reading_list[0].contains_key("article"));
        assert_eq!(peer.shield_exceptions, vec!["example.com".to_string()]);
        assert_eq!(peer.history.len(), 2);
        assert_eq!(peer.history[0]["url"], json!("https://new.example/"));
        assert_eq!(peer.sent_tabs.len(), 1, "dedupe/onion/creds/no-id dropped");
        assert_eq!(peer.sent_tabs[0]["from"], json!("Oxide Desktop"));
        // Not a v1 payload / garbage.
        assert!(parse_payload("{\"v\":2}", NOW).is_none());
        assert!(parse_payload("not json", NOW).is_none());
        assert!(parse_payload("[1,2]", NOW).is_none());
    }

    #[test]
    fn settings_future_stamp_dropped_or_clamped() {
        let raw = format!(
            r#"{{"v":1,"types":["settings"],"settings":{{"themeMode":"system"}},"settingsAt":{}}}"#,
            NOW + MAX_CLOCK_SKEW_MS + 1
        );
        let peer = parse_payload(&raw, NOW).unwrap();
        assert!(peer.settings.is_none(), "beyond-skew settings dropped");
        let raw = format!(
            r#"{{"v":1,"types":["settings"],"settings":{{"themeMode":"system"}},"settingsAt":{}}}"#,
            NOW + 60_000
        );
        let peer = parse_payload(&raw, NOW).unwrap();
        assert!(peer.settings.is_some());
        assert_eq!(peer.settings_at, NOW, "within-skew future stamp clamped");
    }

    #[test]
    fn plan_merge_rules() {
        let enabled: HashSet<String> = types::ALL.iter().map(|t| t.to_string()).collect();
        let peer = AndroidPeerPayload {
            types: enabled.clone(),
            bookmarks: vec![
                item(r#"{"url":"https://known.example/","title":"K","folder":"","tags":[],"at":1}"#),
                item(r#"{"url":"https://new.example/","title":"N","folder":"","tags":[],"at":2}"#),
            ],
            speed_dials: vec![item(
                r#"{"id":"taken","url":"https://dial.example/","title":"D","initial":"D","color":1,"pinned":false}"#,
            )],
            settings: Some(item(r#"{"themeMode":"pitchBlack","evil":true}"#)),
            settings_at: NOW - 10,
            tabs: vec![item(r#"{"url":"https://tab.example/","title":"T"}"#)],
            reading_list: vec![
                item(r#"{"url":"https://read.example/","title":"R","at":1,"readAt":5}"#),
                item(r#"{"url":"https://fresh.example/","title":"F","at":1}"#),
            ],
            shield_exceptions: vec!["new.example".into(), "old.example".into()],
            sent_tabs: vec![item(
                r#"{"id":"p1","url":"https://sent.example/","title":"Sent","at":150,"from":"Phone"}"#,
            )],
            history: vec![
                item(r#"{"url":"https://hist.example/","title":"H","at":200}"#),
                item(r#"{"url":"https://stale.example/","title":"S","at":50}"#),
            ],
        };
        let local_bookmarks = vec![item(r#"{"url":"https://known.example/","title":"K"}"#)];
        let local_dials = vec![item(r#"{"id":"taken","url":"https://other.example/"}"#)];
        let local_reading = vec![item(r#"{"url":"https://read.example/","title":"R","at":1}"#)];
        let local_shield: HashSet<String> = ["old.example".to_string()].into_iter().collect();
        let local_history = vec![
            item(r#"{"url":"https://hist.example/","title":"H","at":100}"#),
            item(r#"{"url":"https://stale.example/","title":"S","at":100}"#),
        ];
        let plan = plan_merge(
            &peer,
            &AndroidLocalState {
                types: &enabled,
                bookmarks: &local_bookmarks,
                speed_dials: &local_dials,
                settings_at: NOW - 100,
                reading_list: &local_reading,
                shield_exceptions: &local_shield,
                history: &local_history,
                now_ms: NOW,
            },
        );
        assert_eq!(plan.bookmarks.len(), 1, "union by URL only");
        assert_eq!(plan.bookmarks[0]["url"], json!("https://new.example/"));
        assert_eq!(plan.speed_dials.len(), 1);
        assert_ne!(plan.speed_dials[0]["id"], json!("taken"), "id collision re-keyed");
        assert_eq!(plan.settings.as_ref().unwrap()["themeMode"], json!("pitchBlack"));
        assert!(!plan.settings.as_ref().unwrap().contains_key("evil"));
        assert_eq!(plan.settings_at, NOW - 10);
        assert_eq!(plan.tabs.as_ref().unwrap().len(), 1);
        assert_eq!(plan.reading_list.len(), 2, "read-state OR + fresh row");
        assert_eq!(plan.shield_exceptions, vec!["new.example".to_string()]);
        assert_eq!(plan.history.len(), 1, "only the newer visit");
        assert_eq!(plan.history[0]["url"], json!("https://hist.example/"));

        // A type enabled on only one side does not apply; older
        // settings lose as a whole.
        let mut local_types = enabled.clone();
        local_types.remove(types::HISTORY);
        local_types.remove(types::TABS);
        let plan = plan_merge(
            &peer,
            &AndroidLocalState {
                types: &local_types,
                settings_at: NOW,
                now_ms: NOW,
                ..Default::default()
            },
        );
        assert!(plan.history.is_empty());
        assert!(plan.tabs.is_none());
        assert!(plan.settings.is_none(), "older peer settings lose");
        assert_eq!(plan.settings_at, NOW);
    }

    #[test]
    fn web_url_validation() {
        for ok in [
            "https://example.com/",
            "http://sub.example.co.uk:8080/p?q=1#f",
            "HTTPS://EXAMPLE.COM/",
            "https://[::1]:8443/",
            "https://example.com",
        ] {
            assert!(is_web_url_str(ok), "{ok}");
        }
        for bad in [
            "",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "https://user:pass@example.com/",
            "https://exa mple.com/",
            "https:///path",
            "https://example.com:0/",
            "https://example.com:99999/",
            "https://example.com:abc/",
            "example.com",
        ] {
            assert!(!is_web_url_str(bad), "{bad}");
        }
        assert_eq!(url_host("https://EXAMPLE.com:443/x").as_deref(), Some("example.com"));
        assert!(is_onion(&json!("https://abc.onion/x")));
        assert!(!is_onion(&json!("https://onion.example/x")));
    }
}
