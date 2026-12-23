// Simulate the native side of the oxide_translate protocol against the real
// background.js + bundled engine, streaming a pack in base64 chunks exactly
// as TranslateExtension.kt does, then translate + restore.
// Usage: node tools/bergamot-protocol-check.js <es-en-pack-dir>
// No "use strict": glue needs sloppy global eval (as in extension bg page).
const fs = require("fs");
const path = require("path");
const EXT = path.join(__dirname, "..", "android/app/src/main/assets/oxide_translate");

let portListener = null;
const sent = [];
const fakePort = {
  postMessage: (m) => { sent.push(m); onNativeMessage(m); },
  onMessage: { addListener: (fn) => { portListener = fn; } },
  onDisconnect: { addListener: () => {} },
};
let replaced = null, restored = false;
globalThis.browser = {
  runtime: {
    connectNative: () => fakePort,
    getURL: (p) => "file://" + path.join(EXT, p),
  },
  tabs: {
    query: async () => [{ id: 1, active: true }],
    executeScript: async (id, { code }) => {
      if (code.includes("extractInPage")) {
        return [{ lang: "es", texts: ["  Hola, ¿cómo estás hoy?  ", "La privacidad es un derecho humano fundamental.", "12345"] }];
      }
      if (code.includes("replaceInPage")) { replaced = code; return [3]; }
      if (code.includes("restoreInPage")) { restored = true; return [3]; }
      throw new Error("unexpected code");
    },
  },
};
globalThis.fetch = async (url) => {
  const buf = fs.readFileSync(url.replace("file://", ""));
  return { ok: true, arrayBuffer: async () => buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength) };
};

eval(fs.readFileSync(path.join(EXT, "bergamot-translator.js"), "utf8"));
eval(fs.readFileSync(path.join(EXT, "background.js"), "utf8"));

const PACK = process.argv[2];
if (!PACK) { console.error("usage: node tools/bergamot-protocol-check.js <es-en-pack-dir>"); process.exit(64); }
const packFiles = [
  ["model", "model.esen.intgemm.alphas.bin"],
  ["lex", "lex.50.50.esen.s2t.bin"],
  ["vocab", "vocab.esen.spm"],
];
const CHUNK = 384 * 1024;
function streamPack(id, pair) {
  const files = packFiles.map(([type, name]) => {
    const size = fs.statSync(path.join(PACK, name)).size;
    return { type, name, size, chunks: Math.ceil(size / CHUNK) };
  });
  portListener({ type: "pack-begin", id, pair, key: "testkey", from: "es", to: "en", files });
  for (const [type, name] of packFiles) {
    const buf = fs.readFileSync(path.join(PACK, name));
    for (let i = 0, idx = 0; i < buf.length; i += CHUNK, idx++) {
      portListener({ type: "pack-chunk", id, pair, fileType: type, index: idx, data: buf.subarray(i, i + CHUNK).toString("base64") });
    }
  }
  portListener({ type: "pack-end", id, pair });
  portListener({ type: "packs-ready", id });
}

let phase = 0;
function onNativeMessage(m) {
  console.log("ext -> native:", m.type, m.error || "", m.count !== undefined ? "count=" + m.count : "", m.pairs ? m.pairs.join(",") : "");
  if (m.type === "need-packs" && phase === 0) {
    phase = 1;
    if (m.from !== "es" || m.to !== "en" || m.pairs[0] !== "es-en") { console.error("FAIL need-packs", m); process.exit(1); }
    streamPack(m.id, "es-en");
  } else if (m.type === "translated") {
    console.log("replace code contains:", replaced && replaced.slice(0, 220));
    if (!replaced || !/how are you today/i.test(replaced) || !/fundamental human right/i.test(replaced)) {
      console.error("FAIL translated text not in replace payload"); process.exit(1);
    }
    if (!replaced.includes("12345")) { console.error("FAIL number node not preserved"); process.exit(1); }
    phase = 2;
    portListener({ type: "restore", id: 99 });
  } else if (m.type === "restored") {
    console.log(restored ? "PASS protocol + engine + restore" : "FAIL restore not executed");
    process.exit(restored ? 0 : 1);
  } else if (m.type === "error") {
    console.error("FAIL error from extension:", m); process.exit(1);
  }
}
setTimeout(() => portListener({ type: "translate", id: 42, from: "auto", to: "en" }), 50);
setTimeout(() => { console.error("FAIL timeout, phase", phase); process.exit(1); }, 60000);
