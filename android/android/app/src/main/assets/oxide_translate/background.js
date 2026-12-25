// Oxide Translate. Default engine is Mozilla Bergamot, fully offline: the
// WASM engine is bundled (bergamot-translator.js/.wasm, MPL-2.0, see
// NOTICE.md) and model packs are user-downloaded files that native streams
// in over the port, so page text never leaves the phone and the only fetch
// is the bundled .wasm from its own extension URL.
//
// Optional Google engine (opt-in only): runs ONLY when native explicitly
// sends {translate, engine:"google"} — Dart must not send that unless the
// user chose Google. It sends the page's extracted text to
// translate.googleapis.com, so that text leaves the phone. No other code
// path here makes a network request.
//
// Flow (Bergamot): native {translate} -> extract DOM text -> {need-packs}
// to native -> native streams missing packs (base64 chunks) ->
// {packs-ready} -> translate locally -> replace DOM text -> {translated}.
// Flow (Google): native {translate, engine:"google"} -> extract DOM text
// -> POST batches to Google -> {progress} updates -> replace DOM text ->
// {translated}. {restore} puts the original text back ("Show original")
// for either engine.
//
// Model construction follows Firefox's translations-engine.worker.js
// (MPL-2.0): alignments model=256, lex/vocab=64; same Marian config.
"use strict";
var port = null;
var reconnectDelayMs = 1000;
var bergamotPromise = null;
var service = null;
var models = {}; // pair -> { key, model }
var incoming = {}; // pair -> { key, files: {type: {name,size,chunks,parts,got}} }
var pending = {}; // id -> { tabId, from, to, texts }

var ALIGNMENTS = { model: 256, lex: 64, vocab: 64, srcvocab: 64, trgvocab: 64 };
var MAX_NODES = 2000;
// Total extracted characters per page (audit F-c726daa54b): nodes past the
// budget are left untranslated (partial translation), never truncated
// mid-node, so replacement cannot overwrite text we did not translate.
var MAX_TOTAL_CHARS = 120000;
var MAX_NODE_CHARS = 20000;
// Last tab Bergamot/Google translated, so an unbound {restore} for that
// exact tab (incl. a bound incognito tab) still works; see pickTab.
var lastTranslatedTab = null; // {tabId, url, incognito}
var BATCH = 24;
// Google engine only: unique texts joined by blank lines per POST, kept
// well under the endpoint's per-request limit; a few requests in flight.
var GOOGLE_CHUNK_CHARS = 3500;
var GOOGLE_CONCURRENCY = 4;
var GOOGLE_URL = "https://translate.googleapis.com/translate_a/single";

function normalizeLang(raw) {
  var s = String(raw || "").trim().replace("_", "-");
  if (!s) return "";
  var lower = s.toLowerCase();
  if (lower === "zh" || lower.indexOf("zh-hans") === 0 || lower === "zh-cn" || lower === "zh-sg") return "zh-Hans";
  if (lower.indexOf("zh-hant") === 0 || lower === "zh-tw" || lower === "zh-hk" || lower === "zh-mo") return "zh-Hant";
  if (lower === "no" || lower === "nn" || lower === "nb") return "nb";
  if (lower === "iw") return "he";
  if (lower === "in") return "id";
  return lower.split("-")[0];
}

function planPairs(from, to) {
  if (from === to) return [];
  if (from === "en" || to === "en") return [from + "-" + to];
  return [from + "-en", "en-" + to];
}

