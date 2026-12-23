// Tests for crates/oxide-app/src/webstore_brand.js (Chrome Web Store
// "Add to Oxide" relabel). Run: node scripts/test-webstore-brand.mjs
import { createRequire } from 'node:module';
import assert from 'node:assert';
const require = createRequire(import.meta.url);
const brand = require('../crates/oxide-app/src/webstore_brand.js');

// Pure text relabel.
assert.equal(brand.relabelText('Add to Chrome'), 'Add to Oxide');
assert.equal(brand.relabelText('Remove from Chrome'), 'Remove from Oxide');
assert.equal(brand.relabelText('Added to Chrome'), 'Added to Oxide');
assert.equal(brand.relabelText('add to chrome'), 'Add to Oxide');
assert.equal(brand.relabelText('Chrome Web Store'), 'Chrome Web Store',
  'store name itself is not rewritten');
assert.match(brand.BANNER_TEXT, /Google/);
assert.match(brand.BANNER_TEXT, /Add to Oxide/);

// Installed-state detection from (post-relabel) button labels.
assert.equal(brand.detectState(['Add to Oxide']), 'available');
assert.equal(brand.detectState(['Remove from Oxide']), 'installed');
assert.equal(brand.detectState(['Added to Oxide']), 'installed');
assert.equal(brand.detectState(['Add to Oxide', 'Remove from Oxide']),
  'installed', 'installed wins when both render during a transition');
assert.equal(brand.detectState([]), 'unknown');
assert.equal(brand.detectState(['Sign in']), 'unknown');

// Minimal fake DOM (duck-typed like the script expects).
function text(value) { return { nodeType: 3, nodeValue: value, parentNode: null, childNodes: [] }; }
function el(tag, attrs, kids) {
  const node = {
    nodeType: 1, tagName: tag, attrs: attrs || {}, childNodes: kids || [],
    parentNode: null, shadowRoot: null,
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
    setAttribute(k, v) { this.attrs[k] = v; },
    get textContent() {
      return this.childNodes.map((c) =>
        c.nodeType === 3 ? c.nodeValue : c.textContent).join('');
    },
  };
  node.childNodes.forEach((c) => { c.parentNode = node; });
  return node;
}

// Button label + aria-label relabelled; editorial prose untouched;
// exact-phrase toast relabelled; shadow-DOM button reached.
const installBtn = el('BUTTON', { 'aria-label': 'Add to Chrome' },
  [el('SPAN', {}, [text('Add to Chrome')])]);
const prose = el('P', {}, [text('Fans say: Add to Chrome changed my life.')]);
const toast = el('DIV', {}, [text('Added to Chrome')]);
const shadowBtn = el('BUTTON', {}, [text('Remove from Chrome')]);
const host = el('CWS-BUTTON', {}, []);
host.shadowRoot = { nodeType: 11, host, childNodes: [shadowBtn] };
shadowBtn.parentNode = host.shadowRoot;
const root = el('BODY', {}, [installBtn, prose, toast, host]);

const { labels, shadowRoots } = brand.relabelTree(root, [], []);
assert.equal(installBtn.textContent, 'Add to Oxide');
assert.equal(installBtn.attrs['aria-label'], 'Add to Oxide');
assert.equal(prose.textContent, 'Fans say: Add to Chrome changed my life.',
  'editorial prose must not be rewritten');
assert.equal(toast.textContent, 'Added to Oxide');
assert.equal(shadowBtn.textContent, 'Remove from Oxide',
  'shadow DOM buttons must be reached');
assert.equal(shadowRoots.length, 1, 'shadow root reported for observing');
assert.equal(brand.detectState(labels), 'installed');

// Idempotent: a second pass changes nothing (observer loop safety).
const before = root.textContent;
brand.relabelTree(root, [], []);
assert.equal(root.textContent, before);

// Detail-page id extraction for the Oxide install button.
assert.equal(brand.detailId('/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh'),
  'ddkjiahejlhfcafbddmgiahcphecmpfh');
assert.equal(brand.detailId('/webstore/detail/ddkjiahejlhfcafbddmgiahcphecmpfh'),
  'ddkjiahejlhfcafbddmgiahcphecmpfh');
assert.equal(brand.detailId('/category/extensions'), null);
assert.equal(brand.detailId('/detail/x/not-an-id'), null);

console.log('webstore-brand: all tests passed');
