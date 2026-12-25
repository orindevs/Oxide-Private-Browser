package org.oxide.browser

import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/**
 * Oxide's own adblock-rust scriptlet/redirect resources.
 *
 * Why this exists (YouTube ads): the resources file Oxide
 * downloads from brave/adblock-resources (`dist/resources.json`) contains
 * only Brave's own extras (brave-youtube-*, de-amp..). It does NOT
 * contain the generic scriptlets the default lists call by name —
 * `json-prune`, `json-prune-fetch-response`, `set-constant`, `noop.js`,
 * .. — because Brave assembles those from uBlock Origin's sources into
 * its browser component, and no official prebuilt resources.json with
 * them is published. With only the Brave file loaded, every
 * `##+js(json-prune, ...)` rule in the uBlock Origin lists (including
 * the YouTube player-response pruning in quick-fixes.txt) resolved to
 * nothing: the engine had the rules but no scriptlet to inject, so
 * in-video YouTube ads — which arrive inside the player JSON, not as
 * blockable requests — were never pruned by the Shield path.
 *
 * The scriptlets below are Oxide's own implementations, written for
 * Oxide (no uBlock Origin code is copied; uBO scriptlets are GPL).
 * They are function-style resources: the content starts with
 * `function name(args)`, so adblock-rust emits the definition once and
 * calls it with the rule's arguments as properly quoted strings.
 * Permission is the default (0), matching how Oxide parses every list
 * with the default permission mask, so rules from any enabled list may
 * use them. `trusted-*` scriptlets are deliberately not provided:
 * granting those from third-party lists would need a trust decision
 * per list, which Oxide does not make today.
 *
 * Everything here is local: these resources ship in the APK and are
 * merged over the downloaded Brave resources at engine load
 * ([mergedResourcesJson]); a downloaded resource can never replace an
 * Oxide one of the same name.
 */
object ShieldScriptletResources {

    /** One Oxide resource: canonical name, aliases, MIME kind, JS/text body. */
    private data class OwnResource(
        val name: String,
        val aliases: List<String>,
        val mime: String,
        val body: String,
    )

    // Shared path-pruning logic, duplicated into each scriptlet so every
    // resource is self-contained (no dependency ordering to get wrong).
    // Paths are space-separated, dot-joined; `[]` or a numeric segment
    // walks arrays, `[-]` means every array element.
    private const val PRUNE_HELPER = """
        function oxidePrunePaths(root, pathsText) {
          if (!root || typeof root !== 'object' || !pathsText) return root;
          var paths = String(pathsText).split(/\s+/).filter(Boolean);
          for (var p = 0; p < paths.length; p++) {
            oxidePrunePath(root, paths[p].split('.'));
          }
          return root;
        }
        function oxidePrunePath(node, parts) {
          if (!node || typeof node !== 'object' || !parts.length) return;
          var head = parts[0];
          if (head === '__proto__' || head === 'constructor' || head === 'prototype') return;
          var rest = parts.slice(1);
          if (head === '[]' || head === '[-]') {
            if (Array.isArray(node)) {
              for (var i = 0; i < node.length; i++) oxidePrunePath(node[i], rest);
            }
            return;
          }
          if (!rest.length) {
            try { delete node[head]; } catch (e) {}
            return;
          }
          var next = node[head];
          if (Array.isArray(next) && rest[0] !== '[]' && rest[0] !== '[-]' &&
              !/^\d+$/.test(rest[0])) {
            for (var j = 0; j < next.length; j++) oxidePrunePath(next[j], rest);
          } else {
            oxidePrunePath(next, rest);
          }
        }
        function oxideUrlMatches(url, pattern) {
          if (!pattern) return true;
          var pat = String(pattern);
          var m = pat.match(/^\/(.+)\/([a-z]*)$/);
          try {
            return m ? new RegExp(m[1], m[2]).test(String(url || ''))
                     : new RegExp(pat).test(String(url || ''));
          } catch (e) { return String(url || '').indexOf(pat) !== -1; }
        }
        function oxideHasPath(root, path) {
          var parts = String(path).split('.');
          var node = root;
          for (var i = 0; i < parts.length; i++) {
            if (!node || typeof node !== 'object') return false;
            if (parts[i] === '[]' || parts[i] === '[-]') {
              if (!Array.isArray(node) || !node.length) return false;
              node = node[0];
            } else {
              if (!(parts[i] in node)) return false;
              node = node[parts[i]];
            }
          }
          return true;
        }
    """

