// Behaviour check for the pagescripts.js registration watchdog.
// Loads each real pagescripts.js into a VM with a mocked browser API. The first registration never
// settles; the queue must still ack and apply the next script. Run: node tools/pagescripts_watchdog_check.js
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
  const acks = [];
  const registers = [];
  const unregistered = [];
  let listener = null;
  // Fake timers: a setTimeout callback runs as soon as the test asks, so the test does not wait 3 s.
  const timers = [];
  const ctx = {
    console,
    Promise,
    setTimeout: (fn) => { timers.push(fn); return timers.length; },
    browser: {
      runtime: {
        connectNative: () => ({
          postMessage: (m) => { if (m && m.type === "registered") acks.push(m); },
          onMessage: { addListener: (fn) => { listener = fn; } },
        }),
      },
      contentScripts: {
        register: (opts) => {
          const n = registers.length;
          registers.push(opts.js[0].code);
          if (n === 0) {
            // First registration never settles.
            return new Promise(() => {});
          }
          return Promise.resolve({ unregister: () => { unregistered.push(n); return Promise.resolve(); } });
        },
      },
    },
  };
  vm.createContext(ctx);
  vm.runInContext(src, ctx, { filename: file });
  return { ctx, acks, registers, unregistered, deliver: (msg) => listener(msg), timers };
}

const flush = () => new Promise((r) => setImmediate(r));

async function check(file) {
  const h = runOne(file);
  h.deliver({ type: "script", code: "/*rules-1*/" });
  await flush();
  // The watchdog has not fired yet, so nothing is acked for the hung registration.
  if (h.acks.length !== 0) throw new Error(`${file}: acked before watchdog`);
  // Fire the watchdog timer for the hung registration.
  while (h.timers.length) h.timers.shift()();
  await flush();
  if (h.acks.length !== 1) throw new Error(`${file}: expected 1 ack after watchdog, got ${h.acks.length}`);
  if (h.acks[0].ok !== false) throw new Error(`${file}: watchdog ack must carry ok:false`);
  // The next update must still be applied (queue not blocked).
  h.deliver({ type: "script", code: "/*rules-2*/" });
  await flush();
  while (h.timers.length) h.timers.shift()();
  await flush();
  if (h.registers.length !== 2) throw new Error(`${file}: queue blocked, registers=${h.registers.length}`);
  // The second registration resolves, so it is acked exactly once more.
  if (h.acks.length !== 2) throw new Error(`${file}: expected 2 acks, got ${h.acks.length}`);
  if (h.acks[1].ok !== true) throw new Error(`${file}: successful registration ack must carry ok:true`);
  // Stale timers must not add a duplicate ack.
  while (h.timers.length) h.timers.shift()();
  await flush();
  if (h.acks.length !== 2) throw new Error(`${file}: duplicate ack, got ${h.acks.length}`);
  // Empty code (rules off) acks and unregisters the previous script.
  h.deliver({ type: "script", code: "" });
  await flush();
  if (h.acks.length !== 3) throw new Error(`${file}: empty script not acked`);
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