// ---- local page-language detection (offer bar) ----
// This runs entirely in the extension/page. Only {lang, confidence} is
// returned to native/Dart; the sampled text never leaves the extension and
// is never sent to Google just to decide whether to offer translation.
var DETECT_STOPWORDS = {
  en: "the and of to in is you that it was for on are as with they at be this have from or one had by words but not what all were we when your can said there use each which she do how their will other about out many then them these two more write like see him into time has look number way could people my than first water been call who now find long down day did get come made may part",
  es: "el la de que y en un ser se haber por con su para como estar tener todo pero hacer poder decir este otro ese me ya ver porque dar cuando muy sin vez mucho saber sobre alguno mismo yo también hasta año querer entre así primero desde grande eso nos llegar pasar tiempo ella día uno bien poco deber poner cosa tanto hombre parecer nuestro donde ahora parte después vida quedar siempre creer hablar llevar dejar nada cada seguir menos nuevo encontrar algo solo",
  fr: "le la de des un une et est je tu il nous vous ils ce dans que qui sur plus pas pour aux avec son ses être avoir faire comme mais tout même aussi aux ces cet cette aux dont où quand comment pourquoi très bien peu beaucoup toujours jamais déjà encore entre chez sans sous vers depuis pendant avant après",
  de: "der die und den von mit sich des auf für ist dem nicht ein eine als auch werden aus hat dass sie nach wird bei einer einem über einen zum haben nur oder aber vor bis mehr durch man sein war ich du wir ihr mein dein unser euer dieser diese dieses jener jede alle kein keine wenn weil als ob doch schon noch sehr mehr",
  it: "il di che la per un con del sono dei da come anche ma più questo quello essere avere fare potere volere sapere stare dire vedere andare venire dovere parlare trovare dare prendere pensare sentire lasciare guardare mettere vivere aprire capire io tu lui lei noi voi loro mio tuo suo nostro vostro loro",
  pt: "de que não uma para com mais como mas foi ele das tem seu sua quando muito nos já também pelo pela até isso ela entre era depois sem mesmo ter seus quem esse eles estão você tinha foram essa suas meu minha têm pelos elas seja qual será nós tenho deles essas esses pelas este fosse dele vocês lhes meus minhas nosso nossa dela delas esta estes estas aquele aquela isto aquilo",
  nl: "de het een van ik dat die hij niet zijn wel aan met als voor had maar door over uit dan mijn haar dit deze aan bij nog zal mij u ons hun wie wat waar wanneer waarom hoe omdat als toen nu hier daar altijd nooit ook alleen",
  pl: "nie się że tak jak ale już jego jej ich nasz wasz ten ta ci te tamten tamta który która które kto co gdzie kiedy dlaczego jak ponieważ jeśli gdy więc bardzo tylko jeszcze zawsze nigdy tutaj tam teraz potem przed po między",
  tr: "bir bu çok için gibi daha hiç kadar sonra önce böyle şey her zaman şimdi burada orada nasıl neden kim hangi ben sen o biz siz onlar benim senin onun bizim sizin onların değil ama veya çünkü eğer ki de da",
  id: "yang dan dari ini itu dengan untuk tidak ada akan saya anda dia mereka kami kita bisa sudah juga atau karena jika maka tetapi namun sangat lebih hanya selalu tidak pernah di sini di sana sekarang nanti sebelum sesudah antara tentang",
  ms: "yang dan dari ini itu dengan untuk tidak ada akan saya anda dia mereka kami kita boleh sudah juga atau kerana jika maka tetapi namun sangat lebih hanya selalu tidak pernah di sini di sana sekarang nanti sebelum selepas antara tentang",
  vi: "và của là trong để có không người một các được cho với những này khi đã từ như tôi bạn anh chị em chúng họ rất chỉ luôn không bao giờ ở đây ở đó bây giờ sau trước giữa về vì nếu thì",
  sv: "och det att jag hon som han den med var sig för till men ett hade icke mig henne sin hennes där skulle kunna vilja göra säga veta komma gå se få ta ge bli ha vara denna detta dessa vem vad var när varför hur eftersom om då nu här där alltid aldrig också bara",
  da: "og det at jeg hun som han den med var sig for til men havde ikke mig hende sin hendes der skulle kunne ville gøre sige vide komme gå se få tage give blive have være denne dette disse hvem hvad hvor når hvorfor hvordan fordi hvis da nu her der altid aldrig også kun",
  nb: "og det at jeg hun som han den med var seg for til men hadde ikke meg henne sin hennes der skulle kunne ville gjøre si vite komme gå se få ta gi bli ha være denne dette disse hvem hva hvor når hvorfor hvordan fordi hvis da nå her der alltid aldri også bare",
  fi: "ja ei että kun niin kuin mutta ovat olla oli olen olet olemme olette eivät minä sinä hän tämä tuo nämä nuo mikä kuka missä milloin miksi miten koska jos sitten nyt täällä siellä aina ei koskaan myös vain hyvin paljon",
  cs: "se na je to že ale jak tak už byl byla byli být mít dělat říkat vědět chtít moct muset já ty on ona my vy oni tento tato tyto který která které kdo co kde kdy proč jak protože pokud když tedy velmi jen ještě vždy nikdy tady tam nyní potom před po mezi",
  hr: "se na je to da ali kako tako već bio bila bili biti imati raditi govoriti znati htjeti moći morati ja ti on ona mi vi oni ovaj ova ovi koji koja koje tko što gdje kada zašto kako jer ako kada dakle vrlo samo još uvijek nikada ovdje tamo sada poslije prije poslije između",
  ro: "și din acest această acești aceste care cine unde când cum foarte numai încă întotdeauna niciodată aici acolo acum după înainte între despre pentru că dacă atunci eu tu el ea noi voi ei ele meu tău său nostru vostru lor",
  ca: "els les una uns unes són amb per més del aquest aquesta aquests aquestes qui què on quan com molt només encara sempre mai aquí allà ara després abans entre sobre perquè si llavors jo tu ell ella nosaltres vosaltres ells elles meu teu seu nostre vostre seu",
  et: "ja ei et see kui nii nagu aga olla oli olen oled oleme olete mina sina tema meie teie nemad too need nood mis kes kus millal miks kuidas sest kui siis nüüd siin seal alati mitte kunagi ka ainult väga palju",
  hu: "az és hogy nem van volt meg mint egy én te ő mi ti ők ez ezek azok ki hol mikor miért hogyan mert ha akkor nagyon csak még mindig soha itt ott most után előtt között ról ről tól től ban ben ba be ból ből",
  sk: "sa na je to že ale ako tak už bol bola boli byť mať robiť hovoriť vedieť chcieť môcť musieť ja ty on ona my vy oni tento táto tieto ktorý ktorá ktoré kto čo kde kedy prečo ako pretože ak keď teda veľmi len ešte vždy nikdy tu tam teraz potom pred po medzi",
  sl: "se na je to da ampak kako tako že bil bila bili biti imeti delati govoriti vedeti hoteti moči morati jaz ti on ona mi vi oni ta to ti kateri katera katero kdo kaj kje kdaj zakaj kako ker če ko torej zelo samo še vedno nikoli tukaj tam zdaj potem pred po med",
  lt: "ir iš ant prie už nuo iki apie kaip kas kur kada kodėl aš tu jis ji mes jūs jie jos šis ši šie šios kuris kuri kurie labai tik dar visada niekada čia ten dabar po prieš tarp nes jei tada",
  lv: "un uz no par pie pēc pirms kā kas kur kad kāpēc es tu viņš viņa mēs jūs viņi viņas šis šī šie šīs kurš kura kuri ļoti tikai vēl vienmēr nekad šeit tur tagad pēc pirms starp jo ja tad",
  sw: "na ya kwa katika kutoka hii hiyo kuwa anaweza tayari pia au sababu kama basi mimi wewe yeye sisi ninyi wao yangu yako yake yetu yenu yao sana tu bado daima kamwe hapa pale sasa baada kabla kati kuhusu",
  tl: "ang mga hindi ito iyon ako ikaw siya kami tayo sila maaari rin dahil kung kaya ngunit napaka lamang pa rin palagi hindi kailanman dito doon ngayon pagkatapos bago sa pagitan tungkol"
};

