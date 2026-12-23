// Tests for ui/qr.js (OxideQR). Run: node scripts/test-qr.mjs
//
// Beyond shape checks, this script fully decodes every symbol it encodes:
// it reads the format information (both copies, BCH-checked, ECC level M),
// unmasks the data area, walks the zigzag placement, de-interleaves the
// blocks, verifies every Reed-Solomon block has zero syndromes, and checks
// the byte-mode payload round-trips to the original UTF-8 bytes. The
// encoder was additionally verified module-for-module against the Dart
// `qr` package (ECC M, byte mode) during development.
import { createRequire } from 'node:module';
import assert from 'node:assert/strict';

const require = createRequire(import.meta.url);
const OxideQR = require('../ui/qr.js');

// ECC level M block table, versions 1-10: [count, total cw, data cw] groups.
const BLOCKS_M = [
  [[1, 26, 16]],
  [[1, 44, 28]],
  [[1, 70, 44]],
  [[2, 50, 32]],
  [[2, 67, 43]],
  [[4, 43, 27]],
  [[4, 49, 31]],
  [[2, 60, 38], [2, 61, 39]],
  [[3, 58, 36], [2, 59, 37]],
  [[4, 69, 43], [1, 70, 44]],
];
const ALIGNMENT = [
  [], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34],
  [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50], [6, 30, 54],
];
// Remainder bits per version 1-10.
const REMAINDER_BITS = [0, 7, 7, 7, 7, 7, 0, 0, 0, 0];

let checks = 0;
function ok(cond, msg) {
  checks++;
  assert.ok(cond, msg);
}
function eq(actual, expected, msg) {
  checks++;
  assert.deepEqual(actual, expected, msg);
}

// ---- GF(256) for syndrome checks ----------------------------------------
const GF_EXP = new Array(512);
const GF_LOG = new Array(256);
{
  let x = 1;
  for (let i = 0; i < 255; i++) {
    GF_EXP[i] = x;
    GF_LOG[x] = i;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
  }
  for (let i = 255; i < 512; i++) GF_EXP[i] = GF_EXP[i - 255];
}
const gfMul = (a, b) => (a === 0 || b === 0 ? 0 : GF_EXP[GF_LOG[a] + GF_LOG[b]]);

// Evaluate a codeword block (highest-degree first) at alpha^power.
function polyEval(coeffs, power) {
  let result = 0;
  for (const c of coeffs) result = gfMul(result, GF_EXP[power]) ^ c;
  return result;
}

function bchRemainder(value, generator) {
  let d = value;
  const bits = (n) => {
    let b = 0;
    while (n !== 0) { b++; n >>= 1; }
    return b;
  };
  while (bits(d) >= bits(generator)) d ^= generator << (bits(d) - bits(generator));
  return d;
}

function blocksFor(version) {
  const blocks = [];
  for (const [count, total, data] of BLOCKS_M[version - 1]) {
    for (let i = 0; i < count; i++) blocks.push({ total, data });
  }
  return blocks;
}

// Function-module map: true where a module is not data.
function functionModules(version, size) {
  const fn = Array.from({ length: size }, () => new Array(size).fill(false));
  const mark = (r, c) => { if (r >= 0 && r < size && c >= 0 && c < size) fn[r][c] = true; };
  // Finder + separator + format zones in the three corners.
  for (let r = 0; r <= 8; r++) for (let c = 0; c <= 8; c++) mark(r, c);
  for (let r = 0; r <= 8; r++) for (let c = size - 8; c < size; c++) mark(r, c);
  for (let r = size - 8; r < size; r++) for (let c = 0; c <= 8; c++) mark(r, c);
  // Timing.
  for (let i = 0; i < size; i++) { mark(6, i); mark(i, 6); }
  // Alignment patterns.
  for (const r of ALIGNMENT[version - 1]) {
    for (const c of ALIGNMENT[version - 1]) {
      // Skip the three that would overlap finder patterns.
      if ((r === 6 && c === 6) || (r === 6 && c === size - 7) ||
          (r === size - 7 && c === 6)) continue;
      for (let dr = -2; dr <= 2; dr++) {
        for (let dc = -2; dc <= 2; dc++) mark(r + dr, c + dc);
      }
    }
  }
  // Version information areas.
  if (version >= 7) {
    for (let r = 0; r < 6; r++) for (let c = size - 11; c <= size - 9; c++) mark(r, c);
    for (let c = 0; c < 6; c++) for (let r = size - 11; r <= size - 9; r++) mark(r, c);
  }
  return fn;
}

