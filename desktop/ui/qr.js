'use strict';
/*
 * OxideQR - dependency-free QR Code encoder for Oxide Desktop.
 *
 * Scope (deliberately narrow, everything the share/pairing UI needs):
 *   - Byte mode only, input encoded as UTF-8.
 *   - Error-correction level M.
 *   - Versions 1-10, smallest fitting version auto-selected.
 *     Version 10-M holds 213 bytes (216 data codewords, 4+16-bit header),
 *     so inputs longer than 213 UTF-8 bytes return null.
 *   - Mask pattern chosen by penalty scoring (the four classic rules:
 *     same-colour neighbours, 2x2 blocks, finder-like 1:1:3:1:1 runs,
 *     and dark-module proportion), lowest penalty wins, ties keep the
 *     lowest mask index. Penalty is scored with the format/version
 *     information areas blanked, matching the reference encoder this was
 *     verified against (Dart `qr` package), so matrices match it exactly.
 *
 * API:
 *   window.OxideQR.encode(text)
 *     -> { version, size, modules }  modules[row][col] === true means dark.
 *        size === version * 4 + 17. No quiet zone is included; the caller
 *        must render a 4-module light border around the symbol.
 *     -> null  if text is not a string or exceeds MAX_BYTES UTF-8 bytes.
 *   window.OxideQR.MAX_BYTES === 213
 *
 * In Node the same object is exposed via module.exports (used by
 * scripts/test-qr.mjs).
 */