function detectLanguage(text, declaredRaw) {
  var declared = normalizeLang(declaredRaw);
  var sample = String(text || "").slice(0, 12000);
  var letters = (sample.match(/\p{L}/gu) || []).length;
  if (letters < 12) {
    return { lang: declared, confidence: declared ? 0.55 : 0, textChars: letters };
  }
  function count(re) { return (sample.match(re) || []).length; }
  var scripts = [
    ["ja", count(/[\u3040-\u30ff]/g)],
    ["ko", count(/[\uac00-\ud7af]/g)],
    ["th", count(/[\u0e00-\u0e7f]/g)],
    ["he", count(/[\u0590-\u05ff]/g)],
    ["bn", count(/[\u0980-\u09ff]/g)],
    ["el", count(/[\u0370-\u03ff]/g)],
    ["hy", count(/[\u0530-\u058f]/g)],
    ["ka", count(/[\u10a0-\u10ff]/g)],
    ["ta", count(/[\u0b80-\u0bff]/g)],
    ["te", count(/[\u0c00-\u0c7f]/g)],
    ["kn", count(/[\u0c80-\u0cff]/g)],
    ["ml", count(/[\u0d00-\u0d7f]/g)],
    ["gu", count(/[\u0a80-\u0aff]/g)],
    ["pa", count(/[\u0a00-\u0a7f]/g)]
  ];
  scripts.sort(function (a, b) { return b[1] - a[1]; });
  if (scripts[0][1] >= 8 && scripts[0][1] / letters >= 0.25) {
    return { lang: scripts[0][0], confidence: 0.95, textChars: letters };
  }
  var han = count(/[\u4e00-\u9fff]/g);
  if (han >= 8 && han / letters >= 0.25) {
    var traditional = count(/[們這裡國學時會來個為與後點開關問題經濟實體萬東車馬龍書長門問間關係]/g);
    var simplified = count(/[们这里国学时会来个为与后点开关闭问题经济实体万东车马龙书长门问间关系]/g);
    var zh = declared === "zh-Hans" || declared === "zh-Hant"
      ? declared : (traditional > simplified ? "zh-Hant" : "zh-Hans");
    return { lang: zh, confidence: 0.95, textChars: letters };
  }
  var devanagari = count(/[\u0900-\u097f]/g);
  if (devanagari >= 8 && devanagari / letters >= 0.25) {
    var marathi = /(^|\s)(आहे|आहेत|आणि|नाही|मला|तुम्ही|आम्ही|ते|ती|तो)(\s|$)/.test(sample);
    return { lang: marathi ? "mr" : "hi", confidence: 0.92, textChars: letters };
  }
  var arabic = count(/[\u0600-\u06ff]/g);
  if (arabic >= 8 && arabic / letters >= 0.25) {
    var urduMarks = count(/[ٹڈڑےھں]/g);
    var persianMarks = count(/[پچگژ]/g);
    var arabicLang = urduMarks > 2 ? "ur" : (persianMarks > 2 ? "fa" : "ar");
    if ((declared === "ar" || declared === "fa" || declared === "ur") &&
        urduMarks <= 2 && persianMarks <= 2) arabicLang = declared;
    return { lang: arabicLang, confidence: 0.92, textChars: letters };
  }
  var cyrillic = count(/[\u0400-\u04ff]/g);
  if (cyrillic >= 8 && cyrillic / letters >= 0.25) {
    var ukrainian = count(/[іїєґІЇЄҐ]/g);
    var bulgarianWords = /(^|\s)(и|на|в|за|се|не|от|с|че|като|това|тази|тези)(\s|$)/i.test(sample);
    var cyrLang = ukrainian > 1 ? "uk" : (bulgarianWords && declared === "bg" ? "bg" : "ru");
    if (declared === "bg" || declared === "uk" || declared === "ru") {
      if (ukrainian <= 1) cyrLang = declared;
    }
    return { lang: cyrLang, confidence: 0.92, textChars: letters };
  }

  var words = sample.toLowerCase().match(/\p{L}+/gu) || [];
  var scores = {};
  Object.keys(DETECT_STOPWORDS).forEach(function (lang) {
    var set = {};
    DETECT_STOPWORDS[lang].split(/\s+/).forEach(function (w) { set[w] = 1; });
    var score = 0;
    words.forEach(function (w) { if (set[w]) score++; });
    scores[lang] = score;
  });
  // Distinctive letters break ties between closely related languages.
  var bonuses = [
    ["es", /[ñ¿¡]/gi, 3], ["pt", /[ãõ]/gi, 3], ["de", /ß/gi, 4],
    ["tr", /[ğış]/gi, 3], ["pl", /[łżź]/gi, 3], ["cs", /[řěů]/gi, 3],
    ["hu", /[őű]/gi, 3], ["ro", /[ăâîșț]/gi, 2], ["da", /[æø]/gi, 2],
    ["nb", /[æø]/gi, 2], ["sv", /å/gi, 2], ["vi", /[ăâđêôơư]/gi, 2]
  ];
  bonuses.forEach(function (b) {
    scores[b[0]] = (scores[b[0]] || 0) + Math.min(6, count(b[1]) * b[2]);
  });
  var ranked = Object.keys(scores).map(function (lang) {
    return [lang, scores[lang]];
  }).sort(function (a, b) { return b[1] - a[1]; });
  var best = ranked[0] || ["", 0];
  var second = ranked[1] || ["", 0];
  var strong = best[1] >= 5 && best[1] >= second[1] * 1.35;
  if (declared && !strong) {
    // HTML lang is useful evidence, especially on short pages, but a
    // strong content signal above overrides a wrong/template declaration.
    return {
      lang: declared,
      confidence: best[0] === declared ? 0.9 : 0.68,
      textChars: letters
    };
  }
  if (!best[0] || best[1] < 3) {
    return { lang: declared, confidence: declared ? 0.55 : 0, textChars: letters };
  }
  var margin = best[1] / Math.max(1, second[1]);
  var confidence = Math.min(0.96, 0.52 + Math.min(0.24, best[1] / 80) +
    Math.min(0.2, Math.max(0, margin - 1) * 0.12));
  if (declared === best[0]) confidence = Math.min(0.98, confidence + 0.08);
  return { lang: best[0], confidence: confidence, textChars: letters };
}


