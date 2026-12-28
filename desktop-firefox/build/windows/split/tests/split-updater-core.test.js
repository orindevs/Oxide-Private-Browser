// Node tests for the pure core shipped in oxide-native.js (split ratio
// + updater release/manifest logic). The file exports OxideCore before
// its Services check, so this loads the exact shipped code offline.
// Run: node build/windows/split/tests/split-updater-core.test.js
"use strict";
const assert = require("assert");
const path = require("path");
globalThis.Services = undefined;
require(path.join(__dirname, "..", "..", "..", "autoconfig", "oxide-native.js"));
const C = globalThis.OxideCore;
assert(C, "OxideCore exported");

// Split ratio clamping (divider drag + restore).
assert.strictEqual(C.clampRatio(0.5), 0.5);
assert.strictEqual(C.clampRatio(0.05), 0.2);
assert.strictEqual(C.clampRatio(0.95), 0.8);
assert.strictEqual(C.clampRatio(NaN), 0.5);
assert.strictEqual(C.clampRatio("junk"), 0.5);

// Versions + desktop tags.
assert.strictEqual(C.compareVersion("0.2.0", "0.1.9"), 1);
assert.strictEqual(C.compareVersion("0.2.0", "0.2.0"), 0);
assert.strictEqual(C.compareVersion("0.1.0", "0.2.0"), -1);
assert.strictEqual(C.compareVersion("junk", "0.2.0"), null);
assert.strictEqual(C.desktopTagVersion("desktop-v1.2.3"), "1.2.3");
assert.strictEqual(C.desktopTagVersion("v1.2.3"), null); // Android tag
assert.strictEqual(C.desktopTagVersion("desktop-v1.2"), null);

// Release picking: newest desktop-v* only, no drafts/prereleases,
// nothing when already current (no-update case).
const rel = (tag, extra) => Object.assign(
  { tag_name: tag, draft: false, prerelease: false, assets: [] }, extra);
assert.strictEqual(C.pickRelease([rel("desktop-v0.1.0")], "0.1.0"), null);
assert.strictEqual(C.pickRelease([rel("v9.9.9")], "0.1.0"), null);
assert.strictEqual(
  C.pickRelease([rel("desktop-v0.3.0", { prerelease: true }),
                 rel("desktop-v0.2.0")], "0.1.0").version, "0.2.0");
assert.strictEqual(
  C.pickRelease([rel("desktop-v0.2.0"), rel("desktop-v0.10.0")],
                "0.1.0").version, "0.10.0");

// Manifest validation mirrors the Python verifier.
const repo = "orindevs/Oxide-Private-Browser";
const good = {
  product: "oxide-desktop", channel: "stable", version: "0.2.0",
  assets: [{ platform: "windows-x64",
             url: "https://github.com/" + repo +
               "/releases/download/desktop-v0.2.0/oxide-desktop-0.2.0-win64.exe",
             sha256: "a".repeat(64), size: 123 }],
};
const expect = { channel: "stable", version: "0.2.0", tag: "desktop-v0.2.0",
                 repo, currentVersion: "0.1.0" };
assert.strictEqual(C.validateManifest(good, expect).ok, true);
const clone = (patch) => Object.assign(JSON.parse(JSON.stringify(good)), patch);
assert.strictEqual(C.validateManifest(clone({ channel: "beta" }), expect).ok, false);
assert.strictEqual(C.validateManifest(clone({ version: "0.3.0" }), expect).ok, false);
assert.strictEqual(C.validateManifest(good,
  Object.assign({}, expect, { currentVersion: "0.2.0" })).ok, false);
const evil = clone({}); evil.assets[0].url = "https://evil.example/oxide.exe";
assert.strictEqual(C.validateManifest(evil, expect).ok, false);
const noSha = clone({}); noSha.assets[0].sha256 = "";
assert.strictEqual(C.validateManifest(noSha, expect).ok, false);

// Daily throttle.
const day = 24 * 60 * 60 * 1000;
assert.strictEqual(C.throttleDue(0, 1000, day), true);
assert.strictEqual(C.throttleDue(1000, 1000 + day - 1, day), false);
assert.strictEqual(C.throttleDue(1000, 1000 + day, day), true);

console.log("split-updater-core: all assertions passed");
