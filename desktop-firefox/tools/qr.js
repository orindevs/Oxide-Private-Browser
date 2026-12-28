"use strict";
/* Minimal local QR encoder (byte mode, ECC level M, versions 1-6).
   Written for Oxide so Share never sends a link to a QR service.
   Returns null when the text is too long for version 6-M (106 bytes). */
const OxideQR = (() => {
  // [totalCodewords, ecPerBlock, numBlocks, alignmentCenters, remainderBits]
  const SPEC = {
    1: [26, 10, 1, [], 0], 2: [44, 16, 1, [6, 18], 7],
    3: [70, 26, 1, [6, 22], 7], 4: [100, 18, 2, [6, 26], 7],
    5: [134, 24, 2, [6, 30], 7], 6: [172, 16, 4, [6, 34], 7],
  };
  const EXP = new Array(512), LOG = new Array(256);
  for (let i = 0, x = 1; i < 255; i++) { EXP[i] = x; LOG[x] = i; x <<= 1; if (x & 0x100) x ^= 0x11d; }
  for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
  const mul = (a, b) => (a && b) ? EXP[LOG[a] + LOG[b]] : 0;

  function rsDivisor(deg) {
    const r = new Array(deg).fill(0); r[deg - 1] = 1;
    let root = 1;
    for (let i = 0; i < deg; i++) {
      for (let j = 0; j < r.length; j++) {
        r[j] = mul(r[j], root);
        if (j + 1 < r.length) r[j] ^= r[j + 1];
      }
      root = mul(root, 0x02);
    }
    return r;
  }
  function rsRemainder(data, div) {
    const r = new Array(div.length).fill(0);
    for (const b of data) {
      const factor = b ^ r.shift(); r.push(0);
      div.forEach((c, i) => { r[i] ^= mul(c, factor); });
    }
    return r;
  }

  function dataCodewords(bytes, version) {
    const [total, ec, blocks] = SPEC[version];
    const dataLen = total - ec * blocks;
    const bits = [];
    const push = (val, len) => { for (let i = len - 1; i >= 0; i--) bits.push((val >>> i) & 1); };
    push(0b0100, 4); push(bytes.length, 8);
    bytes.forEach(b => push(b, 8));
    const cap = dataLen * 8;
    push(0, Math.min(4, cap - bits.length));
    while (bits.length % 8) bits.push(0);
    for (let pad = 0xec; bits.length < cap; pad ^= 0xec ^ 0x11) push(pad, 8);
    const out = [];
    for (let i = 0; i < bits.length; i += 8)
      out.push(bits.slice(i, i + 8).reduce((a, b) => (a << 1) | b, 0));
    return out;
  }

  function interleave(data, version) {
    const [total, ecLen, blocks] = SPEC[version];
    const shortLen = Math.floor(total / blocks);
    const longBlocks = total % blocks;
    const div = rsDivisor(ecLen);
    const blk = []; let k = 0;
    for (let i = 0; i < blocks; i++) {
      const dLen = shortLen - ecLen + (i >= blocks - longBlocks ? 1 : 0);
      const d = data.slice(k, k + dLen); k += dLen;
      blk.push({ d, e: rsRemainder(d, div) });
    }
    const out = [];
    const maxD = Math.max(...blk.map(b => b.d.length));
    for (let i = 0; i < maxD; i++) blk.forEach(b => { if (i < b.d.length) out.push(b.d[i]); });
    for (let i = 0; i < ecLen; i++) blk.forEach(b => out.push(b.e[i]));
    return out;
  }

  function buildMatrix(version) {
    const size = version * 4 + 17;
    const m = Array.from({ length: size }, () => new Array(size).fill(null));
    const set = (x, y, v) => { if (x >= 0 && x < size && y >= 0 && y < size) m[y][x] = v; };
    for (let i = 0; i < size; i++) { // timing
      if (m[6][i] === null) m[6][i] = i % 2 === 0;
      if (m[i][6] === null) m[i][6] = i % 2 === 0;
    }
    const finder = (cx, cy) => {
      for (let dy = -4; dy <= 4; dy++) for (let dx = -4; dx <= 4; dx++) {
        const d = Math.max(Math.abs(dx), Math.abs(dy));
        set(cx + dx, cy + dy, d !== 2 && d !== 4);
      }
    };
    finder(3, 3); finder(size - 4, 3); finder(3, size - 4);
    const centers = SPEC[version][3];
    for (const cy of centers) for (const cx of centers) {
      if ((cx === 6 && cy === 6) || (cx === 6 && cy === size - 7) || (cx === size - 7 && cy === 6)) continue;
      for (let dy = -2; dy <= 2; dy++) for (let dx = -2; dx <= 2; dx++)
        set(cx + dx, cy + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
    }
    for (let i = 0; i < 9; i++) { // reserve format info
      if (m[8][i] === null) m[8][i] = false;
      if (m[i][8] === null) m[i][8] = false;
    }
    for (let i = 0; i < 8; i++) {
      if (m[8][size - 1 - i] === null) m[8][size - 1 - i] = false;
      if (m[size - 1 - i][8] === null) m[size - 1 - i][8] = false;
    }
    m[size - 8][8] = true; // dark module
    return m;
  }

  function placeData(m, codewords, version, mask) {
    const size = m.length;
    const bits = [];
    codewords.forEach(c => { for (let i = 7; i >= 0; i--) bits.push((c >>> i) & 1); });
    for (let i = 0; i < SPEC[version][4]; i++) bits.push(0);
    const maskBit = (x, y) => [
      (x + y) % 2 === 0, y % 2 === 0, x % 3 === 0, (x + y) % 3 === 0,
      (Math.floor(y / 2) + Math.floor(x / 3)) % 2 === 0,
      (x * y) % 2 + (x * y) % 3 === 0,
      ((x * y) % 2 + (x * y) % 3) % 2 === 0,
      ((x + y) % 2 + (x * y) % 3) % 2 === 0,
    ][mask];
    let i = 0;
    for (let right = size - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      for (let vert = 0; vert < size; vert++) {
        for (let j = 0; j < 2; j++) {
          const x = right - j;
          const upward = ((right + 1) & 2) === 0;
          const y = upward ? size - 1 - vert : vert;
          if (m[y][x] === null && i < bits.length)
            m[y][x] = (bits[i++] === 1) !== maskBit(x, y);
        }
      }
    }
    return m;
  }

  function drawFormat(m, mask) {
    const size = m.length;
    const data = (0b00 << 3) | mask; // ECC level M = 00
    let rem = data;
    for (let i = 0; i < 10; i++) rem = (rem << 1) ^ (((rem >>> 9) & 1) * 0x537);
    const bits = ((data << 10) | rem) ^ 0x5412;
    const bit = i => ((bits >>> i) & 1) === 1;
    for (let i = 0; i <= 5; i++) m[i][8] = bit(i);
    m[7][8] = bit(6); m[8][8] = bit(7); m[8][7] = bit(8);
    for (let i = 9; i < 15; i++) m[8][14 - i] = bit(i);
    for (let i = 0; i < 8; i++) m[8][size - 1 - i] = bit(i);
    for (let i = 8; i < 15; i++) m[size - 15 + i][8] = bit(i);
    m[size - 8][8] = true;
    return m;
  }

  function penalty(m) {
    const size = m.length; let score = 0;
    const lines = [];
    for (let y = 0; y < size; y++) lines.push(m[y]);
    for (let x = 0; x < size; x++) lines.push(m.map(r => r[x]));
    for (const line of lines) { // runs + finder-like patterns
      let run = 1;
      for (let i = 1; i <= size; i++) {
        if (i < size && line[i] === line[i - 1]) run++;
        else { if (run >= 5) score += 3 + (run - 5); run = 1; }
      }
      const s = line.map(v => v ? "1" : "0").join("");
      for (let i = 0; i + 11 <= size; i++) {
        const w = s.slice(i, i + 11);
        if (w === "10111010000" || w === "00001011101") score += 40;
      }
    }
    for (let y = 0; y < size - 1; y++) for (let x = 0; x < size - 1; x++)
      if (m[y][x] === m[y][x + 1] && m[y][x] === m[y + 1][x] && m[y][x] === m[y + 1][x + 1]) score += 3;
    const dark = m.flat().filter(Boolean).length;
    const ratio = dark * 100 / (size * size);
    score += Math.floor(Math.abs(ratio - 50) / 5) * 10;
    return score;
  }

  function encode(text) {
    const bytes = [...new TextEncoder().encode(text)];
    let version = 0;
    for (let v = 1; v <= 6; v++) {
      const [total, ec, blocks] = SPEC[v];
      if (bytes.length <= total - ec * blocks - 2) { version = v; break; }
    }
    if (!version) return null;
    const codewords = interleave(dataCodewords(bytes, version), version);
    let best = null, bestScore = Infinity;
    for (let mask = 0; mask < 8; mask++) {
      const m = drawFormat(placeData(buildMatrix(version), codewords, version, mask), mask);
      const s = penalty(m);
      if (s < bestScore) { bestScore = s; best = m; }
    }
    return best;
  }

  function toSvg(text) {
    const m = encode(text);
    if (!m) return null;
    const n = m.length;
    let d = "";
    m.forEach((row, y) => row.forEach((v, x) => { if (v) d += `M${x} ${y}h1v1h-1z`; }));
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="-2 -2 ${n + 4} ${n + 4}" role="img" aria-label="QR code for this link"><rect x="-2" y="-2" width="${n + 4}" height="${n + 4}" fill="#fff"/><path d="${d}" fill="#121214"/></svg>`;
  }
  return { encode, toSvg };
})();
if (typeof module !== "undefined") module.exports = OxideQR;
