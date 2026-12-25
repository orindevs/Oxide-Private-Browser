// YouTube pruning checks (14.11). Runs the generated page script in a sandbox with stand-ins for
// the page, then checks what the page would read. Usage (private temp dir, never a
// predictable shared path):
//   d=$(mktemp -d) && OXIDE_YT_JS_OUT="$d/yt_ad.js" flutter test test/phase14_fixes_test.dart
//   node tools/youtube_prune_check.js "$d/yt_ad.js"
// Exit code 0 when every check passes.
//
// Sandbox safety: Node's vm is not a security boundary if host-realm objects
// are handed in (their .constructor reaches the host Function/process). So
// every mock below is created *inside* the context, only primitive strings
// cross from the host, eval/Function code generation is disabled inside,
// and the script file itself must be a regular, non-symlink file owned by
// this user.
'use strict';
const fs = require('fs');
const vm = require('vm');

const scriptPath = process.argv[2];
if (!scriptPath) {
  console.error('usage: node tools/youtube_prune_check.js <script.js>');
  process.exit(2);
}
const st = fs.lstatSync(scriptPath);
if (!st.isFile() || st.isSymbolicLink()) {
  console.error('refusing script that is not a regular file: ' + scriptPath);
  process.exit(2);
}
if (typeof process.getuid === 'function' && st.uid !== process.getuid()) {
  console.error('refusing script owned by uid ' + st.uid + ': ' + scriptPath);
  process.exit(2);
}
if (st.size > 10 * 1024 * 1024) {
  console.error('refusing oversized script: ' + scriptPath);
  process.exit(2);
}
const src = fs.readFileSync(scriptPath, 'utf8');

let passed = 0;
let failed = 0;
function check(name, ok) {
  if (ok) passed++; else failed++;
  console.log((ok ? 'PASS  ' : 'FAIL  ') + name);
}

function run(sb, code) {
  return vm.runInContext(code, sb, { timeout: 5000 });
}

// Builds a sandbox for one host. All mocks are defined by code running
// inside the context, so nothing host-realm is reachable from the script.
function makeSandbox(host) {
  const sb = vm.createContext(Object.create(null), {
    codeGeneration: { strings: false, wasm: false },
  });
  run(sb, `
    globalThis.window = globalThis;
    globalThis.location = { hostname: ${JSON.stringify(host)} };
    globalThis.document = {
      head: { appendChild() {} },
      documentElement: null,
      getElementById: () => null,
      createElement: () => ({ style: {}, textContent: '' }),
      querySelector: () => null,
    };
    globalThis.setInterval = () => 1;
    globalThis.console = { log() {}, warn() {}, error() {} };
    globalThis.Response = class Response {
      json() { return Promise.resolve(this.body); }
    };
  `);
  return sb;
}

// JSON.parse inside the sandbox (through its hook), from a primitive string.
function parseIn(sb, value) {
  sb.__oxide_input = JSON.stringify(value);
  return run(sb, 'JSON.parse(__oxide_input)');
}

const playerWithAds = () => ({
  videoDetails: { videoId: 'abc', title: 'Video' },
  streamingData: { formats: [{ itag: 18 }] },
  playabilityStatus: { status: 'OK' },
  adPlacements: [{ adPlacementRenderer: {} }],
  playerAds: [{ playerLegacyDesktopWatchAdsRenderer: {} }],
  adSlots: [{ adSlotRenderer: {} }],
});

// 1. JSON.parse on a player response removes ad keys and keeps the video data.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, src);
  const parsed = parseIn(sb, playerWithAds());
  check('JSON.parse removes adPlacements from a player response', !('adPlacements' in parsed));
  check('JSON.parse removes playerAds and adSlots', !('playerAds' in parsed) && !('adSlots' in parsed));
  check('JSON.parse keeps videoDetails and streamingData', parsed.videoDetails.videoId === 'abc' && parsed.streamingData.formats.length === 1);
}

