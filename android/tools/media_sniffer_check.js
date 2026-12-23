// Checks the Oxide Media Sniffer background script without a browser.
// Run: node tools/media_sniffer_check.js   Exit 0 when every check passes.
"use strict";

const assert = require("assert");
const path = require("path");

const sniffer = require(path.join(
  __dirname, "..", "android/app/src/main/assets/oxide_media_sniffer/background.js"
));
const { classify, excluded, sniffMessage, navigateMessage, redirectMessage, contentLengthOf, scanMessages } = sniffer;

let passed = 0;
function check(name, fn) {
  fn();
  passed++;
  console.log("ok - " + name);
}

check("direct media by extension, query ignored", () => {
  assert.deepStrictEqual(classify("https://cdn.test/v/movie.MP4?token=1"), { kind: "video", format: "mp4" });
  assert.deepStrictEqual(classify("https://cdn.test/v/clip.webm"), { kind: "video", format: "webm" });
  assert.deepStrictEqual(classify("https://cdn.test/a/song.mp3"), { kind: "audio", format: "mp3" });
  assert.deepStrictEqual(classify("https://cdn.test/a/song.m4a"), { kind: "audio", format: "m4a" });
  assert.deepStrictEqual(classify("https://cdn.test/a/song.ogg"), { kind: "audio", format: "ogg" });
});

check("manifests and segments are flagged as streams, never downloads", () => {
  assert.deepStrictEqual(classify("https://cdn.test/live/index.m3u8"), { kind: "stream", format: "hls" });
  assert.deepStrictEqual(classify("https://cdn.test/live/manifest.mpd"), { kind: "stream", format: "dash" });
  assert.deepStrictEqual(classify("https://cdn.test/live/seg-42.ts"), { kind: "stream", format: "segment" });
  assert.deepStrictEqual(classify("https://cdn.test/live/chunk.m4s"), { kind: "stream", format: "segment" });
  assert.deepStrictEqual(classify("https://cdn.test/live/chunk.cmfv"), { kind: "stream", format: "segment" });
  assert.strictEqual(classify("https://cdn.test/page.html"), null);
});

check("wider direct formats and content types", () => {
  assert.deepStrictEqual(classify("https://cdn.test/v.mov"), { kind: "video", format: "mov" });
  assert.deepStrictEqual(classify("https://cdn.test/v.m4v"), { kind: "video", format: "m4v" });
  assert.deepStrictEqual(classify("https://cdn.test/a.opus"), { kind: "audio", format: "opus" });
  assert.deepStrictEqual(classify("https://cdn.test/a.flac"), { kind: "audio", format: "flac" });
  assert.deepStrictEqual(classify("https://cdn.test/play", "video/quicktime"), { kind: "video", format: "mov" });
  assert.deepStrictEqual(classify("https://cdn.test/play", "audio/x-wav"), { kind: "audio", format: "wav" });
  assert.deepStrictEqual(classify("https://cdn.test/play", "video/mp2t"), { kind: "stream", format: "segment" });
});

check("CDN patterns: buried extension, query hints, opaque media element", () => {
  assert.deepStrictEqual(
    classify("https://cdn.test/proxy/https://origin.test/movie.mp4/extra"),
    { kind: "video", format: "mp4" });
  assert.deepStrictEqual(
    classify("https://cdn.test/get?url=live%2Findex.m3u8&token=1"),
    { kind: "stream", format: "hls" });
  assert.deepStrictEqual(
    classify("https://cdn.test/play?mime=video%2Fwebm"),
    { kind: "video", format: "webm" });
  assert.deepStrictEqual(
    classify("https://cdn.test/play?format=m3u8"),
    { kind: "stream", format: "hls" });
  assert.deepStrictEqual(
    classify("https://cdn.test/hls/abc/playlist", "application/octet-stream"),
    { kind: "stream", format: "hls" });
  assert.deepStrictEqual(
    classify("https://cdn.test/opaque/12345", "application/octet-stream", "media"),
    { kind: "video", format: "mp4" });
  assert.strictEqual(
    classify("https://cdn.test/opaque/12345", "application/octet-stream", "xmlhttprequest"),
    null, "opaque XHR is not assumed media");
});

check("content type wins and catches extension-less CDN URLs", () => {
  assert.deepStrictEqual(
    classify("https://cdn.test/play?id=9", "video/mp4; codecs=\"avc1\""),
    { kind: "video", format: "mp4" });
  assert.deepStrictEqual(
    classify("https://cdn.test/play?id=9", "application/vnd.apple.mpegurl"),
    { kind: "stream", format: "hls" });
  assert.deepStrictEqual(
    classify("https://cdn.test/a.ogg", "video/ogg"),
    { kind: "video", format: "ogg" });
  assert.deepStrictEqual(
    classify("https://cdn.test/a.mp3", "application/octet-stream"),
    { kind: "audio", format: "mp3" }, "unknown type falls back to extension");
});

