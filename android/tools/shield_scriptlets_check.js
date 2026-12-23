// Checks Oxide's own adblock-rust scriptlet resources
// (ShieldScriptletResources.kt): extracts the JS bodies from the Kotlin
// source and runs them, so what is tested is what ships.
// Run: node tools/shield_scriptlets_check.js
'use strict';
const fs = require('fs');
const path = require('path');

const kt = fs.readFileSync(path.join(__dirname, '..', 'android', 'app', 'src',
  'main', 'kotlin', 'org', 'oxide', 'browser', 'ShieldScriptletResources.kt'), 'utf8');
const helper = kt.match(/private const val PRUNE_HELPER = """([\s\S]*?)"""/)[1];
const bodies = [...kt.matchAll(/body = """([\s\S]*?)"""\.trimIndent\(\)/g)]
  .map(m => m[1].replace('$PRUNE_HELPER', helper)
    .split('\n').map(l => l.startsWith(' '.repeat(16)) ? l.slice(16) : l).join('\n'));

let pass = 0, fail = 0;
function check(name, ok) {
  if (ok) { pass++; console.log('PASS ' + name); }
  else { fail++; console.log('FAIL ' + name); }
}
check('four scriptlet bodies extracted from Kotlin source', bodies.length === 4);
check('catalog names json-prune / fetch / xhr / set-constant',
  ['json-prune.js', 'json-prune-fetch-response.js',
   'json-prune-xhr-response.js', 'set-constant.js', 'noop.js']
    .every(n => kt.includes('"' + n + '"')));

global.window = global;
// eslint-disable-next-line no-eval
(0, eval)(bodies.join('\n')); // global scope, as injected

// json-prune: nested + top-level paths, video data kept.
oxideJsonPrune('playerResponse.adPlacements playerAds adSlots');
const o = JSON.parse(JSON.stringify({
  playerResponse: { adPlacements: [1], videoDetails: { videoId: 'x' } },
  playerAds: [2], adSlots: [3],
}));
check('json-prune removes nested adPlacements, keeps videoDetails',
  !('adPlacements' in o.playerResponse) && o.playerResponse.videoDetails.videoId === 'x');
check('json-prune removes top-level playerAds/adSlots',
  !('playerAds' in o) && !('adSlots' in o));

// set-constant (alias `set` in lists).
oxideSetConstant('ytInitialPlayerResponse.adPlacements', 'null');
check('set-constant sets a nested constant',
  window.ytInitialPlayerResponse.adPlacements === null);

// json-prune-fetch-response with the propsToMatch URL pattern shape the
// uBlock Origin quick-fixes YouTube rules use.
global.Headers = class { delete() {} };
global.Response = class {
  constructor(body, init) { this.body = body; Object.assign(this, init); }
};
window.fetch = () => Promise.resolve({
  status: 200, statusText: 'OK', headers: {},
  clone() {
    return {
      text: () => Promise.resolve(JSON.stringify({
        adPlacements: [1],
        playerResponse: { adSlots: [2], videoDetails: {} },
      })),
    };
  },
});
oxideJsonPruneFetchResponse(
  'adPlacements playerResponse.adSlots', '', 'propsToMatch', '/\\/player(\\?|$)/');
window.fetch('https://www.youtube.com/youtubei/v1/player?x=1').then(r => {
  const obj = JSON.parse(r.body);
  check('json-prune-fetch-response prunes the player response',
    !('adPlacements' in obj) && !('adSlots' in obj.playerResponse));
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
});