// ---- page-side functions (serialized into the tab via executeScript) ----
function extractInPage() {
  var skip = { SCRIPT: 1, STYLE: 1, CODE: 1, PRE: 1, TEXTAREA: 1, INPUT: 1, NOSCRIPT: 1, SVG: 1, OPTION: 1 };
  if (!document.body) return { lang: "", texts: [], url: location.href, truncated: false };
  var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
    acceptNode: function (n) {
      var p = n.parentElement;
      if (!p || skip[p.tagName]) return NodeFilter.FILTER_REJECT;
      if (p.closest && p.closest("[translate=no],[aria-hidden=true],.notranslate")) return NodeFilter.FILTER_REJECT;
      return n.nodeValue.trim().length >= 2 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
    }
  });
  var nodes = [], texts = [], n, totalChars = 0, truncated = false;
  while ((n = walker.nextNode())) {
    var original = n.__oxideOriginal !== undefined ? n.__oxideOriginal : n.nodeValue;
    if (texts.length >= 2000 || original.length > 20000 ||
        totalChars + original.length > 120000) {
      truncated = true;
      continue; // leave this node untouched rather than half-translate it
    }
    if (n.__oxideOriginal === undefined) n.__oxideOriginal = n.nodeValue;
    totalChars += original.length;
    nodes.push(n);
    texts.push(n.__oxideOriginal);
  }
  window.__oxideTranslateNodes = nodes;
  if (window.__oxideOriginalLang === undefined) {
    window.__oxideOriginalLang = document.documentElement.lang || "";
  }
  return { lang: window.__oxideOriginalLang, texts: texts, url: location.href, truncated: truncated };
}


function detectInPage() {
  var skip = { SCRIPT: 1, STYLE: 1, CODE: 1, PRE: 1, TEXTAREA: 1, INPUT: 1, NOSCRIPT: 1, SVG: 1, OPTION: 1 };
  var declared = document.documentElement.lang || "";
  if (!declared) {
    var meta = document.querySelector('meta[http-equiv="content-language" i],meta[name="language" i]');
    if (meta) declared = meta.getAttribute("content") || "";
  }
  if (window.__oxideOriginalLang !== undefined && window.__oxideOriginalLang) {
    declared = window.__oxideOriginalLang;
  }
  var parts = [];
  if (document.title) parts.push(document.title);
  var description = document.querySelector('meta[name="description" i],meta[property="og:description" i]');
  if (description) parts.push(description.getAttribute("content") || "");
  if (document.body) {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
      acceptNode: function (n) {
        var p = n.parentElement;
        if (!p || skip[p.tagName]) return NodeFilter.FILTER_REJECT;
        if (p.closest && p.closest("[translate=no],[aria-hidden=true],.notranslate")) return NodeFilter.FILTER_REJECT;
        return n.nodeValue.trim().length >= 2 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
      }
    });
    var total = parts.join(" ").length, n;
    while ((n = walker.nextNode()) && total < 12000) {
      var original = n.__oxideOriginal !== undefined ? n.__oxideOriginal : n.nodeValue;
      parts.push(original);
      total += original.length + 1;
    }
  }
  return { lang: declared, sample: parts.join(" ").slice(0, 12000), url: location.href };
}

function replaceInPage(offset, translations, lang) {
  var nodes = window.__oxideTranslateNodes || [];
  var done = 0;
  for (var i = 0; i < translations.length; i++) {
    var node = nodes[offset + i];
    if (node && translations[i] != null) { node.nodeValue = translations[i]; done++; }
  }
  if (lang) document.documentElement.lang = lang;
  return done;
}

function restoreInPage() {
  var nodes = window.__oxideTranslateNodes || [];
  var done = 0;
  nodes.forEach(function (n) {
    if (n.__oxideOriginal !== undefined) { n.nodeValue = n.__oxideOriginal; done++; }
  });
  if (window.__oxideOriginalLang !== undefined) {
    document.documentElement.lang = window.__oxideOriginalLang;
  }
  return done;
}

// ---- engine ----
function loadEngine() {
  if (bergamotPromise) return bergamotPromise;
  bergamotPromise = fetch(browser.runtime.getURL("bergamot-translator.wasm"))
    .then(function (r) {
      if (!r.ok) throw new Error("wasm_fetch_failed");
      return r.arrayBuffer();
    })
    .then(function (wasmBinary) {
      return new Promise(function (resolve, reject) {
        var bergamot = loadBergamot({
          INITIAL_MEMORY: 41943040, // 40 MiB, as Firefox starts it
          print: function () {},
          printErr: function () {},
          onAbort: function () { reject(new Error("engine_abort")); },
          onRuntimeInitialized: function () {
            Promise.resolve().then(function () { resolve(bergamot); });
          },
          wasmBinary: wasmBinary
        });
      });
    })
    .catch(function (e) { bergamotPromise = null; throw e; });
  return bergamotPromise;
}