(function (global) {
  var MAX_BYTES = 213;

  // Error-correction block table for level M, versions 1-10.
  // Each entry is a list of [blockCount, totalCodewords, dataCodewords]
  // groups (group 1 blocks first, then group 2), per ISO/IEC 18004.
  var BLOCK_TABLE_M = [
    [[1, 26, 16]],                    // v1:  16 data cw
    [[1, 44, 28]],                    // v2:  28
    [[1, 70, 44]],                    // v3:  44
    [[2, 50, 32]],                    // v4:  64
    [[2, 67, 43]],                    // v5:  86
    [[4, 43, 27]],                    // v6: 108
    [[4, 49, 31]],                    // v7: 124
    [[2, 60, 38], [2, 61, 39]],       // v8: 154
    [[3, 58, 36], [2, 59, 37]],       // v9: 182
    [[4, 69, 43], [1, 70, 44]]        // v10: 216
  ];

  // Alignment-pattern centre coordinates per version (1-10).
  var ALIGNMENT_CENTERS = [
    [],
    [6, 18],
    [6, 22],
    [6, 26],
    [6, 30],
    [6, 34],
    [6, 22, 38],
    [6, 24, 42],
    [6, 26, 46],
    [6, 28, 50],
    [6, 30, 54]
  ];

  // ---- UTF-8 -------------------------------------------------------------
  // Manual encoder so behaviour is identical in the browser and Node and
  // does not depend on TextEncoder. Lone surrogates become U+FFFD, exactly
  // like TextEncoder / Dart's utf8 encoder.
  function utf8Bytes(text) {
    var bytes = [];
    for (var i = 0; i < text.length; i++) {
      var cp = text.charCodeAt(i);
      if (cp >= 0xd800 && cp <= 0xdbff) {
        var next = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
        if (next >= 0xdc00 && next <= 0xdfff) {
          cp = 0x10000 + ((cp - 0xd800) << 10) + (next - 0xdc00);
          i++;
        } else {
          cp = 0xfffd;
        }
      } else if (cp >= 0xdc00 && cp <= 0xdfff) {
        cp = 0xfffd;
      }
      if (cp < 0x80) {
        bytes.push(cp);
      } else if (cp < 0x800) {
        bytes.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
      } else if (cp < 0x10000) {
        bytes.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f),
                   0x80 | (cp & 0x3f));
      } else {
        bytes.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
                   0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      }
    }
    return bytes;
  }

  // ---- GF(256) arithmetic, primitive polynomial x^8+x^4+x^3+x^2+1 -------
  var GF_EXP = new Array(512);
  var GF_LOG = new Array(256);
  (function initGf() {
    var x = 1;
    for (var i = 0; i < 255; i++) {
      GF_EXP[i] = x;
      GF_LOG[x] = i;
      x <<= 1;
      if (x & 0x100) x ^= 0x11d;
    }
    for (var j = 255; j < 512; j++) GF_EXP[j] = GF_EXP[j - 255];
  })();

  function gfMul(a, b) {
    return a === 0 || b === 0 ? 0 : GF_EXP[GF_LOG[a] + GF_LOG[b]];
  }

  // Reed-Solomon generator polynomial of the given degree:
  // product over i=0..degree-1 of (x - alpha^i), coefficients highest first.
  function rsGenerator(degree) {
    var poly = [1];
    for (var i = 0; i < degree; i++) {
      var next = new Array(poly.length + 1).fill(0);
      for (var j = 0; j < poly.length; j++) {
        next[j] ^= gfMul(poly[j], GF_EXP[i]); // poly[j] * alpha^i
        next[j + 1] ^= poly[j];               // poly[j] * x
      }
      poly = next;
    }
    return poly; // length degree+1, constant term first internally
  }

  // Error-correction codewords for one data block: remainder of
  // data * x^degree divided by the generator polynomial.
  function rsErrorCorrection(data, degree) {
    var gen = rsGenerator(degree); // gen[degree] is the x^degree coefficient (1)
    var rem = new Array(degree).fill(0);
    for (var i = 0; i < data.length; i++) {
      var factor = data[i] ^ rem[degree - 1];
      // Shift the remainder register up by one coefficient.
      for (var j = degree - 1; j > 0; j--) rem[j] = rem[j - 1];
      rem[0] = 0;
      if (factor !== 0) {
        for (var k = 0; k < degree; k++) {
          rem[k] ^= gfMul(gen[k], factor);
        }
      }
    }
    // rem[degree-1] is the highest-degree coefficient; codewords go out
    // highest first.
    return rem.reverse();
  }

  // ---- Bitstream -> interleaved codewords --------------------------------
  function blocksFor(version) {
    var blocks = [];
    BLOCK_TABLE_M[version - 1].forEach(function (group) {
      for (var i = 0; i < group[0]; i++) {
        blocks.push({ total: group[1], data: group[2] });
      }
    });
    return blocks;
  }

  function dataCapacityBits(version) {
    return blocksFor(version).reduce(function (sum, b) {
      return sum + b.data;
    }, 0) * 8;
  }

  // Character-count field width for byte mode: 8 bits (v1-9), 16 bits (v10).
  function countBits(version) {
    return version < 10 ? 8 : 16;
  }

  function chooseVersion(byteLength) {
    for (var v = 1; v <= 10; v++) {
      if (4 + countBits(v) + byteLength * 8 <= dataCapacityBits(v)) return v;
    }
    return 0;
  }

  function buildCodewords(bytes, version) {
    var bits = [];
    function push(value, length) {
      for (var i = length - 1; i >= 0; i--) bits.push((value >> i) & 1);
    }
    push(0x4, 4);                          // byte mode indicator 0100
    push(bytes.length, countBits(version));
    bytes.forEach(function (b) { push(b, 8); });

    var capacity = dataCapacityBits(version);
    // Terminator: up to 4 zero bits, then pad to a byte boundary.
    var terminator = Math.min(4, capacity - bits.length);
    for (var i = 0; i < terminator; i++) bits.push(0);
    while (bits.length % 8 !== 0) bits.push(0);
    // Pad bytes 0xEC, 0x11 alternating.
    var padBytes = [0xec, 0x11];
    for (var p = 0; bits.length < capacity; p++) push(padBytes[p % 2], 8);

    var dataCodewords = [];
    for (var k = 0; k < bits.length; k += 8) {
      var byte = 0;
      for (var j = 0; j < 8; j++) byte = (byte << 1) | bits[k + j];
      dataCodewords.push(byte);
    }

    // Split into blocks, compute ECC per block, interleave data then ECC.
    var blocks = blocksFor(version);
    var offset = 0;
    var blockData = blocks.map(function (b) {
      var slice = dataCodewords.slice(offset, offset + b.data);
      offset += b.data;
      return slice;
    });
    var blockEcc = blocks.map(function (b, idx) {
      return rsErrorCorrection(blockData[idx], b.total - b.data);
    });

    var result = [];
    var maxData = Math.max.apply(null, blocks.map(function (b) { return b.data; }));
    var maxEcc = Math.max.apply(null, blocks.map(function (b) { return b.total - b.data; }));
    var r, c;
    for (c = 0; c < maxData; c++) {
      for (r = 0; r < blocks.length; r++) {
        if (c < blockData[r].length) result.push(blockData[r][c]);
      }
    }
    for (c = 0; c < maxEcc; c++) {
      for (r = 0; r < blocks.length; r++) {
        if (c < blockEcc[r].length) result.push(blockEcc[r][c]);
      }
    }
    return result;
  }

  // ---- BCH format / version information ----------------------------------
  function bchRemainder(value, generator) {
    var d = value;
    var genBits = 0;
    for (var g = generator; g !== 0; g >>= 1) genBits++;
    for (;;) {
      var dBits = 0;
      for (var t = d; t !== 0; t >>= 1) dBits++;
      if (dBits < genBits) return d;
      d ^= generator << (dBits - genBits);
    }
  }

  // 15-bit format information: 5 data bits (ECC level M = 00, then the
  // 3 mask bits), 10 BCH bits (generator 0x537), masked with 0x5412.
  function formatBits(mask) {
    var data = mask; // (0b00 << 3) | mask
    return ((data << 10) | bchRemainder(data << 10, 0x537)) ^ 0x5412;
  }

  // 18-bit version information for versions >= 7 (generator 0x1f25).
  function versionBits(version) {
    return (version << 12) | bchRemainder(version << 12, 0x1f25);
  }

  // ---- Matrix construction ------------------------------------------------
  function maskApplies(mask, row, col) {
    switch (mask) {
      case 0: return (row + col) % 2 === 0;
      case 1: return row % 2 === 0;
      case 2: return col % 3 === 0;
      case 3: return (row + col) % 3 === 0;
      case 4: return (Math.floor(row / 2) + Math.floor(col / 3)) % 2 === 0;
      case 5: return (row * col) % 2 + (row * col) % 3 === 0;
      case 6: return ((row * col) % 2 + (row * col) % 3) % 2 === 0;
      case 7: return ((row * col) % 3 + (row + col) % 2) % 2 === 0;
      default: return false;
    }
  }

  // Builds the module matrix. When `blankInfo` is true the format/version
  // information (and the always-dark module) are left light; that variant
  // is only used for mask penalty scoring.
  function buildMatrix(version, codewords, mask, blankInfo) {
    var size = version * 4 + 17;
    var modules = [];
    var r, c;
    for (r = 0; r < size; r++) modules.push(new Array(size).fill(null));

    function finder(top, left) {
      for (var dr = -1; dr <= 7; dr++) {
        for (var dc = -1; dc <= 7; dc++) {
          var row = top + dr;
          var col = left + dc;
          if (row < 0 || row >= size || col < 0 || col >= size) continue;
          modules[row][col] =
            (dr >= 0 && dr <= 6 && (dc === 0 || dc === 6)) ||
            (dc >= 0 && dc <= 6 && (dr === 0 || dr === 6)) ||
            (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
        }
      }
    }
    finder(0, 0);
    finder(0, size - 7);
    finder(size - 7, 0);

    // Alignment patterns (skipping the three finder corners).
    var centers = ALIGNMENT_CENTERS[version - 1];
    centers.forEach(function (row) {
      centers.forEach(function (col) {
        if (modules[row][col] !== null) return;
        for (var dr = -2; dr <= 2; dr++) {
          for (var dc = -2; dc <= 2; dc++) {
            modules[row + dr][col + dc] =
              Math.max(Math.abs(dr), Math.abs(dc)) !== 1;
          }
        }
      });
    });

    // Timing patterns.
    for (var i = 8; i < size - 8; i++) {
      if (modules[i][6] === null) modules[i][6] = i % 2 === 0;
      if (modules[6][i] === null) modules[6][i] = i % 2 === 0;
    }

    // Format information (both copies) + always-dark module.
    var fmt = blankInfo ? 0 : formatBits(mask);
    var bit;
    for (i = 0; i < 15; i++) {
      bit = ((fmt >> i) & 1) === 1;
      // Vertical copy, column 8.
      if (i < 6) modules[i][8] = bit;
      else if (i < 8) modules[i + 1][8] = bit;
      else modules[size - 15 + i][8] = bit;
      // Horizontal copy, row 8.
      if (i < 8) modules[8][size - 1 - i] = bit;
      else if (i === 8) modules[8][7] = bit;
      else modules[8][14 - i] = bit;
    }
    modules[size - 8][8] = !blankInfo;

    // Version information (versions >= 7), both copies.
    if (version >= 7) {
      var ver = blankInfo ? 0 : versionBits(version);
      for (i = 0; i < 18; i++) {
        bit = ((ver >> i) & 1) === 1;
        modules[Math.floor(i / 3)][(i % 3) + size - 11] = bit;
        modules[(i % 3) + size - 11][Math.floor(i / 3)] = bit;
      }
    }

    // Data placement: two-column zigzag from the bottom-right, skipping
    // column 6. Modules past the last codeword are remainder bits (0,
    // still masked).
    var byteIndex = 0;
    var bitIndex = 7;
    var upward = true;
    for (c = size - 1; c > 0; c -= 2) {
      if (c === 6) c--;
      for (var n = 0; n < size; n++) {
        r = upward ? size - 1 - n : n;
        for (var k = 0; k < 2; k++) {
          var col = c - k;
          if (modules[r][col] !== null) continue;
          var dark = byteIndex < codewords.length &&
            ((codewords[byteIndex] >> bitIndex) & 1) === 1;
          if (maskApplies(mask, r, col)) dark = !dark;
          modules[r][col] = dark;
          bitIndex--;
          if (bitIndex < 0) {
            byteIndex++;
            bitIndex = 7;
          }
        }
      }
      upward = !upward;
    }
    return modules;
  }

  // ---- Mask penalty scoring ----------------------------------------------
  function penalty(modules) {
    var size = modules.length;
    var score = 0;
    var r, c, dr, dc;

    // Rule 1: modules with many same-colour neighbours.
    for (r = 0; r < size; r++) {
      for (c = 0; c < size; c++) {
        var same = 0;
        for (dr = -1; dr <= 1; dr++) {
          for (dc = -1; dc <= 1; dc++) {
            if (dr === 0 && dc === 0) continue;
            var nr = r + dr;
            var nc = c + dc;
            if (nr < 0 || nr >= size || nc < 0 || nc >= size) continue;
            if (modules[nr][nc] === modules[r][c]) same++;
          }
        }
        if (same > 5) score += 3 + (same - 5);
      }
    }

    // Rule 2: 2x2 blocks of one colour.
    for (r = 0; r < size - 1; r++) {
      for (c = 0; c < size - 1; c++) {
        if (modules[r][c] === modules[r][c + 1] &&
            modules[r][c] === modules[r + 1][c] &&
            modules[r][c] === modules[r + 1][c + 1]) {
          score += 3;
        }
      }
    }

    // Rule 3: finder-like 1:1:3:1:1 pattern (dark light dark*3 light dark)
    // in any row or column.
    var pattern = [true, false, true, true, true, false, true];
    function matchesAt(get) {
      for (var i = 0; i < 7; i++) if (get(i) !== pattern[i]) return false;
      return true;
    }
    for (r = 0; r < size; r++) {
      for (c = 0; c <= size - 7; c++) {
        if (matchesAt(function (i) { return modules[r][c + i]; })) score += 40;
      }
    }
    for (c = 0; c < size; c++) {
      for (r = 0; r <= size - 7; r++) {
        if (matchesAt(function (i) { return modules[r + i][c]; })) score += 40;
      }
    }

    // Rule 4: deviation of the dark-module proportion from 50%.
    var darkCount = 0;
    for (r = 0; r < size; r++) {
      for (c = 0; c < size; c++) if (modules[r][c]) darkCount++;
    }
    var ratio = Math.abs((100 * darkCount) / (size * size) - 50) / 5;
    score += ratio * 10;

    return score;
  }

  // ---- Public API ----------------------------------------------------------
  function encode(text) {
    if (typeof text !== 'string') return null;
    var bytes = utf8Bytes(text);
    if (bytes.length > MAX_BYTES) return null;
    var version = chooseVersion(bytes.length);
    if (version === 0) return null; // unreachable given MAX_BYTES, kept safe
    var codewords = buildCodewords(bytes, version);

    var bestMask = 0;
    var bestPenalty = Infinity;
    for (var mask = 0; mask < 8; mask++) {
      var score = penalty(buildMatrix(version, codewords, mask, true));
      if (score < bestPenalty) {
        bestPenalty = score;
        bestMask = mask;
      }
    }
    var modules = buildMatrix(version, codewords, bestMask, false);
    return { version: version, size: modules.length, modules: modules };
  }

  var OxideQR = { encode: encode, MAX_BYTES: MAX_BYTES };

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = OxideQR;
  }
  if (global) {
    global.OxideQR = OxideQR;
  }
})(typeof window !== 'undefined' ? window : null);