// 2. Deep prune (Dec 2026): ad keys are removed wherever they nest —
// array entries and prefetch endpoints included — while other data stays.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, src);
  const other = parseIn(sb, {
    comments: [{ text: 'hi' }],
    entries: [{ playerResponse: playerWithAds() }],
    endpoint: { watchEndpoint: { unserializedPrefetchData: { playerResponse: playerWithAds() } } },
  });
  check('array-nested playerResponse loses its ad keys',
    !('adPlacements' in other.entries[0].playerResponse));
  check('prefetch playerResponse loses its ad keys',
    !('adSlots' in other.endpoint.watchEndpoint.unserializedPrefetchData.playerResponse));
  check('non-ad data is kept', other.comments[0].text === 'hi' &&
    other.entries[0].playerResponse.videoDetails.videoId === 'abc');
  const plain = parseIn(sb, { comments: [] });
  check('JSON without ad keys is untouched', Array.isArray(plain.comments));
}

// 3. A player response nested under playerResponse is pruned too.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, src);
  const nested = parseIn(sb, { playerResponse: playerWithAds() });
  check('nested playerResponse loses its ad keys', !('adPlacements' in nested.playerResponse));
  check('nested playerResponse keeps its video data', nested.playerResponse.videoDetails.videoId === 'abc');
}

// 4. The fetch path: Response.json is pruned. Built and read back entirely
// inside the sandbox; only a JSON string crosses to the host.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, src);
  sb.__oxide_input = JSON.stringify(playerWithAds());
  const jsonPromise = run(sb, `(() => {
    const resp = new Response();
    resp.body = JSON.parse(__oxide_input);
    return resp.json().then((obj) => JSON.stringify(obj));
  })()`);
  jsonPromise.then((json) => {
    const obj = JSON.parse(json);
    check('Response.json removes adPlacements', !('adPlacements' in obj));
    check('Response.json keeps videoDetails', obj.videoDetails.videoId === 'abc');
    summary();
  });
}

// 5. The first load: ytInitialPlayerResponse is pruned when the page sets it.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, src);
  run(sb, 'ytInitialPlayerResponse = ' + JSON.stringify(playerWithAds()) + ';');
  const stored = JSON.parse(run(sb, 'JSON.stringify(ytInitialPlayerResponse)'));
  check('ytInitialPlayerResponse has no adPlacements after the page sets it', !('adPlacements' in stored));
  check('ytInitialPlayerResponse keeps its video data', stored.videoDetails.videoId === 'abc');
}

// 6. Other hosts get no hooks at all.
{
  const sb = makeSandbox('example.com');
  run(sb, '__oxide_before = JSON.parse;');
  run(sb, src);
  check('a non-YouTube host gets no JSON.parse hook', run(sb, 'JSON.parse === __oxide_before') === true);
}

// 7. A Shields-off YouTube host gets no hooks.
{
  const sb = makeSandbox('www.youtube.com');
  run(sb, '__oxide_before = JSON.parse;');
  // The Dart test writes the off-list as ["example.com"]. Point it at YouTube for this check.
  // Only the test script (off-list ["example.com"]) runs this check. The shipped built-in extension
  // script has an empty off-list, so the check is skipped for it and is not counted.
  if (src.includes('["example.com"]')) {
    const offSrc = src.replace('["example.com"]', '["youtube.com"]');
    check('the off-list test script names youtube.com', offSrc !== src);
    run(sb, offSrc);
    check('a Shields-off YouTube host gets no JSON.parse hook', run(sb, 'JSON.parse === __oxide_before') === true);
  } else {
    console.log('SKIP  Shields-off checks (script has no test off-list; run the test script for these)');
  }
}

// Summary is printed once the async check has run.
let summaryPrinted = false;
function summary() {
  if (summaryPrinted) return;
  summaryPrinted = true;
  console.log('---');
  console.log(passed + '/' + (passed + failed) + ' checks passed');
  process.exit(failed === 0 ? 0 : 1);
}
// Synchronous checks are done; the async one reports the summary. Fallback if it never fires.
setTimeout(summary, 500);