function textConfig(modelName) {
  var cfg = {
    "beam-size": "1", "normalize": "1.0", "word-penalty": "0",
    "max-length-break": "128", "mini-batch-words": "1024", "workspace": "128",
    "max-length-factor": "2.0", "skip-cost": "true", "cpu-threads": "0",
    "quiet": "true", "quiet-translation": "true",
    "gemm-precision": /intgemm8\.bin$/.test(modelName || "") ? "int8shiftAll" : "int8shiftAlphaAll",
    "alignment": "soft"
  };
  var indent = "            ", out = "\n";
  Object.keys(cfg).forEach(function (k) { out += indent + k + ": " + cfg[k] + "\n"; });
  return out + indent;
}

function buildModel(bergamot, pair, files) {
  // files: {type: {name, buffer:ArrayBuffer}}
  var mem = {};
  Object.keys(files).forEach(function (type) {
    if (type.indexOf("__") === 0) return; // __from/__to metadata
    var alignment = ALIGNMENTS[type];
    if (!alignment) throw new Error("unknown_file_type:" + type);
    var m = new bergamot.AlignedMemory(files[type].buffer.byteLength, alignment);
    m.getByteArrayView().set(new Uint8Array(files[type].buffer));
    mem[type] = m;
  });
  if (!mem.model) throw new Error("pack_missing_model:" + pair);
  var vocabList = new bergamot.AlignedMemoryList();
  if (mem.vocab) vocabList.push_back(mem.vocab);
  else if (mem.srcvocab && mem.trgvocab) { vocabList.push_back(mem.srcvocab); vocabList.push_back(mem.trgvocab); }
  else throw new Error("pack_missing_vocab:" + pair);
  // Language codes may contain "-" (zh-Hans), so native sends explicit
  // from/to in pack-begin rather than parsing the pair id.
  return new bergamot.TranslationModel(
    files.__from, files.__to, textConfig(files.model.name),
    mem.model, mem.lex || null, vocabList, null
  );
}

function evictModels(keepPairs) {
  Object.keys(models).forEach(function (pair) {
    if (keepPairs.indexOf(pair) === -1) {
      try { models[pair].model.delete(); } catch (e) {}
      delete models[pair];
    }
  });
}

function splitLong(text) {
  if (text.length <= 1000) return [text];
  var pieces = text.match(/[^.!?…。！？\n]+[.!?…。！？\n]*/g) || [text];
  var out = [], cur = "";
  pieces.forEach(function (p) {
    if (cur && (cur + p).length > 1000) { out.push(cur); cur = p; }
    else cur += p;
  });
  if (cur) out.push(cur);
  return out;
}

function translatable(core) {
  // Skip strings with no letters (numbers, punctuation, prices) and bare URLs.
  if (!/\p{L}/u.test(core)) return false;
  if (/^(https?:\/\/|www\.)\S+$/i.test(core)) return false;
  if (/^\S+@\S+\.\S+$/.test(core)) return false;
  return true;
}

// Dedupe identical pieces across nodes; preserve surrounding whitespace
// per node. splitFn breaks an over-long core into translatable pieces.
function buildPlan(texts, splitFn) {
  var jobs = []; // unique pieces
  var jobIndex = {};
  var plan = texts.map(function (raw) {
    var m = /^(\s*)([\s\S]*?)(\s*)$/.exec(raw || "");
    var core = m[2];
    if (!core || !translatable(core)) return null;
    var pieces = splitFn(core).map(function (piece) {
      if (jobIndex[piece] === undefined) { jobIndex[piece] = jobs.length; jobs.push(piece); }
      return jobIndex[piece];
    });
    return { lead: m[1], trail: m[3], pieces: pieces };
  });
  return { jobs: jobs, plan: plan };
}

function applyPlan(texts, built, results) {
  return built.plan.map(function (p, idx) {
    if (!p) return texts[idx];
    return p.lead + p.pieces.map(function (j) { return results[j] || built.jobs[j]; }).join("") + p.trail;
  });
}

async function translateTexts(bergamot, pairModels, texts) {
  if (!service) service = new bergamot.BlockingService({ cacheSize: 0 });
  var built = buildPlan(texts, splitLong);
  var jobs = built.jobs;
  var results = new Array(jobs.length);
  for (var start = 0; start < jobs.length; start += BATCH) {
    var slice = jobs.slice(start, start + BATCH);
    var messages = new bergamot.VectorString();
    var options = new bergamot.VectorResponseOptions();
    slice.forEach(function (t) {
      messages.push_back(t);
      options.push_back({ qualityScores: false, alignment: true, html: false });
    });
    var responses;
    try {
      responses = pairModels.length === 1
        ? service.translate(pairModels[0], messages, options)
        : service.translateViaPivoting(pairModels[0], pairModels[1], messages, options);
      for (var i = 0; i < responses.size(); i++) {
        results[start + i] = responses.get(i).getTranslatedText();
      }
    } finally {
      try { messages.delete(); } catch (e) {}
      try { options.delete(); } catch (e) {}
      if (responses) { try { responses.delete(); } catch (e) {} }
    }
    // Yield so restore/port messages are not starved on long pages.
    await new Promise(function (r) { setTimeout(r, 0); });
  }
  return applyPlan(texts, built, results);
}