check("private, onion, YouTube and DRM requests are excluded", () => {
  const base = { url: "https://cdn.test/v.mp4", type: "media", tabId: 3 };
  assert.strictEqual(excluded({ ...base, incognito: true }, "https://site.test/"), true);
  assert.strictEqual(excluded({ ...base, url: "https://abc.onion/v.mp4" }, ""), true);
  assert.strictEqual(excluded(base, "https://abc.onion/watch"), true);
  assert.strictEqual(excluded({ ...base, url: "https://rr1---sn.googlevideo.com/videoplayback" }, "https://www.youtube.com/watch?v=x"), true);
  assert.strictEqual(excluded(base, "https://www.youtube.com/watch?v=x"), true);
  assert.strictEqual(excluded({ ...base, url: "https://cdn.test/widevine/license" }, "https://site.test/"), true);
  assert.strictEqual(excluded({ ...base, url: "blob:https://site.test/123" }, "https://site.test/"), true);
  assert.strictEqual(excluded(base, "https://site.test/watch"), false);
});

check("sniffMessage carries tab, page, kind and size", () => {
  const msg = sniffMessage(
    {
      url: "https://cdn.test/movie.mp4", type: "media", tabId: 7,
      documentUrl: "https://site.test/watch",
      frameAncestors: [{ url: "https://site.test/watch" }],
    },
    [
      { name: "Content-Type", value: "video/mp4" },
      { name: "Content-Length", value: "123456" },
    ]);
  assert.deepStrictEqual(msg, {
    type: "media", tabId: 7, url: "https://cdn.test/movie.mp4",
    pageUrl: "https://site.test/watch", kind: "video", format: "mp4",
    contentType: "video/mp4", contentLength: 123456,
  });
  assert.strictEqual(sniffMessage({ url: "https://site.test/", type: "main_frame", tabId: 7 }, null), null);
  assert.strictEqual(sniffMessage({ url: "https://cdn.test/app.js", type: "script", tabId: 7 }, null), null);
});

check("navigateMessage prunes only standard main-frame loads", () => {
  assert.deepStrictEqual(
    navigateMessage({ url: "https://site.test/next", type: "main_frame", tabId: 7 }),
    { type: "navigate", tabId: 7, pageUrl: "https://site.test/next" });
  assert.strictEqual(
    navigateMessage({ url: "https://site.test/next", type: "main_frame", tabId: 7, incognito: true }), null);
  assert.strictEqual(
    navigateMessage({ url: "https://cdn.test/v.mp4", type: "media", tabId: 7 }), null);
});


check("range replies report the real total, redirects are sniffed", () => {
  assert.strictEqual(contentLengthOf([
    { name: "Content-Range", value: "bytes 0-999/123456" },
    { name: "Content-Length", value: "1000" },
  ]), 123456);
  assert.strictEqual(contentLengthOf([
    { name: "Content-Range", value: "bytes 0-999/*" },
    { name: "Content-Length", value: "1000" },
  ]), -1);
  const msg = redirectMessage({
    url: "https://tracker.test/click", redirectUrl: "https://cdn.test/movie.mp4",
    type: "media", tabId: 4, documentUrl: "https://site.test/watch",
  });
  assert.strictEqual(msg.url, "https://cdn.test/movie.mp4");
  assert.strictEqual(msg.kind, "video");
});

check("DOM scan: sources, embeds and blob/MSE become honest finds", () => {
  const msgs = scanMessages(9, "https://site.test/watch", {
    pageUrl: "https://player.embed.test/v/1",
    urls: [
      "https://cdn.test/embed/movie.mp4",
      "https://cdn.test/embed/live.m3u8",
      "https://rr1.googlevideo.com/videoplayback",
      "https://cdn.test/not-media.html",
    ],
    blob: true,
    hasMedia: true,
  });
  assert.deepStrictEqual(msgs.map((m) => m.format), ["mp4", "hls", "mse"]);
  assert.ok(msgs.every((m) => m.pageUrl === "https://site.test/watch"),
    "embed finds carry the top page URL");
  assert.strictEqual(msgs[2].label, "Streamed video on this page");
  assert.deepStrictEqual(
    scanMessages(9, "https://www.youtube.com/watch?v=x",
      { pageUrl: "https://www.youtube.com/watch?v=x", urls: ["https://cdn.test/v.mp4"], blob: true }),
    [], "excluded pages scan to nothing");
});

console.log(passed + " passed, 0 failed");