    private val own: List<OwnResource> = listOf(
        OwnResource(
            name = "json-prune.js",
            aliases = listOf("json-prune"),
            mime = "application/javascript",
            body = """
                function oxideJsonPrune(pathsToPrune, requiredPaths) {
                  $PRUNE_HELPER
                  if (window.__oxideJsonPrune) {
                    window.__oxideJsonPrune.push([pathsToPrune, requiredPaths]);
                    return;
                  }
                  var jobs = window.__oxideJsonPrune = [[pathsToPrune, requiredPaths]];
                  var origParse = JSON.parse;
                  JSON.parse = function (text, reviver) {
                    var obj = origParse.call(JSON, text, reviver);
                    try {
                      for (var i = 0; i < jobs.length; i++) {
                        var required = jobs[i][1];
                        if (required && !required.split(/\s+/).filter(Boolean)
                            .every(function (rp) { return oxideHasPath(obj, rp); })) continue;
                        oxidePrunePaths(obj, jobs[i][0]);
                      }
                    } catch (e) {}
                    return obj;
                  };
                }
            """.trimIndent(),
        ),
        OwnResource(
            name = "json-prune-fetch-response.js",
            aliases = listOf("json-prune-fetch-response"),
            mime = "application/javascript",
            body = """
                function oxideJsonPruneFetchResponse(pathsToPrune, requiredPaths, propsToMatch, urlPattern) {
                  $PRUNE_HELPER
                  if (!window.fetch || window.__oxideFetchPrune) {
                    if (window.__oxideFetchPrune) window.__oxideFetchPrune.push([pathsToPrune, urlPattern]);
                    return;
                  }
                  var jobs = window.__oxideFetchPrune = [[pathsToPrune, urlPattern]];
                  var origFetch = window.fetch;
                  window.fetch = function (input, init) {
                    var url = typeof input === 'string' ? input : (input && input.url) || '';
                    return origFetch.apply(this, arguments).then(function (response) {
                      var matching = jobs.filter(function (j) { return oxideUrlMatches(url, j[1]); });
                      if (!matching.length || !response || typeof response.clone !== 'function') return response;
                      return response.clone().text().then(function (text) {
                        try {
                          var obj = JSON.parse(text);
                          matching.forEach(function (j) { oxidePrunePaths(obj, j[0]); });
                          var headers = new Headers(response.headers);
                          headers.delete('content-length');
                          return new Response(JSON.stringify(obj), {
                            status: response.status,
                            statusText: response.statusText,
                            headers: headers
                          });
                        } catch (e) { return response; }
                      }, function () { return response; });
                    });
                  };
                }
            """.trimIndent(),
        ),
        OwnResource(
            name = "json-prune-xhr-response.js",
            aliases = listOf("json-prune-xhr-response"),
            mime = "application/javascript",
            body = """
                function oxideJsonPruneXhrResponse(pathsToPrune, requiredPaths, propsToMatch, urlPattern) {
                  $PRUNE_HELPER
                  if (!window.XMLHttpRequest || window.__oxideXhrPrune) {
                    if (window.__oxideXhrPrune) window.__oxideXhrPrune.push([pathsToPrune, urlPattern]);
                    return;
                  }
                  var jobs = window.__oxideXhrPrune = [[pathsToPrune, urlPattern]];
                  var proto = XMLHttpRequest.prototype;
                  var origOpen = proto.open;
                  var origSend = proto.send;
                  proto.open = function (method, url) {
                    this.__oxideUrl = String(url || '');
                    return origOpen.apply(this, arguments);
                  };
                  proto.send = function () {
                    var xhr = this;
                    var matching = jobs.filter(function (j) {
                      return oxideUrlMatches(xhr.__oxideUrl, j[1]);
                    });
                    if (matching.length) {
                      xhr.addEventListener('readystatechange', function () {
                        if (xhr.readyState !== 4) return;
                        try {
                          var type = xhr.responseType;
                          if (type && type !== 'text' && type !== 'json') return;
                          var text = xhr.responseText;
                          if (!text) return;
                          var obj = JSON.parse(text);
                          matching.forEach(function (j) { oxidePrunePaths(obj, j[0]); });
                          var pruned = JSON.stringify(obj);
                          Object.defineProperty(xhr, 'responseText', { value: pruned });
                          if (type === 'json') {
                            Object.defineProperty(xhr, 'response', { value: obj });
                          } else if (!type || type === 'text') {
                            Object.defineProperty(xhr, 'response', { value: pruned });
                          }
                        } catch (e) {}
                      });
                    }
                    return origSend.apply(this, arguments);
                  };
                }
            """.trimIndent(),
        ),
        OwnResource(
            name = "set-constant.js",
            aliases = listOf("set-constant", "set"),
            mime = "application/javascript",
            body = """
                function oxideSetConstant(chain, value) {
                  if (!chain) return;
                  var parsed = value;
                  if (value === 'true') parsed = true;
                  else if (value === 'false') parsed = false;
                  else if (value === 'null') parsed = null;
                  else if (value === 'undefined') parsed = undefined;
                  else if (value === 'noopFunc') parsed = function () {};
                  else if (/^-?\d+(\.\d+)?$/.test(String(value))) parsed = Number(value);
                  var parts = String(chain).split('.');
                  for (var k = 0; k < parts.length; k++) {
                    if (parts[k] === '__proto__' || parts[k] === 'constructor' ||
                        parts[k] === 'prototype') return;
                  }
                  var owner = window;
                  for (var i = 0; i < parts.length - 1; i++) {
                    if (!owner[parts[i]] || typeof owner[parts[i]] !== 'object') {
                      try { owner[parts[i]] = {}; } catch (e) { return; }
                    }
                    owner = owner[parts[i]];
                  }
                  try {
                    Object.defineProperty(owner, parts[parts.length - 1], {
                      value: parsed, writable: false, configurable: true
                    });
                  } catch (e) {
                    try { owner[parts[parts.length - 1]] = parsed; } catch (e2) {}
                  }
                }
            """.trimIndent(),
        ),
        // Redirect stub: $redirect=noop.js is the most common redirect in
        // the default lists; without it those rules cannot redirect.
        OwnResource(
            name = "noop.js",
            aliases = listOf("noopjs"),
            mime = "application/javascript",
            body = "void 0;",
        ),
    )