// ---- Google engine (opt-in; sends page text to Google) ----
// Oxide/Bergamot codes that Google spells differently.
function googleLang(lang) {
  if (lang === "zh-Hans") return "zh-CN";
  if (lang === "zh-Hant") return "zh-TW";
  if (lang === "nb") return "no";
  return lang;
}

// splitLong caps pieces near 1000 chars, but a punctuation-free run can
// still exceed a Google batch; hard-split those (at a space if possible).
function splitForGoogle(core) {
  var out = [];
  splitLong(core).forEach(function (piece) {
    var rest = piece;
    while (rest.length > GOOGLE_CHUNK_CHARS) {
      var cut = rest.lastIndexOf(" ", GOOGLE_CHUNK_CHARS);
      if (cut < GOOGLE_CHUNK_CHARS / 2) cut = GOOGLE_CHUNK_CHARS;
      out.push(rest.slice(0, cut));
      rest = rest.slice(cut);
    }
    if (rest) out.push(rest);
  });
  return out;
}

// One POST of `q` (one text, or several joined by blank lines). Returns
// {text, detected}: the concatenated translation segments and Google's
// detected source language (may be ""). Throws google_http_<status> on a
// non-2xx reply and google_network on a fetch/parse failure.
async function googlePost(q, sl, tl) {
  var url = GOOGLE_URL + "?client=gtx&sl=" + encodeURIComponent(sl) +
    "&tl=" + encodeURIComponent(tl) + "&dt=t";
  var resp;
  try {
    resp = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8" },
      body: "q=" + encodeURIComponent(q)
    });
  } catch (e) {
    throw new Error("google_network");
  }
  if (!resp.ok) throw new Error("google_http_" + resp.status);
  var data;
  try {
    data = await resp.json();
  } catch (e) {
    throw new Error("google_network");
  }
  var segments = (data && data[0]) || [];
  var text = "";
  segments.forEach(function (seg) { if (seg && seg[0]) text += seg[0]; });
  return { text: text, detected: (data && typeof data[2] === "string") ? data[2] : "" };
}

// Translate one batch of unique texts. They travel joined by blank lines
// and the reply is split the same way; if the counts disagree (Google
// merged/split a paragraph, or a text contained a blank line), fall back
// to one request per text so results can never land on the wrong node.
async function googleBatch(batch, sl, tl, state) {
  if (batch.length === 1) {
    var single = await googlePost(batch[0], sl, tl);
    if (!state.detected && single.detected) state.detected = single.detected;
    return [single.text.trim()];
  }
  var joined = await googlePost(batch.join("\n\n"), sl, tl);
  if (!state.detected && joined.detected) state.detected = joined.detected;
  var parts = joined.text.split(/\r?\n[ \t]*\r?\n/).map(function (p) { return p.trim(); });
  if (parts.length === batch.length) return parts;
  var out = [];
  for (var i = 0; i < batch.length; i++) {
    var one = await googlePost(batch[i], sl, tl);
    if (!state.detected && one.detected) state.detected = one.detected;
    out.push(one.text.trim());
  }
  return out;
}

async function translateTextsGoogle(id, texts, from, to) {
  var built = buildPlan(texts, splitForGoogle);
  var jobs = built.jobs;
  var results = new Array(jobs.length);
  var state = { detected: "" };
  if (!jobs.length) return { translated: applyPlan(texts, built, results), detected: "" };
  var sl = from === "auto" ? "auto" : googleLang(from);
  var tl = googleLang(to);
  // Greedy batches of unique texts under the per-request char budget
  // (separator "\n\n" counts too).
  var batches = [];
  var cur = [], curChars = 0;
  jobs.forEach(function (job, idx) {
    var extra = job.length + (cur.length ? 2 : 0);
    if (cur.length && curChars + extra > GOOGLE_CHUNK_CHARS) {
      batches.push(cur);
      cur = [];
      curChars = 0;
      extra = job.length;
    }
    cur.push(idx);
    curChars += extra;
  });
  if (cur.length) batches.push(cur);

  var done = 0;
  var nextBatch = 0;
  async function worker() {
    while (nextBatch < batches.length) {
      var batchIdx = batches[nextBatch++];
      var batch = batchIdx.map(function (j) { return jobs[j]; });
      var parts = await googleBatch(batch, sl, tl, state);
      batchIdx.forEach(function (j, i) { results[j] = parts[i]; });
      done += batch.length;
      try {
        if (port) port.postMessage({ type: "progress", id: id, done: done, total: jobs.length });
      } catch (e) {}
    }
  }
  var workers = [];
  for (var w = 0; w < Math.min(GOOGLE_CONCURRENCY, batches.length); w++) workers.push(worker());
  await Promise.all(workers);
  return { translated: applyPlan(texts, built, results), detected: state.detected };
}

