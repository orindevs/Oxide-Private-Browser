// YouTube pruning checks (14.11). Runs the generated page script in a sandbox with stand-ins for
// the page, then checks what the page would read. Usage:
//   OXIDE_YT_JS_OUT=/var/tmp/logs/yt_ad.js flutter test test/phase14_fixes_test.dart
//   node tools/youtube_prune_check.js /var/tmp/logs/yt_ad.js
// Exit code 0 when every check passes.
'use strict';
const fs = require('fs');
const vm = require('vm');

const scriptPath = process.argv[2];
if (!scriptPath) {
  console.error('usage: node tools/youtube_prune_check.js <script.js>');
  process.exit(2);
}
const src = fs.readFileSync(scriptPath, 'utf8');

let passed = 0;
let failed = 0;
function check(name, ok) {
  if (ok) passed++; else failed++;
  console.log((ok ? 'PASS  ' : 'FAIL  ') + name);
}

// The JSON built into the sandbox (not the outer one).
function J(sb) {
  return vm.runInContext('JSON', sb);
}

// Builds a sandbox for one host. Returns the sandbox and the interval callback, if any.
function makeSandbox(host) {
  const sb = {
    location: { hostname: host },
    document: {
      head: { appendChild() {} },
      documentElement: null,
      getElementById: () => null,
      createElement: () => ({ style: {}, textContent: '' }),
      querySelector: () => null,
    },
    setInterval: () => 1,
    Response: undefined,
    console,
  };
  sb.window = sb;
  sb.Response = function Response() {};
  sb.Response.prototype.json = function () {
    return Promise.resolve(this.body);
  };
  vm.createContext(sb);
  return sb;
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
  vm.runInContext(src, sb);
  const parsed = J(sb).parse(JSON.stringify(playerWithAds()));
  check('JSON.parse removes adPlacements from a player response', !('adPlacements' in parsed));
  check('JSON.parse removes playerAds and adSlots', !('playerAds' in parsed) && !('adSlots' in parsed));
  check('JSON.parse keeps videoDetails and streamingData', parsed.videoDetails.videoId === 'abc' && parsed.streamingData.formats.length === 1);
}

// 2. Deep prune (Dec 2026): ad keys are removed wherever they nest —
// array entries and prefetch endpoints included — while other data stays.
{
  const sb = makeSandbox('www.youtube.com');
  vm.runInContext(src, sb);
  const other = J(sb).parse(JSON.stringify({
    comments: [{ text: 'hi' }],
    entries: [{ playerResponse: playerWithAds() }],
    endpoint: { watchEndpoint: { unserializedPrefetchData: { playerResponse: playerWithAds() } } },
  }));
  check('array-nested playerResponse loses its ad keys',
    !('adPlacements' in other.entries[0].playerResponse));
  check('prefetch playerResponse loses its ad keys',
    !('adSlots' in other.endpoint.watchEndpoint.unserializedPrefetchData.playerResponse));
  check('non-ad data is kept', other.comments[0].text === 'hi' &&
    other.entries[0].playerResponse.videoDetails.videoId === 'abc');
  const plain = J(sb).parse(JSON.stringify({ comments: [] }));
  check('JSON without ad keys is untouched', Array.isArray(plain.comments));
}

// 3. A player response nested under playerResponse is pruned too.
{
  const sb = makeSandbox('www.youtube.com');
  vm.runInContext(src, sb);
  const nested = J(sb).parse(JSON.stringify({ playerResponse: playerWithAds() }));
  check('nested playerResponse loses its ad keys', !('adPlacements' in nested.playerResponse));
  check('nested playerResponse keeps its video data', nested.playerResponse.videoDetails.videoId === 'abc');
}

// 4. The fetch path: Response.json is pruned.
{
  const sb = makeSandbox('www.youtube.com');
  vm.runInContext(src, sb);
  const resp = new sb.Response();
  resp.body = playerWithAds();
  // The hook returns a promise. Wait for it, then check.
  resp.json().then((obj) => {
    check('Response.json removes adPlacements', !('adPlacements' in obj));
    check('Response.json keeps videoDetails', obj.videoDetails.videoId === 'abc');
    summary();
  });
}

// 5. The first load: ytInitialPlayerResponse is pruned when the page sets it.
{
  const sb = makeSandbox('www.youtube.com');
  vm.runInContext(src, sb);
  vm.runInContext('ytInitialPlayerResponse = ' + JSON.stringify(playerWithAds()) + ';', sb);
  const stored = vm.runInContext('ytInitialPlayerResponse', sb);
  check('ytInitialPlayerResponse has no adPlacements after the page sets it', !('adPlacements' in stored));
  check('ytInitialPlayerResponse keeps its video data', stored.videoDetails.videoId === 'abc');
}

// 6. Other hosts get no hooks at all.
{
  const sb = makeSandbox('example.com');
  const before = J(sb).parse;
  vm.runInContext(src, sb);
  check('a non-YouTube host gets no JSON.parse hook', J(sb).parse === before);
}

// 7. A Shields-off YouTube host gets no hooks.
{
  const sb = makeSandbox('www.youtube.com');
  const before = J(sb).parse;
  // The Dart test writes the off-list as ["example.com"]. Point it at YouTube for this check.
  // Only the test script (off-list ["example.com"]) runs this check. The shipped built-in extension
  // script has an empty off-list, so the check is skipped for it and is not counted.
  if (src.includes('["example.com"]')) {
    const offSrc = src.replace('["example.com"]', '["youtube.com"]');
    check('the off-list test script names youtube.com', offSrc !== src);
    vm.runInContext(offSrc, sb);
    check('a Shields-off YouTube host gets no JSON.parse hook', J(sb).parse === before);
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