function maskApplies(mask, r, c) {
  switch (mask) {
    case 0: return (r + c) % 2 === 0;
    case 1: return r % 2 === 0;
    case 2: return c % 3 === 0;
    case 3: return (r + c) % 3 === 0;
    case 4: return (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0;
    case 5: return (r * c) % 2 + (r * c) % 3 === 0;
    case 6: return ((r * c) % 2 + (r * c) % 3) % 2 === 0;
    case 7: return ((r * c) % 3 + (r + c) % 2) % 2 === 0;
    default: throw new Error(`bad mask ${mask}`);
  }
}

// Read and validate the 15-bit format information; returns the mask index.
function readFormat(modules, size, label) {
  let vertical = 0;
  let horizontal = 0;
  for (let i = 0; i < 15; i++) {
    const vPos = i < 6 ? [i, 8] : i < 8 ? [i + 1, 8] : [size - 15 + i, 8];
    const hPos = i < 8 ? [8, size - 1 - i] : i === 8 ? [8, 7] : [8, 14 - i];
    if (modules[vPos[0]][vPos[1]]) vertical |= 1 << i;
    if (modules[hPos[0]][hPos[1]]) horizontal |= 1 << i;
  }
  eq(horizontal, vertical, `${label}: format copies agree`);
  const unmasked = vertical ^ 0x5412;
  eq(bchRemainder(unmasked, 0x537), 0, `${label}: format BCH check`);
  const data = unmasked >> 10;
  eq(data >> 3, 0b00, `${label}: ECC level indicator is M (00)`);
  const mask = data & 0b111;
  ok(mask >= 0 && mask <= 7, `${label}: mask in range`);
  ok(modules[size - 8][8] === true, `${label}: always-dark module set`);
  return mask;
}

function readVersionInfo(modules, size, version, label) {
  if (version < 7) return;
  let a = 0;
  let b = 0;
  for (let i = 0; i < 18; i++) {
    if (modules[Math.floor(i / 3)][(i % 3) + size - 11]) a |= 1 << i;
    if (modules[(i % 3) + size - 11][Math.floor(i / 3)]) b |= 1 << i;
  }
  eq(b, a, `${label}: version info copies agree`);
  eq(a >> 12, version, `${label}: version info value`);
  eq(bchRemainder(a, 0x1f25), 0, `${label}: version info BCH check`);
}

// Full decode: returns the payload bytes.
function decode(qr, label) {
  const { version, size, modules } = qr;
  eq(size, version * 4 + 17, `${label}: size matches version`);
  eq(modules.length, size, `${label}: row count`);
  for (const row of modules) {
    eq(row.length, size, `${label}: column count`);
    for (const m of row) ok(typeof m === 'boolean', `${label}: boolean modules`);
  }

  // Finder patterns + separators in all three corners.
  const finderAt = (top, left) => {
    for (let dr = 0; dr < 7; dr++) {
      for (let dc = 0; dc < 7; dc++) {
        const expected =
          dr === 0 || dr === 6 || dc === 0 || dc === 6 ||
          (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
        eq(modules[top + dr][left + dc], expected,
           `${label}: finder at ${top},${left} cell ${dr},${dc}`);
      }
    }
  };
  finderAt(0, 0);
  finderAt(0, size - 7);
  finderAt(size - 7, 0);
  for (let i = 0; i < 8; i++) {
    eq(modules[7][i], false, `${label}: top-left separator row`);
    eq(modules[i][7], false, `${label}: top-left separator col`);
    eq(modules[7][size - 1 - i], false, `${label}: top-right separator row`);
    eq(modules[size - 8][i], false, `${label}: bottom-left separator row`);
  }
  // Timing patterns between the finders.
  for (let i = 8; i < size - 8; i++) {
    eq(modules[6][i], i % 2 === 0, `${label}: horizontal timing ${i}`);
    eq(modules[i][6], i % 2 === 0, `${label}: vertical timing ${i}`);
  }

  const mask = readFormat(modules, size, label);
  readVersionInfo(modules, size, version, label);

  // Walk the data area in zigzag order, unmasking as we go.
  const fn = functionModules(version, size);
  const bits = [];
  let upward = true;
  for (let col = size - 1; col > 0; col -= 2) {
    if (col === 6) col--;
    for (let n = 0; n < size; n++) {
      const r = upward ? size - 1 - n : n;
      for (let k = 0; k < 2; k++) {
        const c = col - k;
        if (fn[r][c]) continue;
        let dark = modules[r][c];
        if (maskApplies(mask, r, c)) dark = !dark;
        bits.push(dark ? 1 : 0);
      }
    }
    upward = !upward;
  }

  const blocks = blocksFor(version);
  const totalCodewords = blocks.reduce((s, b) => s + b.total, 0);
  eq(bits.length, totalCodewords * 8 + REMAINDER_BITS[version - 1],
     `${label}: data module count`);
  // Remainder bits must be zero (before masking, which we already undid).
  for (let i = totalCodewords * 8; i < bits.length; i++) {
    eq(bits[i], 0, `${label}: remainder bit ${i} is zero`);
  }

  const codewords = [];
  for (let i = 0; i < totalCodewords; i++) {
    let byte = 0;
    for (let j = 0; j < 8; j++) byte = (byte << 1) | bits[i * 8 + j];
    codewords.push(byte);
  }

  // De-interleave into blocks and check Reed-Solomon syndromes are zero:
  // each block polynomial must vanish at alpha^0 .. alpha^(ecc-1).
  const blockData = blocks.map(() => []);
  const blockEcc = blocks.map(() => []);
  let idx = 0;
  const maxData = Math.max(...blocks.map((b) => b.data));
  const maxEcc = Math.max(...blocks.map((b) => b.total - b.data));
  for (let c = 0; c < maxData; c++) {
    blocks.forEach((b, r) => { if (c < b.data) blockData[r].push(codewords[idx++]); });
  }
  for (let c = 0; c < maxEcc; c++) {
    blocks.forEach((b, r) => {
      if (c < b.total - b.data) blockEcc[r].push(codewords[idx++]);
    });
  }
  eq(idx, totalCodewords, `${label}: de-interleave consumed all codewords`);
  blocks.forEach((b, r) => {
    const block = [...blockData[r], ...blockEcc[r]];
    for (let s = 0; s < b.total - b.data; s++) {
      eq(polyEval(block, s), 0, `${label}: RS syndrome block ${r} root ${s}`);
    }
  });

  // Parse the byte-mode bitstream out of the concatenated data codewords.
  const dataBytes = blockData.flat();
  const dataBits = [];
  for (const byte of dataBytes) {
    for (let j = 7; j >= 0; j--) dataBits.push((byte >> j) & 1);
  }
  let pos = 0;
  const take = (n) => {
    let v = 0;
    for (let i = 0; i < n; i++) v = (v << 1) | dataBits[pos++];
    return v;
  };
  eq(take(4), 0b0100, `${label}: byte mode indicator`);
  const length = take(version < 10 ? 8 : 16);
  const payload = [];
  for (let i = 0; i < length; i++) payload.push(take(8));
  // Terminator + byte alignment + EC/11 pad bytes fill the rest.
  const terminator = Math.min(4, dataBits.length - pos);
  for (let i = 0; i < terminator; i++) eq(take(1), 0, `${label}: terminator`);
  while (pos % 8 !== 0) eq(take(1), 0, `${label}: alignment pad bit`);
  let padIndex = 0;
  while (pos < dataBits.length) {
    eq(take(8), padIndex % 2 === 0 ? 0xec : 0x11, `${label}: pad byte`);
    padIndex++;
  }
  return payload;
}

function roundtrip(text, expectedVersion) {
  const label = JSON.stringify(text.length > 40 ? `${text.slice(0, 37)}...` : text);
  const qr = OxideQR.encode(text);
  ok(qr !== null, `${label}: encodes`);
  if (expectedVersion !== undefined) {
    eq(qr.version, expectedVersion, `${label}: version`);
  }
  const payload = decode(qr, label);
  eq(payload, [...Buffer.from(text, 'utf8')], `${label}: payload roundtrip`);
  return qr;
}

// ---- API surface ----------------------------------------------------------
eq(OxideQR.MAX_BYTES, 213, 'MAX_BYTES is 213');
eq(typeof OxideQR.encode, 'function', 'encode is a function');

// ---- Roundtrips: URLs, text, unicode --------------------------------------
roundtrip('https://example.com/', 2); // 20 bytes
roundtrip('https://oxide.example/pair?code=0123456789abcdef', 4); // 48 bytes
roundtrip('oxide://pair/eyJ2IjoxLCJkZXZpY2UiOiJkZXNrdG9wIiwia2V5IjoiYWJjZGVmIn0');
roundtrip('HELLO WORLD', 1);
roundtrip('', 1);
roundtrip('a', 1);
roundtrip('https://en.wikipedia.org/wiki/QR_code#Encoding', 4); // 46 bytes

// Unicode: accented Latin, CJK, emoji (surrogate pair), mixed RTL text.
roundtrip('https://example.com/café?menu=crème-brûlée');
roundtrip('氧化物浏览器配对代码');
roundtrip('Oxide 🔥🦊 pair');
roundtrip('مرحبا بالعالم https://example.com');
roundtrip('é'); // combining accent: 3 UTF-8 bytes
// Lone surrogate must become U+FFFD, like TextEncoder/Dart utf8.
{
  const qr = OxideQR.encode('\ud800x');
  ok(qr !== null, 'lone surrogate encodes');
  eq(decode(qr, 'lone surrogate'), [...Buffer.from('\ud800x', 'utf8')],
     'lone surrogate payload is U+FFFD + x');
}

// ---- Version boundaries -----------------------------------------------------
// Byte capacities at ECC M: v1=14, v2=26, v3=42, v4=62, v5=84, v6=106,
// v7=122, v8=152, v9=180, v10=213.
const capacities = [14, 26, 42, 62, 84, 106, 122, 152, 180, 213];
capacities.forEach((cap, i) => {
  roundtrip('x'.repeat(cap), i + 1);
  if (i < 9) roundtrip('x'.repeat(cap + 1), i + 2);
});

// Long URL-style payload, 200 bytes -> version 10.
{
  const longUrl = `https://oxide.example/pair/${'a1b2c3d4'.repeat(21)}?v=10`;
  eq(Buffer.byteLength(longUrl), 200, 'long URL is 200 bytes');
  roundtrip(longUrl, 10);
}

// ---- Too long / invalid input -> null ---------------------------------------
eq(OxideQR.encode('x'.repeat(214)), null, '214 bytes returns null');
eq(OxideQR.encode('x'.repeat(1000)), null, '1000 bytes returns null');
// 72 CJK chars = 216 UTF-8 bytes > 213, even though only 72 characters.
eq(OxideQR.encode('氧'.repeat(72)), null, '216 UTF-8 bytes returns null');
roundtrip('氧'.repeat(71), 10); // 213 bytes exactly
eq(OxideQR.encode(null), null, 'null input returns null');
eq(OxideQR.encode(undefined), null, 'undefined input returns null');
eq(OxideQR.encode(42), null, 'number input returns null');
eq(OxideQR.encode({}), null, 'object input returns null');

// Determinism: same input, same matrix.
{
  const a = OxideQR.encode('https://example.com/deterministic');
  const b = OxideQR.encode('https://example.com/deterministic');
  eq(a, b, 'encoding is deterministic');
}

console.log(`test-qr: all ${checks} checks passed`);