// ---- tab helpers ----
// Tab binding (audit F-e207de87f8). Native contract needed: send the
// requesting tab as {tabId, url, incognito} on translate/detect/restore
// (url/incognito optional cross-checks). Until native sends tabId, an
// unbound request may only run in the *active, non-incognito* tab -- never
// the last-tab fallback. Google translation and automatic detect are
// refused in incognito tabs unconditionally (page text must never leave a
// private/Tor tab, and detection must not sample one); offline Bergamot /
// restore may run in an incognito tab only when bound to it by tabId (or,
// for restore, when it is the exact tab last translated).
function originOf(u) {
  try { return new URL(u).origin; } catch (e) { return ""; }
}
function stripHash(u) { return String(u || "").split("#")[0]; }
function pickTab(msg, opts) {
  opts = opts || {};
  var wantId = typeof msg.tabId === "number" ? msg.tabId
    : (opts.fallbackTabId != null ? opts.fallbackTabId : null);
  var bound = typeof msg.tabId === "number" || opts.fallbackTabId != null;
  var wantUrl = typeof msg.url === "string" && msg.url ? msg.url
    : (typeof msg.pageUrl === "string" && msg.pageUrl ? msg.pageUrl
    : (opts.fallbackUrl || ""));
  var wantOrigin = typeof msg.origin === "string" && msg.origin ? msg.origin : "";
  var wantIncognito = typeof msg.incognito === "boolean" ? msg.incognito
    : (typeof msg.privateMode === "boolean" ? msg.privateMode
    : (typeof msg.private === "boolean" ? msg.private : null));
  if (opts.refuseIncognito && wantIncognito === true) {
    return Promise.reject(new Error("incognito_refused"));
  }
  return browser.tabs.query({}).then(function (tabs) {
    if (!tabs || !tabs.length) throw new Error("no_tabs");
    var tab = null;
    for (var i = 0; i < tabs.length; i++) {
      if (wantId !== null ? tabs[i].id === wantId : tabs[i].active) {
        tab = tabs[i]; break;
      }
    }
    if (!tab) throw new Error(wantId !== null ? "tab_gone" : "no_active_tab");
    if (wantIncognito !== null && !!tab.incognito !== wantIncognito) {
      throw new Error("tab_mismatch");
    }
    if (wantUrl && stripHash(tab.url) !== stripHash(wantUrl)) {
      throw new Error("tab_mismatch");
    }
    if (wantOrigin && originOf(tab.url) !== wantOrigin) {
      throw new Error("tab_mismatch");
    }
    if (tab.incognito && (opts.refuseIncognito || !bound)) {
      throw new Error("incognito_refused");
    }
    return tab;
  });
}
// Re-check a tab still shows the page we extracted from, before writing
// translations back into it (it may have navigated meanwhile).
function assertTabUrl(tabId, url) {
  if (!url) return Promise.resolve();
  return browser.tabs.query({}).then(function (tabs) {
    for (var i = 0; i < (tabs || []).length; i++) {
      if (tabs[i].id === tabId) {
        if (stripHash(tabs[i].url) !== stripHash(url)) {
          throw new Error("tab_mismatch");
        }
        return;
      }
    }
    throw new Error("tab_gone");
  });
}
// Defensive re-cap in the background, in case extraction ever changes.
function capTexts(texts) {
  var out = [], total = 0, truncated = false;
  for (var i = 0; i < texts.length && out.length < MAX_NODES; i++) {
    var t = String(texts[i] == null ? "" : texts[i]);
    if (t.length > MAX_NODE_CHARS || total + t.length > MAX_TOTAL_CHARS) {
      // Prefix-only: texts[i] must stay aligned with page node i.
      truncated = true;
      break;
    }
    total += t.length;
    out.push(t);
  }
  if (out.length < texts.length) truncated = true;
  return { texts: out, truncated: truncated };
}

function exec(tabId, code) {
  return browser.tabs.executeScript(tabId, { code: code }).then(function (r) { return r && r[0]; });
}

function fail(id, err) {
  delete pending[id];
  var msg = String((err && err.message) || err || "error").slice(0, 200);
  try { port.postMessage({ type: "error", id: id, ok: false, error: msg }); } catch (e) {}
}

async function replaceAll(tabId, translated, to) {
  var count = 0;
  for (var offset = 0; offset < translated.length; offset += 200) {
    var chunk = translated.slice(offset, offset + 200);
    var code = "(" + replaceInPage.toString() + ")(" + offset + "," +
      JSON.stringify(chunk) + "," + JSON.stringify(to) + ")";
    count += (await exec(tabId, code)) || 0;
  }
  return count;
}

async function startTranslate(msg) {
  var isGoogle = msg.engine === "google";
  var tab = await pickTab(msg, { refuseIncognito: isGoogle });
  var page = await exec(tab.id, "(" + extractInPage.toString() + ")()");
  if (!page || !page.texts || !page.texts.length) throw new Error("no_text");
  if (page.url && tab.url && originOf(page.url) !== originOf(tab.url)) {
    throw new Error("tab_mismatch");
  }
  var to = normalizeLang(msg.to || "en");
  var capped = capTexts(page.texts);
  var texts = capped.texts;
  var truncated = capped.truncated || page.truncated === true;
  if (!texts.length) throw new Error("no_text");
  // Google runs only on an explicit engine:"google" from native; anything
  // else (including a missing engine) stays on offline Bergamot.
  if (msg.engine === "google") {
    var pageLang = normalizeLang(page.lang);
    var auto = !msg.from || msg.from === "auto";
    var from = auto ? "auto" : normalizeLang(msg.from);
    if (!auto && !from) throw new Error("unknown_source_language");
    if (!to) throw new Error("unknown_target_language");
    // Don't send text to Google when it is already in the target language.
    if ((auto ? pageLang : from) === to) throw new Error("same_language");
    pending[msg.id] = { tabId: tab.id, from: from, to: to, texts: texts };
    var outcome = await translateTextsGoogle(msg.id, texts, from, to);
    await assertTabUrl(tab.id, page.url || tab.url);
    var count = await replaceAll(tab.id, outcome.translated, to);
    delete pending[msg.id];
    lastTranslatedTab = { tabId: tab.id, url: page.url || tab.url || "", incognito: !!tab.incognito };
    var reportedFrom = auto
      ? (normalizeLang(outcome.detected) || pageLang || "auto")
      : from;
    port.postMessage({ type: "translated", id: msg.id, ok: true, count: count, from: reportedFrom, to: to, truncated: truncated });
    return;
  }
  var fromLang = normalizeLang(msg.from === "auto" ? page.lang : msg.from);
  if (!fromLang) throw new Error("unknown_source_language");
  if (fromLang === to) throw new Error("same_language");
  var pairs = planPairs(fromLang, to);
  pending[msg.id] = { tabId: tab.id, url: page.url || tab.url || "", incognito: !!tab.incognito, truncated: truncated, from: fromLang, to: to, pairs: pairs, texts: texts };
  var loaded = {};
  pairs.forEach(function (pair) { if (models[pair]) loaded[pair] = models[pair].key; });
  port.postMessage({ type: "need-packs", id: msg.id, from: fromLang, to: to, pairs: pairs, loaded: loaded });
}

