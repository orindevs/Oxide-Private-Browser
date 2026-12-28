"use strict";
/* Bookmark import parsers (pure, node-testable).
   - Netscape HTML (Firefox/Chrome/Safari export): nested <DL>/<DT><H3>
     folders and <DT><A HREF="...">title</A> links.
   - JSON: Oxide export array [{title,url,folder}], or Chrome bookmark
     tree {roots:{...:{children:[{name,type,url,children}]}}}, or a plain
     nested {title,url,children} tree.
   Output tree: [{title, url} | {title, children:[...]}]. Only http/https
   (and ftp) URLs are kept; javascript:/data: placelets are dropped. */
(function (global) {
  const MAX_BOOKMARKS = 10000, MAX_DEPTH = 32;
  let budget = MAX_BOOKMARKS;
  let nodeBudget = 20000; // folders/nodes too, not just bookmarks
  const cleanUrl = (u) => {
    try {
      const url = new URL(String(u || "").trim());
      if (!/^https?:$/.test(url.protocol)) return null;
      url.username = ""; url.password = "";
      const out = url.href;
      return out.length <= 4096 ? out : null;
    } catch { return null; }
  };
  const okUrl = (u) => !!cleanUrl(u);
  const decode = (s) => String(s || "")
    .replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
    .replace(/&#(\d+);/g, (_, n) => {
      const cp = +n;
      return cp >= 32 && cp <= 0x10FFFF ? String.fromCodePoint(cp) : "";
    })
    .replace(/\s+/g, " ").trim().slice(0, 500);

  function parseNetscape(html) {
    const root = { title: "", children: [] };
    const stack = [root];
    // Tokenise the structural tags; ignore everything else (icons etc.).
    const re = /<DL\b[^>]*>|<\/DL\s*>|<DT>\s*<H3\b[^>]*>([\s\S]*?)<\/H3>|<DT>\s*<A\b[^>]*\bHREF="([^"]*)"[^>]*>([\s\S]*?)<\/A>/gi;
    let pendingFolder = null;
    let m;
    while ((m = re.exec(html)) !== null) {
      const tok = m[0];
      if (/^<DL/i.test(tok)) {
        if (pendingFolder) { stack.push(pendingFolder); pendingFolder = null; }
      } else if (/^<\/DL/i.test(tok)) {
        if (stack.length > 1) stack.pop();
      } else if (m[1] !== undefined) {
        if (stack.length > MAX_DEPTH || nodeBudget-- <= 0) continue;
        const folder = { title: decode(m[1]) || "Folder", children: [] };
        stack[stack.length - 1].children.push(folder);
        pendingFolder = folder;
      } else if (m[2] !== undefined) {
        const url = cleanUrl(decode(m[2]));
        if (url && budget-- > 0)
          stack[stack.length - 1].children.push(
            { title: decode(m[3]) || url, url });
      }
    }
    return root.children;
  }

  function fromChromeNode(node, depth = 0) {
    if (!node || typeof node !== "object" || depth > MAX_DEPTH ||
        nodeBudget-- <= 0) return null;
    const title = decode(node.name || node.title || "");
    if (node.type === "url" || (node.url && !node.children)) {
      const url = cleanUrl(node.url);
      return url && budget-- > 0 ? { title: title || url, url } : null;
    }
    const children = (Array.isArray(node.children)
      ? node.children.slice(0, MAX_BOOKMARKS) : [])
      .map((c) => fromChromeNode(c, depth + 1)).filter(Boolean);
    return children.length ? { title: title || "Folder", children } : null;
  }
  function parseJson(text) {
    const data = JSON.parse(text);
    if (Array.isArray(data)) {
      // Oxide export: flat list with optional folder name.
      const root = [];
      const folders = new Map();
      for (const item of data.slice(0, MAX_BOOKMARKS)) {
        const url = item && cleanUrl(item.url);
        if (!url || budget-- <= 0) continue;
        const entry = { title: decode(item.title) || url, url };
        const folderName = decode(item.folder || "");
        if (!folderName) { root.push(entry); continue; }
        if (!folders.has(folderName)) {
          const f = { title: folderName, children: [] };
          folders.set(folderName, f); root.push(f);
        }
        folders.get(folderName).children.push(entry);
      }
      return root;
    }
    if (data && data.roots) {
      return Object.values(data.roots).map(fromChromeNode).filter(Boolean)
        .flatMap((n) => n.children ? n.children : [n]);
    }
    const single = fromChromeNode(data);
    return single ? (single.children || [single]) : [];
  }
  function parseBookmarkFile(text, fileName) {
    budget = MAX_BOOKMARKS; nodeBudget = 20000;
    if (String(text || "").length > 16 * 1024 * 1024)
      throw new Error("That bookmark file is too large.");
    const trimmed = String(text || "").trim();
    if (!trimmed) throw new Error("That file is empty.");
    const tree = trimmed.startsWith("{") || trimmed.startsWith("[")
      ? parseJson(trimmed) : parseNetscape(trimmed);
    const count = (nodes) => {
      let n = 0; const stack = [...nodes];
      while (stack.length) {
        const x = stack.pop();
        if (x.url) n++;
        else stack.push(...(x.children || []));
      }
      return n;
    };
    if (!count(tree))
      throw new Error("No bookmarks found in that file. Export bookmarks as HTML or JSON from your other browser and try again.");
    return tree;
  }
  const api = { parseBookmarkFile, parseNetscape, parseJson };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  global.OxideBookmarkImport = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
