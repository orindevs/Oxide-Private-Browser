// Behaviour check for the pagescripts.js registration watchdog.
// Loads each real pagescripts.js into a VM with a mocked browser API. The first registration never
// settles; the queue must still ack and apply the next script. Run: node tools/pagescripts_watchdog_check.js
//
// Sandbox safety: mocks are created inside the context and only primitive
// JSON strings cross to/from the host, so no host-realm object (whose
// .constructor reaches the host Function/process) is reachable from the
// script under test. eval/Function code generation is disabled inside.
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const FILES = [
  "android/app/src/main/assets/oxide_pagerules/pagescripts.js",
  "android/app/src/main/assets/oxide_tweaks/pagescripts.js",
];

function runOne(file) {
  const src = fs.readFileSync(path.join(__dirname, "..", file), "utf8");
  const ctx = vm.createContext(Object.create(null), {
    codeGeneration: { strings: false, wasm: false },
  });
  const run = (code) => vm.runInContext(code, ctx, { timeout: 5000, filename: file });
  // Fake timers: a setTimeout callback runs as soon as the test asks, so the test does not wait 3 s.
  run(`
    globalThis.__acks = [];
    globalThis.__registers = [];
    globalThis.__unregistered = [];
    globalThis.__timers = [];
    globalThis.__listener = null;
    globalThis.console = { log() {}, warn() {}, error() {} };
    globalThis.setTimeout = (fn) => { __timers.push(fn); return __timers.length; };
    globalThis.clearTimeout = () => {};
    globalThis.browser = {
      runtime: {
        connectNative: () => ({
          postMessage: (m) => { if (m && m.type === "registered") __acks.push(m); },
          onMessage: { addListener: (fn) => { __listener = fn; } },
        }),
      },
      contentScripts: {
        register: (opts) => {
          const n = __registers.length;
          __registers.push(opts.js[0].code);
          if (n === 0) {
            // First registration never settles.
            return new Promise(() => {});
          }
          return Promise.resolve({ unregister: () => { __unregistered.push(n); return Promise.resolve(); } });
        },
      },
    };
  `);
  run(src);
  return {
    state: () => JSON.parse(run(
      "JSON.stringify({acks: __acks, registers: __registers, unregistered: __unregistered})")),
    deliver: (msg) => {
      ctx.__oxide_input = JSON.stringify(msg);
      run("__listener(JSON.parse(__oxide_input))");
    },
    fireTimers: () => run("while (__timers.length) __timers.shift()();"),
  };
}

const flush = () => new Promise((r) => setImmediate(r));

async function check(file) {
  const h = runOne(file);
  h.deliver({ type: "script", code: "/*rules-1*/" });
  await flush();
  // The watchdog has not fired yet, so nothing is acked for the hung registration.
  if (h.state().acks.length !== 0) throw new Error(`${file}: acked before watchdog`);
  // Fire the watchdog timer for the hung registration.
  h.fireTimers();
  await flush();
  if (h.state().acks.length !== 1) throw new Error(`${file}: expected 1 ack after watchdog, got ${h.state().acks.length}`);
  if (h.state().acks[0].ok !== false) throw new Error(`${file}: watchdog ack must carry ok:false`);
  // The next update must still be applied (queue not blocked).
  h.deliver({ type: "script", code: "/*rules-2*/" });
  await flush();
  h.fireTimers();
  await flush();
  if (h.state().registers.length !== 2) throw new Error(`${file}: queue blocked, registers=${h.state().registers.length}`);
  // The second registration resolves, so it is acked exactly once more.
  if (h.state().acks.length !== 2) throw new Error(`${file}: expected 2 acks, got ${h.state().acks.length}`);
  if (h.state().acks[1].ok !== true) throw new Error(`${file}: successful registration ack must carry ok:true`);
  // Stale timers must not add a duplicate ack.
  h.fireTimers();
  await flush();
  if (h.state().acks.length !== 2) throw new Error(`${file}: duplicate ack, got ${h.state().acks.length}`);
  // Empty code (rules off) acks and unregisters the previous script.
  h.deliver({ type: "script", code: "" });
  await flush();
  if (h.state().acks.length !== 3) throw new Error(`${file}: empty script not acked`);
  return "ok";
}

(async () => {
  let failed = 0;
  for (const f of FILES) {
    try {
      console.log(`PASS ${f}: ${await check(f)}`);
    } catch (e) {
      failed++;
      console.log(`FAIL ${e.message}`);
    }
  }
  console.log(failed === 0 ? `${FILES.length} passed, 0 failed` : `${failed} failed`);
  process.exit(failed === 0 ? 0 : 1);
})();
