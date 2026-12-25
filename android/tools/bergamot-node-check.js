// End-to-end check of the bundled Bergamot engine outside Android:
// loads the exact oxide_translate glue + WASM and translates with a
// downloaded pack directory (model/lex/vocab files as in pack.json).
//
// Usage: node tools/bergamot-node-check.js <pack-dir> <from> <to> "text" [...]
// Example (Spanish pack downloaded in Settings, copied off device, or
// fetched from Mozilla Remote Settings):
//   node tools/bergamot-node-check.js "$pack_dir" es en "Hola, ¿cómo estás?"  # $pack_dir: your own private dir, e.g. under $(mktemp -d)
//
// NOTE: no "use strict" here and the glue is eval'd in global scope on
// purpose: the Emscripten glue's exportAsmFunctions relies on sloppy-mode
// `this` being the global object, exactly as in the extension background
// page where bergamot-translator.js is a classic script.
const fs = require("fs");
const path = require("path");

const [packDir, from, to, ...texts] = process.argv.slice(2);
if (!packDir || !from || !to || !texts.length) {
  console.error('usage: node tools/bergamot-node-check.js <pack-dir> <from> <to> "text" [...]');
  process.exit(64);
}
// The pack directory feeds a WASM parser: refuse a planted symlink or a
// directory/file owned by another user (e.g. at a predictable /tmp path).
{
  const st = fs.lstatSync(packDir);
  if (!st.isDirectory() || st.isSymbolicLink() ||
      (typeof process.getuid === "function" && st.uid !== process.getuid())) {
    console.error("refusing pack dir that is not an owned real directory:", packDir);
    process.exit(65);
  }
}
const extDir = path.join(__dirname, "..", "android/app/src/main/assets/oxide_translate");
const glue = fs.readFileSync(path.join(extDir, "bergamot-translator.js"), "utf8");
eval(glue + "\n;globalThis.loadBergamot = loadBergamot;");
const wasmBinary = fs.readFileSync(path.join(extDir, "bergamot-translator.wasm"));

const files = fs.readdirSync(packDir);
const pick = (re) => files.find((f) => re.test(f));
const packFiles = {
  model: pick(/^model\..*\.bin$/),
  lex: pick(/^lex\..*\.bin$/),
  vocab: pick(/^vocab\..*\.spm$/),
  srcvocab: pick(/^srcvocab\..*\.spm$/),
  trgvocab: pick(/^trgvocab\..*\.spm$/),
};
if (!packFiles.model || (!packFiles.vocab && !(packFiles.srcvocab && packFiles.trgvocab))) {
  console.error("pack dir missing model/vocab files:", files);
  process.exit(65);
}
const ALIGNMENTS = { model: 256, lex: 64, vocab: 64, srcvocab: 64, trgvocab: 64 };

const bergamot = loadBergamot({
  INITIAL_MEMORY: 41943040,
  print: () => {},
  printErr: (...a) => console.error("[bergamot]", ...a),
  onAbort: () => { console.error("engine abort"); process.exit(2); },
  wasmBinary,
  onRuntimeInitialized: async () => {
    await Promise.resolve();
    const mem = {};
    for (const [type, name] of Object.entries(packFiles)) {
      if (!name) continue;
      const filePath = path.join(packDir, name);
      const fst = fs.lstatSync(filePath);
      if (!fst.isFile() || fst.isSymbolicLink() ||
          (typeof process.getuid === "function" && fst.uid !== process.getuid())) {
        console.error("refusing pack file that is not an owned regular file:", filePath);
        process.exit(65);
      }
      const buf = fs.readFileSync(filePath);
      const m = new bergamot.AlignedMemory(buf.byteLength, ALIGNMENTS[type]);
      m.getByteArrayView().set(new Uint8Array(buf));
      mem[type] = m;
    }
    const vocabList = new bergamot.AlignedMemoryList();
    if (mem.vocab) vocabList.push_back(mem.vocab);
    else { vocabList.push_back(mem.srcvocab); vocabList.push_back(mem.trgvocab); }
    const cfg = {
      "beam-size": "1", normalize: "1.0", "word-penalty": "0",
      "max-length-break": "128", "mini-batch-words": "1024", workspace: "128",
      "max-length-factor": "2.0", "skip-cost": "true", "cpu-threads": "0",
      quiet: "true", "quiet-translation": "true",
      "gemm-precision": packFiles.model.endsWith("intgemm8.bin") ? "int8shiftAll" : "int8shiftAlphaAll",
      alignment: "soft",
    };
    const config = "\n" + Object.entries(cfg).map(([k, v]) => `            ${k}: ${v}\n`).join("") + "            ";
    const model = new bergamot.TranslationModel(from, to, config, mem.model, mem.lex || null, vocabList, null);
    const service = new bergamot.BlockingService({ cacheSize: 0 });
    const messages = new bergamot.VectorString();
    const options = new bergamot.VectorResponseOptions();
    for (const t of texts) {
      messages.push_back(t);
      options.push_back({ qualityScores: false, alignment: true, html: false });
    }
    const t0 = Date.now();
    const responses = service.translate(model, messages, options);
    for (let i = 0; i < responses.size(); i++) {
      console.log(JSON.stringify(texts[i]), "=>", JSON.stringify(responses.get(i).getTranslatedText()));
    }
    console.log(`ok: ${responses.size()} translated in ${Date.now() - t0} ms`);
  },
});
