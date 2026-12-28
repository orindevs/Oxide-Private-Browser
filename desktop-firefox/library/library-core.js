"use strict";
/* Oxide Library pure core: bookmark tags + page-watch helpers.
   Shared by library.js (page) and background.js (alarm checker);
   unit-tested in Node (tests/new-features.test.js). No browser APIs. */
(function (root) {
  // "work, Travel  work,,reading" -> ["work", "travel", "reading"]
  function parseTags(input) {
    const raw = Array.isArray(input) ? input.join(",") : String(input || "");
    const seen = new Set(), out = [];
    for (const part of raw.split(/[,\n]/)) {
      const tag = part.trim().toLowerCase().replace(/\s+/g, "-")
        .replace(/[^a-z0-9-_]/g, "").slice(0, 32);
      if (tag && !seen.has(tag)) { seen.add(tag); out.push(tag); }
      if (out.length >= 12) break;
    }
    return out;
  }
  function allTags(tagMap) {
    const counts = new Map();
    for (const tags of Object.values(tagMap || {}))
      for (const t of tags || [])
        counts.set(t, (counts.get(t) || 0) + 1);
    return [...counts.entries()]
      .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
      .map(([tag, count]) => ({ tag, count }));
  }
  function bookmarkMatchesTags(tags, activeTag, filter) {
    const list = tags || [];
    if (activeTag && !list.includes(activeTag)) return false;
    if (filter && !list.some((t) => t.includes(filter))) return false;
    return true;
  }

  /* Page watch: fetch a page on a schedule, hash its visible text,
     notify when it changes. Hash is FNV-1a over normalised text —
     change detection, not security. */
  function stripHtml(html) {
    return String(html || "")
      .replace(/<script[\s\S]*?<\/script>/gi, " ")
      .replace(/<style[\s\S]*?<\/style>/gi, " ")
      .replace(/<!--[\s\S]*?-->/g, " ")
      .replace(/<[^>]+>/g, " ")
      .replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&")
      .replace(/\s+/g, " ").trim();
  }
  function hashText(text) {
    let h = 0x811c9dc5;
    const s = String(text || "");
    for (let i = 0; i < s.length; i++) {
      h ^= s.charCodeAt(i);
      h = Math.imul(h, 0x01000193) >>> 0;
    }
    return h.toString(16).padStart(8, "0") + ":" + s.length;
  }
  const WATCH_INTERVALS = [15, 60, 360, 1440]; // minutes
  function normalizeWatch(w) {
    if (!w || !/^https?:/i.test(w.url || "")) return null;
    let cleanUrl;
    try {
      const u = new URL(w.url);
      u.username = ""; u.password = "";
      cleanUrl = u.href;
      if (cleanUrl.length > 4096) return null;
    } catch { return null; }
    const intervalMin = WATCH_INTERVALS.includes(Number(w.intervalMin))
      ? Number(w.intervalMin) : 60;
    return {
      id: String(w.id || Date.now().toString(36)).slice(0, 64),
      url: cleanUrl, title: String(w.title || cleanUrl).slice(0, 500),
      intervalMin,
      addedAt: Number(w.addedAt) || Date.now(),
      lastChecked: Number(w.lastChecked) || null,
      lastHash: w.lastHash || null,
      lastChanged: Number(w.lastChanged) || null,
      changed: !!w.changed, error: String(w.error || "").slice(0, 300),
    };
  }
  function watchDue(w, now) {
    if (!w.lastChecked) return true;
    return now - w.lastChecked >= w.intervalMin * 60000;
  }
  // Apply one fetch result; returns {watch, notify} — notify only on a
  // real change after a baseline exists (first check never notifies).
  function applyWatchResult(w, html, now) {
    const hash = hashText(stripHtml(html));
    const changed = !!w.lastHash && w.lastHash !== hash;
    return {
      watch: { ...w, lastHash: hash, lastChecked: now, error: "",
        changed: changed || w.changed,
        lastChanged: changed ? now : w.lastChanged },
      notify: changed,
    };
  }

  const api = { parseTags, allTags, bookmarkMatchesTags, stripHtml,
    hashText, WATCH_INTERVALS, normalizeWatch, watchDue, applyWatchResult };
  root.OxideLibraryCore = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