async function finishTranslate(id) {
  var ctx = pending[id];
  if (!ctx) return;
  var bergamot = await loadEngine();
  evictModels(ctx.pairs);
  var pairModels = ctx.pairs.map(function (pair) {
    if (!models[pair]) throw new Error("pack_not_loaded:" + pair);
    return models[pair].model;
  });
  var translated = await translateTexts(bergamot, pairModels, ctx.texts);
  await assertTabUrl(ctx.tabId, ctx.url);
  var count = await replaceAll(ctx.tabId, translated, ctx.to);
  delete pending[id];
  lastTranslatedTab = { tabId: ctx.tabId, url: ctx.url || "", incognito: !!ctx.incognito };
  port.postMessage({ type: "translated", id: id, ok: true, count: count, from: ctx.from, to: ctx.to, truncated: ctx.truncated === true });
}

function base64ToBuffer(b64) {
  var bin = atob(b64);
  var bytes = new Uint8Array(bin.length);
  for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes.buffer;
}

async function onPackEnd(msg) {
  var inc = incoming[msg.pair];
  if (!inc) throw new Error("pack_not_started:" + msg.pair);
  delete incoming[msg.pair];
  var files = { __from: inc.from, __to: inc.to };
  Object.keys(inc.files).forEach(function (type) {
    var f = inc.files[type];
    if (f.got !== f.chunks) throw new Error("pack_incomplete:" + msg.pair + ":" + type);
    var buf = new Uint8Array(f.size);
    var at = 0;
    f.parts.forEach(function (part) { buf.set(new Uint8Array(part), at); at += part.byteLength; });
    if (at !== f.size) throw new Error("pack_size_mismatch:" + msg.pair + ":" + type);
    files[type] = { name: f.name, buffer: buf.buffer };
  });
  var bergamot = await loadEngine();
  if (models[msg.pair]) { try { models[msg.pair].model.delete(); } catch (e) {} }
  models[msg.pair] = { key: inc.key, model: buildModel(bergamot, msg.pair, files) };
}

function connect() {
  try { port = browser.runtime.connectNative("oxide_translate"); } catch (e) { return; }
  try { port.postMessage({ type: "hello" }); } catch (e) {}
  // Serialize handling: pack-end builds the model asynchronously and
  // packs-ready must not overtake it.
  var queue = Promise.resolve();
  port.onMessage.addListener(function (msg) {
    reconnectDelayMs = 1000;
    if (!msg) return;
    queue = queue.then(async function () {
      try {
        if (msg.type === "translate") await startTranslate(msg);
        else if (msg.type === "detect") {
          var detectTab = await pickTab(msg, { refuseIncognito: true });
          var pageSample = await exec(detectTab.id, "(" + detectInPage.toString() + ")()");
          if (pageSample && pageSample.url && detectTab.url &&
              originOf(pageSample.url) !== originOf(detectTab.url)) {
            throw new Error("tab_mismatch");
          }
          var detected = detectLanguage(pageSample && pageSample.sample, pageSample && pageSample.lang);
          port.postMessage({
            type: "detected", id: msg.id, ok: !!detected.lang,
            lang: detected.lang, confidence: detected.confidence
          });
        } else if (msg.type === "restore") {
          var tab = await pickTab(msg, lastTranslatedTab && typeof msg.tabId !== "number"
            ? { fallbackTabId: lastTranslatedTab.tabId, fallbackUrl: lastTranslatedTab.url }
            : {});
          var count = await exec(tab.id, "(" + restoreInPage.toString() + ")()");
          port.postMessage({ type: "restored", id: msg.id, ok: true, count: count || 0 });
        } else if (msg.type === "pack-begin") {
          var files = {};
          (msg.files || []).forEach(function (f) {
            files[f.type] = { name: f.name, size: f.size, chunks: f.chunks, parts: [], got: 0 };
          });
          incoming[msg.pair] = { key: msg.key, from: msg.from, to: msg.to, files: files };
        } else if (msg.type === "pack-chunk") {
          var inc = incoming[msg.pair];
          var file = inc && inc.files[msg.fileType];
          if (!file) throw new Error("pack_chunk_unexpected");
          file.parts[msg.index] = base64ToBuffer(msg.data);
          file.got++;
        } else if (msg.type === "pack-end") {
          await onPackEnd(msg);
        } else if (msg.type === "packs-ready") {
          await finishTranslate(msg.id);
        } else if (msg.type === "abort") {
          delete pending[msg.id];
        }
      } catch (err) {
        fail(msg.id, err);
      }
    });
  });
  port.onDisconnect.addListener(function () {
    port = null;
    pending = {};
    incoming = {};
    var d = reconnectDelayMs;
    reconnectDelayMs = Math.min(reconnectDelayMs * 2, 30000);
    setTimeout(connect, d);
  });
}
connect();
