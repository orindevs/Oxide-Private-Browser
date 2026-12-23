// Local page-language detection check for the oxide_translate extension.
// Detection must return only {lang, confidence}; sampled page text stays in
// the extension and is never sent to Google to decide whether to offer.
// Usage: node tools/translate-detect-check.js
const fs = require("fs");
const path = require("path");
const EXT = path.join(__dirname, "..", "android/app/src/main/assets/oxide_translate");

let portListener = null;
let currentSample = { lang: "", sample: "" };
const waiters = new Map();
const fakePort = {
  postMessage: (m) => {
    if (m.type === "detected" && waiters.has(m.id)) {
      waiters.get(m.id)(m);
      waiters.delete(m.id);
    }
  },
  onMessage: { addListener: (fn) => { portListener = fn; } },
  onDisconnect: { addListener: () => {} },
};
globalThis.browser = {
  runtime: {
    connectNative: () => fakePort,
    getURL: (p) => "file://" + path.join(EXT, p),
  },
  tabs: {
    query: async () => [{ id: 1, active: true }],
    executeScript: async (id, { code }) => {
      if (code.includes("detectInPage")) return [currentSample];
      throw new Error("unexpected code");
    },
  },
};

eval(fs.readFileSync(path.join(EXT, "background.js"), "utf8"));

let nextId = 1;
function detect(lang, sample) {
  currentSample = { lang, sample };
  const id = nextId++;
  return new Promise((resolve, reject) => {
    waiters.set(id, resolve);
    portListener({ type: "detect", id });
    setTimeout(() => reject(new Error("detect timeout")), 5000);
  });
}

(async () => {
  const cases = [
    ["es", "El perro es un animal que vive con las personas y es muy importante para la familia porque siempre está en la casa con todos.", "es"],
    ["en", "El perro es un animal que vive con las personas y es muy importante para la familia porque siempre está en la casa con todos.", "es"],
    ["fr", "Le chien est un animal qui vit avec les personnes dans la maison et il est très important pour la famille parce que nous sommes toujours avec lui.", "fr"],
    ["de", "Der Hund ist ein Tier und er lebt mit den Menschen in dem Haus, weil er für die Familie sehr wichtig ist und immer bei uns ist.", "de"],
    ["ur", "یہ ایک کتاب ہے اور اس میں بہت سی کہانیاں ہیں جو بچوں کے لیے ہیں اور وہ اسے ہر دن پڑھتے ہیں۔", "ur"],
    ["ar", "هذا كتاب جديد وفيه قصص كثيرة للأطفال وهم يقرأون هذا الكتاب في كل يوم مع العائلة في البيت.", "ar"],
    ["ja", "これは日本の本です。子どもたちは毎日この本を読んでいます。家族と一緒に家で読むことが大切です。", "ja"],
    ["zh-CN", "这是一本中文书，孩子们每天都在家里和家人一起读这本书，这是非常重要的。", "zh-Hans"],
    ["es", "Hola", "es"],
    ["", "The dog is an animal that lives with people in the house and it is very important for the family because we are always with it.", "en"],
  ];
  for (const [declared, sample, expected] of cases) {
    const res = await detect(declared, sample);
    if (!res.ok || res.lang !== expected || !(res.confidence >= 0.45)) {
      console.error("FAIL", { declared, expected, res });
      process.exit(1);
    }
    if (JSON.stringify(res).includes(sample.slice(0, 24))) {
      console.error("FAIL sampled text leaked to native", res);
      process.exit(1);
    }
    console.log("ok", declared || "(none)", "->", res.lang, res.confidence.toFixed(2));
  }
  console.log("PASS translate detection", cases.length + "/" + cases.length);
})().catch((err) => {
  console.error("FAIL", err);
  process.exit(1);
});