    /** Names of the Oxide resources (canonical + aliases), for tests/logging. */
    val resourceNames: Set<String> =
        own.flatMap { listOf(it.name) + it.aliases }.toSet()

    private fun ownJson(): JSONArray {
        val out = JSONArray()
        for (r in own) {
            out.put(
                JSONObject()
                    .put("name", r.name)
                    .put("aliases", JSONArray(r.aliases))
                    .put("kind", JSONObject().put("mime", r.mime))
                    .put(
                        "content",
                        Base64.getEncoder().encodeToString(r.body.toByteArray(Charsets.UTF_8)),
                    ),
            )
        }
        return out
    }

    /**
     * The resources JSON to hand to adblock-rust: Oxide's own resources
     * merged over the downloaded Brave resources ([downloadedJson], may be
     * null/invalid before the first download). Oxide entries win name
     * collisions, so downloaded data can never replace a built-in
     * scriptlet. Returns the JSON text and the total resource count.
     */
    fun mergedResourcesJson(downloadedJson: String?): Pair<String, Int> {
        val merged = JSONArray()
        val seen = HashSet<String>()
        val ownArray = ownJson()
        for (i in 0 until ownArray.length()) {
            val obj = ownArray.getJSONObject(i)
            merged.put(obj)
            seen.add(obj.getString("name"))
            val aliases = obj.optJSONArray("aliases")
            if (aliases != null) {
                for (j in 0 until aliases.length()) seen.add(aliases.optString(j))
            }
        }
        if (!downloadedJson.isNullOrBlank()) {
            try {
                val downloaded = JSONArray(downloadedJson)
                for (i in 0 until downloaded.length()) {
                    val obj = downloaded.optJSONObject(i) ?: continue
                    val name = obj.optString("name")
                    if (name.isEmpty() || name in seen) continue
                    // A downloaded entry may not claim a built-in (or earlier
                    // downloaded) name through its aliases either, whatever
                    // order adblock-rust resolves aliases in.
                    val aliases = obj.optJSONArray("aliases")
                    val aliasList = ArrayList<String>()
                    var aliasCollision = false
                    if (aliases != null) {
                        for (j in 0 until aliases.length()) {
                            val alias = aliases.optString(j)
                            if (alias.isEmpty() || alias in seen || alias in aliasList) {
                                aliasCollision = true; break
                            }
                            aliasList.add(alias)
                        }
                    }
                    if (aliasCollision) continue
                    // Rebuild from allowlisted fields only: no downloaded
                    // permission/kind extras ride into adblock-rust.
                    val kind = obj.optJSONObject("kind")
                    val mime = kind?.optString("mime") ?: ""
                    val content = obj.optString("content")
                    if (mime !in setOf("application/javascript", "text/css", "text/plain") ||
                        content.isEmpty() || content.length > 2_000_000
                    ) continue
                    merged.put(
                        JSONObject().put("name", name)
                            .put("aliases", JSONArray(aliasList))
                            .put("kind", JSONObject().put("mime", mime))
                            .put("content", content)
                    )
                    seen.add(name)
                    seen.addAll(aliasList)
                    if (merged.length() >= 512) break
                }
            } catch (_: Throwable) {
                // Corrupt download: Oxide's own resources still apply.
            }
        }
        return merged.toString() to merged.length()
    }
}
