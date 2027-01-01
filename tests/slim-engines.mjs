#!/usr/bin/env node
// Suite for plugins/slim/scripts/engines/ — slim's compression library — exercised the way an embedder
// would: compress() / sniff() / peek() as pure functions, no environment, no temp dirs (except the
// CONTRACT.md server example), maxMs:0 for determinism. Rows: ES sniff, EC compress, EG guarantees
// (never throws, deterministic, never writes, 130,000 flat lines or columns), EP parity against Headroom's fixtures, EF generators
// equal the committed fixtures, EX the contract's example runs, EL the layer's purity (media-backend.cjs
// apart, which no other engine file loads), EK the npm manifest and its entries, ER the engine registry
// and the id lists outside the layer pinned to it, EN the
// figma-nodes engine on synthetic REST nodes responses, EM media planning, EI the JS PNG decoder, resize and JPEG encoder, EQ the jq narrowing the
// view tool runs before an engine, ED the vendored JPEG decoder.
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import fs, { readFileSync, readdirSync, writeFileSync, mkdtempSync, rmSync, realpathSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import http from 'node:http';
import path from 'node:path';

const ROOT = realpathSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..'));
const ENGINES = path.join(ROOT, 'plugins/slim/scripts/engines');
const SHARED = path.join(ROOT, 'plugins/slim/evals/_shared');
const FIX = path.join(ROOT, 'tests/fixtures');
const require = createRequire(import.meta.url);
const lib = require(path.join(ENGINES, 'index.cjs'));
const { compress, sniff, peek } = lib;

let pass = 0;
let fail = 0;
const failures = [];
function check(name, cond, detail) {
  if (cond) pass++;
  else { fail++; failures.push(`[${name}] ${detail || ''}`); }
}
const eq = (name, actual, expected) => check(name, JSON.stringify(actual) === JSON.stringify(expected),
  `\n  expected: ${JSON.stringify(expected)}\n  actual:   ${JSON.stringify(actual)}`);
const bytes = (s) => Buffer.byteLength(s, 'utf8');
// Memoised: the no-fs-writes block re-runs ecRows() with fs patched, and Node 18's readFileSync goes through fs.openSync.
const fxCache = new Map();
const fx = (f) => {
  if (!fxCache.has(f)) fxCache.set(f, readFileSync(path.join(FIX, f), 'utf8'));
  return fxCache.get(f);
};
const gen = (f, ...args) => spawnSync('node', [path.join(SHARED, f), ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).stdout;
const O = { maxMs: 0 };

const PAGE = fx('page.html');
const APPLOG = fx('app.log');
const TESTOUT = fx('test-output.txt');
const DIFF = fx('git-diff.txt');
const JQL = fx('jql-search-ELC.json');
const JSONL = Array.from({ length: 600 }, (_, i) => JSON.stringify({ id: i, sku: `SKU-${i % 40}`, status: i % 50 ? 'ok' : 'error', qty: i % 9 })).join('\n');
const GREP = Array.from({ length: 3000 }, (_, i) => `src/sections/main-product-${i % 60}.liquid:${10 + (i % 400)}:      {{- product.price | money_${i} -}}`).join('\n')
  .replace(/\{\{-?|-?\}\}/g, '');
const ADF = JSON.stringify({ type: 'doc', version: 1, content: Array.from({ length: 40 }, (_, i) => ({ type: 'paragraph', content: [{ type: 'text', text: `Paragraph ${i} of the technical approach.`, marks: [{ type: 'strong' }] }] })) });
const GO = '=== RUN   TestCart\n--- PASS: TestCart (0.01s)\nok  \tgithub.com/n/shop/cart\t0.412s\n';
const RSPEC = 'Cart\n  adds an item\n  removes an item\n\nFinished in 0.4 seconds\n12 examples, 1 failure\n';
const PYTEST = '============================= test session starts =============================\ncollected 4 items\n\ntests/test_cart.py ....\n\n============================== 4 passed in 0.12s ==============================\n';
const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(64, 7)]);
const ORDERS = gen('make-orders.cjs');
const REST = fx('figma-node-rest.json');
const VARS = JSON.parse(fx('figma-variables-local.json'));

// Synthetic Figma REST `/v1/files/<key>/nodes` responses (no client payload).
const alias = (id) => ({ type: 'VARIABLE_ALIAS', id });
const solid = (r, g, b, a = 1, extra = {}) => ({ blendMode: 'NORMAL', type: 'SOLID', color: { r, g, b, a }, ...extra });
const box = (x, y, width, height) => ({ x, y, width, height });
const TL = { vertical: 'TOP', horizontal: 'LEFT' };
const nodesPayload = (doc, extra = {}) => ({
  name: 'Bundle System', role: 'viewer', lastModified: '2026-09-01T10:00:00Z', editorType: 'figma', thumbnailUrl: 'https://example.invalid/thumb.png',
  nodes: { [doc.id]: { document: doc, components: {}, componentSets: {}, schemaVersion: 0, styles: {}, ...extra } },
});
const geometry = (n) => Array.from({ length: n }, (_, i) => ({ windingRule: 'NONZERO', path: `M${i} 0L${i + 1} 1L${i} 2Z`.repeat(6) }));
// Auto-layout card: bound gap/radius/fill, a shadow, an image child, a text child with a bound font
// size, an instance with props, and a hidden subtree (3 nodes) that must be dropped and counted.
const kitchenSink = () => ({
  id: '10:1', name: 'Card / Desktop', type: 'FRAME', scrollBehavior: 'SCROLLS', clipsContent: true,
  absoluteBoundingBox: box(0, 0, 320, 420), absoluteRenderBounds: box(-4, -4, 328, 428), constraints: { vertical: 'TOP', horizontal: 'LEFT_RIGHT' },
  layoutMode: 'VERTICAL', primaryAxisSizingMode: 'AUTO', counterAxisSizingMode: 'FIXED', primaryAxisAlignItems: 'CENTER', itemSpacing: 12,
  paddingTop: 16, paddingRight: 16, paddingBottom: 24, paddingLeft: 16, cornerRadius: 8,
  boundVariables: { itemSpacing: alias('VariableID:2:12'), cornerRadius: alias('VariableID:2:13') },
  fills: [solid(1, 1, 1, 1, { boundVariables: { color: alias('VariableID:2:11') } })], strokes: [solid(0.9, 0.9, 0.9)], strokeWeight: 1, strokeAlign: 'INSIDE',
  effects: [{ type: 'DROP_SHADOW', visible: true, color: { r: 0, g: 0, b: 0, a: 0.08 }, blendMode: 'NORMAL', offset: { x: 0, y: 2 }, radius: 8 }],
  fillGeometry: geometry(20), strokeGeometry: geometry(20),
  children: [
    { id: '10:2', name: 'Hero', type: 'RECTANGLE', absoluteBoundingBox: box(16, 16, 288, 180), constraints: TL, fills: [{ type: 'IMAGE', scaleMode: 'FILL', imageRef: 'ref-hero-0001' }], strokes: [], effects: [], fillGeometry: geometry(20) },
    { id: '10:3', name: 'Heading', type: 'TEXT', characters: 'Build your bundle', absoluteBoundingBox: box(16, 212, 288, 28), constraints: TL, fills: [solid(0, 0, 0)], strokes: [], effects: [],
      style: { fontFamily: 'Inter', fontPostScriptName: 'Inter-SemiBold', fontWeight: 600, fontSize: 16, lineHeightPx: 24, lineHeightUnit: 'PIXELS' }, boundVariables: { fontSize: alias('VariableID:2:14') } },
    { id: '10:4', name: 'CTA', type: 'INSTANCE', componentId: 'C:1', absoluteBoundingBox: box(16, 252, 288, 48), constraints: TL, fills: [], strokes: [], effects: [],
      componentProperties: { 'Label#1:0': { value: 'Add to bundle', type: 'TEXT' } }, overrides: [{ id: '10:5', overriddenFields: ['characters'] }],
      children: [{ id: '10:5', name: 'Label', type: 'TEXT', characters: 'Add to bundle', absoluteBoundingBox: box(40, 266, 240, 20), constraints: TL, fills: [solid(1, 1, 1)], strokes: [], effects: [],
        style: { fontFamily: 'Inter', fontPostScriptName: 'Inter-Regular', fontWeight: 400, fontSize: 14, lineHeightPx: 20, lineHeightUnit: 'PIXELS' } }] },
    { id: '10:6', name: 'Legacy banner', type: 'FRAME', visible: false, absoluteBoundingBox: box(16, 320, 288, 60), constraints: TL, fills: [], strokes: [], effects: [],
      children: [
        { id: '10:7', name: 'Old copy', type: 'TEXT', characters: 'SENTINEL-HIDDEN-COPY', absoluteBoundingBox: box(0, 0, 10, 10), constraints: TL, fills: [], strokes: [], effects: [] },
        { id: '10:8', name: 'Old art', type: 'RECTANGLE', absoluteBoundingBox: box(0, 0, 10, 10), constraints: TL, fills: [], strokes: [], effects: [] },
      ] },
  ],
});
const KITCHEN = nodesPayload(kitchenSink(), { components: { 'C:1': { key: 'ck', name: 'Button / Primary', description: '' } } });
// A row of identical cards where only ids, positions, image refs and text differ: the fold's shape.
const card = (i) => ({
  id: `20:${100 + i}`, name: 'Product Card', type: 'INSTANCE', componentId: 'C:9', absoluteBoundingBox: box(i * 320, 0, 300, 380), constraints: TL,
  fills: [solid(1, 1, 1)], strokes: [], effects: [], cornerRadius: 8, fillGeometry: geometry(4),
  children: [
    { id: `20:${200 + i}`, name: 'Image', type: 'RECTANGLE', absoluteBoundingBox: box(i * 320, 0, 300, 240), constraints: TL, fills: [{ type: 'IMAGE', scaleMode: 'FILL', imageRef: `ref-${i}` }], strokes: [], effects: [] },
    { id: `20:${300 + i}`, name: 'Title', type: 'TEXT', characters: `Bundle ${i}`, absoluteBoundingBox: box(i * 320, 260, 300, 20), constraints: TL, fills: [solid(0, 0, 0)], strokes: [], effects: [],
      style: { fontFamily: 'Inter', fontPostScriptName: 'Inter-Regular', fontWeight: 400, fontSize: 14, lineHeightPx: 20, lineHeightUnit: 'PIXELS' } },
  ],
});
const CARDS = nodesPayload({ id: '20:1', name: 'Grid', type: 'FRAME', absoluteBoundingBox: box(0, 0, 2560, 380), constraints: TL, layoutMode: 'HORIZONTAL',
  primaryAxisSizingMode: 'FIXED', counterAxisSizingMode: 'AUTO', itemSpacing: 20, fills: [], strokes: [], effects: [], children: Array.from({ length: 8 }, (_, i) => card(i)) });
// Every visible node id of a document, and every #id token a markdown tree carries (lines and fold cells).
function visibleIds(doc, out = []) {
  if (doc.visible === false) return out;
  out.push(String(doc.id));
  for (const k of doc.children || []) visibleIds(k, out);
  return out;
}
const idsIn = (md) => new Set((md.match(/#[0-9A-Za-z]+[:;][0-9A-Za-z:;_-]+/g) || []).map((x) => x.slice(1)));
const texts = (doc, out = []) => { if (doc.visible === false) return out; if (typeof doc.characters === 'string') out.push(doc.characters); for (const k of doc.children || []) texts(k, out); return out; };

// ES — sniff
{
  const rows = [
    ['page.html', PAGE, 'html', 'html'],
    ['app.log', APPLOG, 'log', 'log'],
    ['test-output.txt', TESTOUT, 'text', 'test-output'],
    ['git-diff.txt', DIFF, 'text', 'diff'],
    ['go-test', GO, 'text', 'test-output'],
    ['rspec', RSPEC, 'text', 'test-output'],
    ['pytest', PYTEST, 'text', 'test-output'],
    ['template-doc', "<!doctype html>\n{% render 'x' %}", 'text', 'template'],
    ['diff-with-head', `diff --git a/x.html b/x.html\n--- a/x.html\n+++ b/x.html\n@@ -1,2 +1,2 @@\n <html>\n-<head>\n+<head lang="en">\n`, 'text', 'diff'],
    ['jql-search-ELC.json', JQL, 'json', 'json'],
    ['mcp-envelope-jira.json', fx('mcp-envelope-jira.json'), 'json', 'json'],
    ['jira-issue-ELC-104.json', fx('jira-issue-ELC-104.json'), 'json', 'json'],
    ['figma-design-context.jsx', fx('figma-design-context.jsx'), 'figma', 'figma-jsx'],
    ['figma-metadata-3326-39542.xml', fx('figma-metadata-3326-39542.xml'), 'xml', 'xml'],
    ['jsonl', JSONL, 'jsonl', 'jsonl'],
    ['grep-listing', GREP, 'text', 'prose'],
    ['png', PNG, 'binary', 'magic-bytes'],
    ['empty', '', 'none', 'empty'],
    ['adf', ADF, 'adf', 'adf-doc'],
    ['figma-node-rest.json', REST, 'figma-nodes', 'figma-rest-nodes'],
    ['nodes-kitchen', JSON.stringify(KITCHEN), 'figma-nodes', 'figma-rest-nodes'],
    ['nodes-empty', JSON.stringify({ nodes: {} }), 'json', 'json'],
    ['nodes-no-document', JSON.stringify({ nodes: { '1:1': { components: {} } } }), 'json', 'json'],
    ['nodes-null-entry', JSON.stringify({ nodes: { '1:1': { document: { id: '1:1', type: 'FRAME', children: [] } }, '1:2': null } }), 'json', 'json'],
    ['nodes-untyped-document', JSON.stringify({ nodes: { '1:1': { document: { id: '1:1', absoluteBoundingBox: box(0, 0, 1, 1) } } } }), 'json', 'json'],
    // One fixture per engine sniff rule, all in one table so the order across engines stays pinned.
    ['a11y-plp.txt', fx('a11y-plp.txt'), 'a11y', 'playwright'],
    ['a11y-plp-devtools.txt', fx('a11y-plp-devtools.txt'), 'a11y', 'devtools'],
    ['eslint-stylish.txt', fx('eslint-stylish.txt'), 'lint', 'lint'],
    ['tsc.txt', fx('tsc.txt'), 'lint', 'lint'],
    ['lint-theme-check.txt', fx('lint-theme-check.txt'), 'lint', 'lint'],
    ['theme-check.txt', fx('theme-check.txt'), 'text', 'template'],
    ['listing-theme-find.txt', fx('listing-theme-find.txt'), 'listing', 'listing-flat'],
    ['listing-tree.txt', fx('listing-tree.txt'), 'listing', 'listing-tree'],
    ['listing-node-modules-ls-R.txt', fx('listing-node-modules-ls-R.txt'), 'listing', 'listing-ls-R'],
    ['inventory.tsv', fx('inventory.tsv'), 'csv', 'csv'],
    ['prices-eu.csv', fx('prices-eu.csv'), 'csv', 'csv'],
    ['sync-commas.log', fx('sync-commas.log'), 'log', 'log'],
    ['merchant-feed.xml', fx('merchant-feed.xml'), 'xml', 'xml'],
    ['rss-feed.xml', fx('rss-feed.xml'), 'xml', 'xml'],
    ['icon-snippet.liquid', fx('icon-snippet.liquid'), 'text', 'template'],
  ];
  for (const [name, data, engine, reason] of rows) {
    const s = sniff({ data });
    eq(`ES-${name}`, [s.engine, s.reason], [engine, reason]);
    check(`ES-${name}-confidence`, typeof s.confidence === 'number' && s.confidence >= 0 && s.confidence <= 1, String(s.confidence));
  }
  eq('ES-fence', sniff({ data: `Script ran and returned:\n\`\`\`json\n${JQL}\n\`\`\`\n` }).reason, 'fence');
  eq('ES-pdf-string', sniff({ data: '%PDF-1.7\n...' }).engine, 'binary');
  eq('ES-fence-figma-nodes', [sniff({ data: `Saved nodes:\n\`\`\`json\n${REST}\n\`\`\`\n` }).engine, sniff({ data: `Saved nodes:\n\`\`\`json\n${REST}\n\`\`\`\n` }).reason], ['figma-nodes', 'fence']);
  eq('ES-hint-not-read', sniff({ data: JQL, hint: { variables: VARS, filename: 'K1-1-2.nodes.json' } }).engine, 'json');
}

// EC — compress, one row per engine and per guard
function ecRows() {
  const spillDir = '/spill/root';
  const out = {};
  {
    const r = compress({ data: JQL }, { ...O, spillDir });
    out.jql = r;
    eq('EC-jql', [r.v, r.engine, r.decision], [1, 'json', 'compressed']);
    const rows = (r.parts || []).filter((p) => p.kind === 'rows');
    check('EC-jql-rows-part', rows.length >= 1 && rows.every((p) => /^slim-rows-[0-9a-f]{16}\.json$/.test(p.suggestedName) && r.text.includes(`<<full=${spillDir}/${p.suggestedName} `)), JSON.stringify((r.parts || []).map((p) => p.suggestedName)));
    check('EC-jql-rows-payload', rows.every((p) => Array.isArray(JSON.parse(p.payload))), 'a rows part is not a JSON array');
    check('EC-jql-spill', r.spill && r.spill.kind === 'original' && r.spill.payload === JQL && /^slim-original-[0-9a-f]{16}\.json$/.test(r.spill.suggestedName), JSON.stringify(r.spill && r.spill.suggestedName));
    eq('EC-jql-stats', [r.stats.bytesIn, r.stats.bytesOut, r.stats.pct], [bytes(JQL), bytes(r.text), Math.round((1 - bytes(r.text) / bytes(JQL)) * 1000) / 10]);
  }
  {
    const r = compress({ data: JSONL }, O);
    eq('EC-jsonl', [r.engine, r.decision], ['jsonl', 'compressed']);
  }
  {
    const r = compress({ data: APPLOG }, O);
    out.log = r;
    eq('EC-log', [r.engine, r.decision], ['log', 'compressed']);
    const errors = APPLOG.split('\n').filter((l) => / ERROR /.test(l));
    check('EC-log-errors-kept', errors.length >= 5 && errors.every((l) => r.text.includes(l)), `${errors.length} errors`);
    const trace = APPLOG.split('\n').filter((l) => l.startsWith('java.lang.') || l.startsWith('\tat '));
    check('EC-log-trace-kept', trace.length === 9 && trace.every((l) => r.text.includes(l)), `${trace.length} trace lines`);
    check('EC-log-dedupe', / ×\d+$/m.test(r.text), 'no ×N survivor marker');
  }
  {
    // A log with no line worth keeping passes through whole; a cut of DEBUG lines is never silent.
    const ts = (i) => `2026-10-19 10:${String(Math.floor(i / 60)).padStart(2, '0')}:${String(i % 60).padStart(2, '0')}`;
    const lines = (f) => Array.from({ length: 120 }, (_, i) => f(i)).join('\n');
    const debug = (i) => `${ts(i)} [DEBUG] band.picker - refresh tick ${i} for session s-${i % 7}`;
    const DEBUGLOG = lines(debug);
    const INFOLOG = lines((i) => `${ts(i)} [INFO] sync.job - processed item ${i} of the catalogue`);
    for (const [k, t] of [['debug', DEBUGLOG], ['info', INFOLOG]]) {
      const r = compress({ data: t }, O);
      eq(`EC-log-no-signal-${k}`, [r.engine, r.decision, r.reason, r.text === t], ['log', 'passthrough', 'no-signal', true]);
    }
    eq('EC-log-no-signal-json-route', (({ decision, reason }) => [decision, reason])(compress({ data: INFOLOG }, { ...O, engine: 'json' })), ['passthrough', 'non-json']);
    const oneWarn = compress({ data: lines((i) => (i === 60 ? `${ts(i)} [WARN] band.picker - slow refresh ${i}ms` : debug(i))) }, O);
    eq('EC-log-trailer-debug', [oneWarn.decision, oneWarn.text.split('\n').pop()], ['compressed', '[113 lines omitted]']);
    const mixed = lines((i) => (i === 60 ? `${ts(i)} [ERROR] sync.job - item ${i} rejected by the remote`
      : i % 2 ? `${ts(i)} [INFO] sync.job - processed item ${i} of the catalogue` : `${ts(i)} [DEBUG] sync.job - refresh tick ${i} for session s-${i % 7}`));
    const partial = compress({ data: mixed }, O);
    eq('EC-log-trailer-partial', [partial.decision, partial.text.split('\n').pop()], ['compressed', '[113 lines omitted: 56 INFO, 57 other]']);
    const jMixed = compress({ data: mixed }, { ...O, engine: 'json' });
    eq('EC-log-json-route-trailer', [jMixed.engine, jMixed.decision, jMixed.text.split('\n').pop()], ['log', 'compressed', '[113 lines omitted: 56 INFO, 57 other]']);
  }
  {
    const r = compress({ data: fx('figma-design-context.jsx') }, { ...O, spillDir });
    eq('EC-figma', [r.engine, r.decision], ['figma', 'compressed']);
    const ids = (r.parts || []).filter((p) => p.kind === 'ids');
    check('EC-figma-ids-part', ids.length === 1 && /^slim-ids-[0-9a-f]{16}\.json$/.test(ids[0].suggestedName) && r.text.includes(`ids=${spillDir}/${ids[0].suggestedName}`), JSON.stringify(r.parts));
    check('EC-figma-header', r.text.startsWith('<<slim-jsx>> '), r.text.slice(0, 40));
  }
  {
    const r = compress({ data: PAGE }, O);
    out.page = r;
    eq('EC-html', [r.engine, r.decision], ['html', 'compressed']);
    const hrefs = new Set();
    for (const m of PAGE.matchAll(/<a [^>]*href="([^"]+)"/g)) hrefs.add(m[1]);
    const srcs = [...PAGE.matchAll(/<script [^>]*src="([^"]+)"/g)].map((m) => m[1]);
    check('EC-html-title', r.text.startsWith('# Northwind Ceramics — Spring Catalogue\n'), r.text.slice(0, 60));
    check('EC-html-links', r.text.includes(`\nlinks (${hrefs.size}):\n`), `want links (${hrefs.size})`);
    check('EC-html-scripts', srcs.length === 6 && r.text.includes(`\nscripts (6):\n${srcs.map((s) => `- ${s}`).join('\n')}`), srcs.join(' '));
    check('EC-html-dropped', !r.text.includes('<style') && !r.text.includes('SENTINEL-STYLE-9Q') && !r.text.includes('SENTINEL-SCRIPT-4K') && !r.text.includes('<svg'), 'inline style/script/svg survived');
    check('EC-html-60pct', r.stats.pct >= 60, String(r.stats.pct));
  }
  {
    const r = compress({ data: GREP }, { ...O, engines: ['text'] });
    out.grep = r;
    const lines = GREP.split('\n');
    eq('EC-grep', [r.engine, r.decision], ['text', 'compressed']);
    check('EC-grep-marker', / of 3,000 lines hidden \(/.test(r.text), r.text.slice(0, 120));
    check('EC-grep-ends', r.text.startsWith(`${lines[0]}\n`) && r.text.endsWith(`\n${lines[lines.length - 1]}`), 'first/last line not verbatim');
    eq('EC-grep-window', [r.window.lines_total, r.window.lines_total - r.window.lines_hidden < 3000], [3000, true]);
  }
  {
    eq('EC-test-output-default', [compress({ data: TESTOUT }, O).decision, compress({ data: TESTOUT }, O).reason], ['passthrough', 'plain-gate']);
    const r = compress({ data: TESTOUT }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    const lines = TESTOUT.split('\n');
    check('EC-test-output-window', r.decision === 'compressed' && r.engine === 'text' && r.text.startsWith(lines.slice(0, 3).join('\n')) && r.text.endsWith(lines.slice(-4).join('\n')), r.text.slice(-200));
    check('EC-test-output-lines-verbatim', r.text.split('\n').filter((l) => !l.startsWith('[slim: ')).every((l) => lines.includes(l)), 'a line was rewritten');
  }
  {
    const r = compress({ data: `header\n${'x'.repeat(50000)}\ntail` }, { ...O, engine: 'text', plainBytes: 8192, budgetBytes: 12288 });
    check('EC-giant-middle-line', r.decision === 'compressed' && bytes(r.text) > 6144 && bytes(r.text) <= 12288 && / B hidden\]/.test(r.text), `${bytes(r.text)} ${r.text.slice(0, 80)}`);
  }
  {
    const r = compress({ data: DIFF }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    const lines = DIFF.split('\n');
    check('EC-diff-window-only', r.engine === 'text' && r.text.split('\n').filter((l) => !l.startsWith('[slim: ')).every((l) => lines.includes(l)), r.engine);
  }
  {
    const css = Array.from({ length: 1500 }, (_, i) => `.c${i}{color:#${(i * 7919 % 0xffffff).toString(16).padStart(6, '0')};margin:${i % 9}px}`).join('');
    const ctx = Array.from({ length: 30 }, (_, i) => ` {%- comment -%} line ${i} {%- endcomment -%}`);
    const head = ['diff --git a/snippets/@critical-css.liquid b/snippets/@critical-css.liquid', 'index 1111111..2222222 100644', '--- a/snippets/@critical-css.liquid', '+++ b/snippets/@critical-css.liquid', '@@ -1,61 +1,61 @@'];
    const d = [...head, ...ctx, `-<style>${css}</style>`, `+<style>${css.replace('.c700{color:', '.c700{colour:')}</style>`, ...ctx, '\\ No newline at end of file'].join('\n');
    const r = compress({ data: d }, O);
    const rl = r.text.split('\n');
    const minus = rl.find((l) => l.startsWith('-['));
    const plus = rl.find((l) => l.startsWith('+['));
    check('EC-diff-long-pair-windowed', r.engine === 'text' && r.decision === 'compressed' && bytes(r.text) <= 12288 && !/ lines hidden/.test(r.text)
      && /^-\[slim: [\d,]+ B hidden\].*\.c700\{color:.*\[slim: [\d,]+ B hidden\]$/.test(minus) && /^\+\[slim: [\d,]+ B hidden\].*\.c700\{colour:.*\[slim: [\d,]+ B hidden\]$/.test(plus), r.text.slice(0, 300));
    check('EC-diff-long-pair-headers', head.every((h) => rl.includes(h)) && ctx.every((c) => rl.includes(c)), 'a header or context line is missing');
    const oldL = `-<style>${css}</style>`;
    const newL = `+<style>${css.replace('.c700{color:', '.c700{colour:')}</style>`;
    for (const [name, body] of [['extra-removed', ['-{% comment %}old{% endcomment %}', oldL, newL]], ['extra-added', [oldL, '+{% comment %}new{% endcomment %}', newL]]]) {
      const x = compress({ data: [...head, ...ctx, ...body, ...ctx].join('\n') }, O);
      check(`EC-diff-long-pair-${name}`, x.decision === 'compressed' && bytes(x.text) <= 12288 && x.text.includes('.c700{color:') && x.text.includes('.c700{colour:')
        && x.text.includes('{% comment %}'), x.text.slice(0, 300));
    }
  }
  {
    const hunks = Array.from({ length: 20 }, (_, h) => [`@@ -${h * 50 + 1},41 +${h * 50 + 1},41 @@ section ${h}`,
      ...Array.from({ length: 20 }, (_, i) => `   {%- assign ctx_${h}_${i} = settings.block_${i} | default: 'value' -%}`),
      `-  {%- render 'card', size: ${h} -%}`, `+  {%- render 'card', size: ${h + 1} -%}`,
      ...Array.from({ length: 20 }, (_, i) => `   {%- assign tail_${h}_${i} = settings.block_${i} | default: 'value' -%}`)]).flat();
    const d = ['diff --git a/sections/main.liquid b/sections/main.liquid', '--- a/sections/main.liquid', '+++ b/sections/main.liquid', ...hunks].join('\n');
    const r = compress({ data: d }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    const rl = r.text.split('\n');
    const changed = d.split('\n').filter((l) => /^[-+] /.test(l) || l.startsWith('@@'));
    check('EC-diff-multi-hunk-changes-kept', r.decision === 'compressed' && bytes(r.text) <= 8192 && changed.every((l) => rl.includes(l)) && / of [\d,]+ lines hidden \([\d,]+ B\)\]/.test(r.text), `${bytes(r.text)} ${r.text.slice(0, 200)}`);
    eq('EC-diff-hunks-context-only', r.meta, { hunks: [], headers: null });
    const two = `${d}\n${d.replaceAll('main', 'my page')}`;
    const small = compress({ data: two }, { ...O, plainBytes: 1024, budgetBytes: 1024 });
    const gone = two.split('\n').map((l, i) => [l, i + 1]).filter(([l]) => /^[-+]  /.test(l));
    check('EC-diff-hunks-named', small.meta.hunks.map((h) => h.file).join() === 'sections/main.liquid,sections/my page.liquid'
      && small.meta.hunks.every((h) => h.hunks > 0 && h.hunks <= 20 && [h.from, h.to].every((n) => gone.some(([, k]) => k === n))), JSON.stringify(small.meta));
    check('EC-diff-multi-hunk-verbatim', rl.filter((l) => !l.startsWith('[slim: ')).every((l) => d.split('\n').includes(l)), 'a line was rewritten');
  }
  {
    // What went is told apart where the prefix column or the @@ counts are missing. `want`: the hidden
    // changed lines; each must sit in the span of its own file, and nothing else is called a header.
    const win = (lines, budget = 4096) => compress({ data: lines.join('\n') }, { ...O, engine: 'text', plainBytes: budget, budgetBytes: budget });
    const hiddenOf = (lines, r) => {
      const gone = [];
      let i = 0;
      for (const l of r.text.split('\n')) {
        const m = /^\[slim: ([\d,]+) of [\d,]+ lines hidden/.exec(l);
        if (!m) { i++; continue; }
        for (let k = Number(m[1].replace(/,/g, '')); k--; i++) gone.push(i);
      }
      return gone;
    };
    const told = (id, lines, changed, fileOf, hunks) => {
      const r = win(lines);
      const gone = hiddenOf(lines, r).filter((i) => changed(lines[i]));
      const at = (i) => r.meta.hunks.filter((h) => i + 1 >= h.from && i + 1 <= h.to).map((h) => h.file).join();
      check(id, gone.length > 0 && r.meta.headers === null && gone.every((i) => (fileOf ? at(i) === fileOf(lines[i]) : at(i))) && r.meta.hunks.every((h) => hunks(h.hunks)),
        `${gone.length} ${JSON.stringify(r.meta)}`);
    };
    const head = (f) => [`diff --git a/${f}.js b/${f}.js`, 'index 1111111..2222222 100644', `--- a/${f}.js`, `+++ b/${f}.js`];
    const hunk = (f, body, pad) => Array.from({ length: 25 }, (_, h) => [`@@ -${h * 20 + 1},7 +${h * 20 + 1},7 @@`,
      ...[0, 1, 2].map((i) => `${pad}const keep_${f}_${h}_${i} = compute(oldArg);`), ...body(f, h), ...[3, 4, 5].map((i) => `${pad}const keep_${f}_${h}_${i} = compute(oldArg);`)]).flat();
    const all = (body, pad) => ['f0', 'f1', 'f2', 'f3'].flatMap((f) => [...head(f), ...hunk(f, body, pad)]);
    const nameOf = (l) => `${/\b(f\d)_/.exec(l)[1]}.js`;
    const words = (pad) => all((f, h) => [`${pad}const ${f}_${h} = compute([-oldArg-]{+newArg+});`], pad);
    const plain = all((f, h) => [`-  const ${f}_${h} = compute(oldArg);`, `+  const ${f}_${h} = compute(newArg);`], '   ');
    const some = (n) => n > 0;
    for (const [name, pad] of [['indented', '    '], ['unindented', '']]) told(`EC-diff-word-${name}`, words(pad), (l) => l.includes('{+'), nameOf, some);
    told('EC-diff-word-yaml', all((f, h) => [`  ${f}_${h}: [-a-]{+b+}`, '- name: keep'], '- '), (l) => l.includes('{+'), nameOf, some);
    told('EC-diff-word-porcelain', all((f, h) => [` const ${f}_${h} = `, '-old', '+new', '~'], ' ').flatMap((l) => (/^ const keep/.test(l) ? [l, '~'] : [l])), (l) => /^[+-](old|new)$/.test(l), null, some);
    told('EC-diff-no-hunk-lines', plain.filter((l) => /^[+-]/.test(l)), (l) => /^[+-] /.test(l), nameOf, (n) => n === 0);
    told('EC-diff-no-context', plain.filter((l) => /^[-+@]/.test(l)), (l) => /^[+-] /.test(l), nameOf, some);
    // Cut mid-hunk: the first hunk's rest has no header above it.
    const cut = [...Array.from({ length: 200 }, (_, i) => `+  const cut_${i} = compute(newArg);`), ...head('f9'), '@@ -1 +1 @@', '-a', '+b'];
    told('EC-diff-cut-mid-hunk', cut, (l) => l.startsWith('+  '), () => 'the diff', (n) => n === 1);
    // A regex that looks like a word-diff mark in the context of a plain diff is context.
    const regex = ['f0', 'f1'].flatMap((f) => [...head(f), ...Array.from({ length: 12 }, (_, h) => [`@@ -${h * 9 + 1},7 +${h * 9 + 1},7 @@`,
      ...[0, 1, 2, 3, 4, 5].map((i) => `   const slug_${f}_${h}_${i} = /^[a-z][-a-z0-9-]*$/.test(value);`), '-  a', '+  b'].flat()).flat()]);
    eq('EC-diff-regex-is-no-word-mark', win(regex).meta, { hunks: [], headers: null });

    // The path of every header form, spaces and CRLF included.
    const body = (n) => ['@@ -0,0 +1,120 @@', ...Array.from({ length: 120 }, (_, i) => `+line ${n} ${i} of the added text`)];
    const forms = {
      'dir-b': [['diff --git a/lib b/x.js b/lib b/x.js', '--- a/lib b/x.js\t', '+++ b/lib b/x.js\t'], 'lib b/x.js'],
      'no-prefix': [['diff --git my dir/a file.js my dir/a file.js', '--- my dir/a file.js\t', '+++ my dir/a file.js\t'], 'my dir/a file.js'],
      combined: [['diff --cc my dir/a file.js', 'index 1,2..3', '--- a/my dir/a file.js', '+++ b/my dir/a file.js'], 'my dir/a file.js'],
      rename: [['diff --git a/my dir/a file.js b/my dir/new file.js', 'similarity index 85%', 'rename from my dir/a file.js', 'rename to my dir/new file.js', '--- a/my dir/a file.js', '+++ b/my dir/new file.js'], 'my dir/new file.js'],
      mnemonic: [['diff --git i/src/a.js w/src/a.js', '--- i/src/a.js', '+++ w/src/a.js'], 'src/a.js'],
      deleted: [['diff --git a/src/a b.js b/src/a b.js', 'deleted file mode 100644', '--- a/src/a b.js', '+++ /dev/null'], 'src/a b.js'],
      'no-diff-line': [['--- a/src/a b.js', '+++ b/src/a b.js'], 'src/a b.js'],
    };
    for (const [name, [header, want]] of Object.entries(forms)) {
      for (const eol of ['', '\r']) {
        const lines = [...head('first'), ...body(1), ...header, ...body(2), ...head('last'), ...body(3)].map((l) => l + eol);
        eq(`EC-diff-name-${name}${eol && '-crlf'}`, win(lines, 1500).meta.hunks.map((h) => h.file), ['first.js', want, 'last.js']);
      }
    }
  }
  {
    const d = ['diff --git a/x b/x', '--- a/x', '+++ b/x', '@@ -1 +1 @@', `-${'a'.repeat(3000)}`, `+${'a'.repeat(3000)}b`].join('\n');
    eq('EC-diff-under-budget', [compress({ data: d }, O).decision, compress({ data: d }, O).text === d], ['passthrough', true]);
  }
  {
    const hdr = (n) => ['diff --git a/x b/x', 'index 1..2 100644', '--- a/x', '+++ b/x', `@@ -1,${n} +1,${n} @@`];
    const ctx = (t, n) => Array.from({ length: n }, (_, i) => `   {%- assign ctx_${t}_${i} = settings.block_${i} | default: 'some value here' -%}`);
    const pairs = (t, n) => Array.from({ length: n }, (_, i) => [`-  {%- render 'card-${t}', size: ${i}, style: 'old' -%}`, `+  {%- render 'card-${t}', size: ${i}, style: 'new' -%}`]).flat();
    const num = (m, re) => Number(m.match(re)[1].replace(/,/g, ''));
    for (const [name, d] of [['short-pairs', `${[...hdr(960), ...ctx('a', 30), ...pairs('x', 900), ...ctx('b', 30)].join('\n')}\n`],
      ['swallowed-run', [...hdr(1000), ...ctx('a', 30), ...pairs('x', 450), ...ctx('m', 40), ...pairs('y', 450), ...ctx('b', 30)].join('\n')]]) {
      const r = compress({ data: d }, O);
      const total = d.split('\n').length;
      const rl = r.text.split('\n');
      const marks = rl.filter((l) => / lines hidden \(/.test(l));
      const vis = rl.filter((l) => !l.startsWith('[slim: '));
      const hidden = marks.reduce((n, m) => n + num(m, /^\[slim: ([\d,]+) of/), 0);
      const hiddenB = marks.reduce((n, m) => n + num(m, /\(([\d,]+) B\)\]$/), 0);
      eq(`EC-diff-fallback-counts-${name}`, [r.decision, marks.length, marks.every((m) => num(m, / of ([\d,]+) lines/) === total), hidden + vis.length,
        hiddenB + bytes(vis.join('\n')) + 1, r.window.lines_total, r.window.lines_hidden, r.window.bytes_hidden], ['compressed', 3, true, total, bytes(d) + 1, total, hidden, hiddenB]);
    }
  }
  {
    // Every marker names the original total; markers plus visible lines add up to the input, and window agrees.
    const num = (m, re) => Number(m.match(re)[1].replace(/,/g, ''));
    const acct = (d, r) => {
      const rl = r.text.split('\n');
      const marks = rl.filter((l) => / lines hidden \(/.test(l));
      const vis = rl.filter((l) => !l.startsWith('[slim: '));
      const hidden = marks.reduce((n, m) => n + num(m, /^\[slim: ([\d,]+) of/), 0);
      const hiddenB = marks.reduce((n, m) => n + num(m, /\(([\d,]+) B\)\]$/), 0);
      const total = d.split('\n').length;
      return marks.every((m) => num(m, / of ([\d,]+) lines/) === total) && hidden + vis.length === total && hiddenB + bytes(vis.join('\n')) + 1 === bytes(d) + 1
        && r.window.lines_total === total && r.window.lines_hidden === hidden && r.window.bytes_hidden === hiddenB;
    };
    const fileHead = (f) => [`diff --git a/sections/file-${f}.liquid b/sections/file-${f}.liquid`, `index ${'1'.repeat(7)}..${'2'.repeat(7)} 100644`, `--- a/sections/file-${f}.liquid`, `+++ b/sections/file-${f}.liquid`];
    const logP = (n, ctxN, bodyN = 1) => Array.from({ length: n }, (_, c) => [
      `commit ${String(c).padStart(4, '0')}${'a'.repeat(36)}`, 'Author: Dev <dev@example.com>', `Date:   Mon Nov ${(c % 28) + 1} 10:00:00 2026 +0200`, '',
      `    fix(theme): subject number ${c}`, '', ...Array.from({ length: bodyN }, (_, i) => `    Body line ${i} of commit ${c}.`), '',
      ...fileHead(c), `@@ -1,${2 * ctxN + 1} +1,${2 * ctxN + 1} @@`,
      ...Array.from({ length: ctxN }, (_, i) => `   {%- assign a_${c}_${i} = settings.block_${i} -%}`), `-  {%- render 'card', size: ${c} -%}`, `+  {%- render 'card', size: ${c + 1} -%}`,
      ...Array.from({ length: ctxN }, (_, i) => `   {%- assign b_${c}_${i} = settings.block_${i} -%}`), '',
    ].join('\n')).join('\n');
    // git log -p: a commit header and its indented message after a file's last hunk are prose, never context.
    // The message runs outweigh the context runs, so a classifier that read them as context hid them first.
    const lp = logP(10, 6, 8);
    const r = compress({ data: lp }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    const rl = r.text.split('\n');
    const keep = lp.split('\n').filter((l) => /^(commit |Author: |Date: |    \S|diff --git |index |--- |\+\+\+ |@@ |[-+]  )/.test(l));
    check('EC-diff-log-p-messages-kept', r.decision === 'compressed' && bytes(r.text) <= 8192 && keep.every((l) => rl.includes(l)) && /lines hidden/.test(r.text),
      `${bytes(r.text)} ${keep.filter((l) => !rl.includes(l)).slice(0, 3).join(' | ')}`);
    check('EC-diff-log-p-accounting', acct(lp, r), JSON.stringify(r.window));
    // Too big for headers plus changed lines: every commit line and subject stays, then a prefix of the
    // files, then changed lines from the head and the tail; the output never passes the budget.
    const prefix = (d, rl, re) => { const all = d.split('\n').filter((l) => re.test(l)); const k = all.filter((l) => rl.includes(l)); return k.length > 0 && k.every((l, i) => l === all[i]) ? k.length : 0; };
    const tight = logP(30, 2);
    const r2 = compress({ data: tight }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    const rl2 = r2.text.split('\n');
    check('EC-diff-log-p-tight', r2.decision === 'compressed' && bytes(r2.text) <= 8192 && tight.split('\n').filter((l) => /^(commit |    fix)/.test(l)).every((l) => rl2.includes(l))
      && prefix(tight, rl2, /^diff --git /) >= 10 && rl2.includes("+  {%- render 'card', size: 1 -%}") && rl2.includes("+  {%- render 'card', size: 30 -%}")
      && acct(tight, r2), `${bytes(r2.text)} ${JSON.stringify(r2.window)}`);
    // Real-length paths and subjects: file headers for a few commits alone fill 4 KB, the commits still show.
    const longP = (c, f) => `plugins/slim/scripts/engines/some-long-module-name-${c}-${f}.cjs`;
    const real = Array.from({ length: 8 }, (_, c) => [`commit ${String(c).padStart(4, '0')}${'b'.repeat(36)}`, 'Author: Dev <dev@example.com>', 'Date:   Thu Nov 5 20:27:44 2026 +0200', '',
      `    fix(slim): commit ${c} ${'explains at length what it changed and why it matters to the window '.repeat(3)}`, '',
      ...Array.from({ length: 3 }, (_, f) => [`diff --git a/${longP(c, f)} b/${longP(c, f)}`, 'index 1111111111..2222222222 100644', `--- a/${longP(c, f)}`, `+++ b/${longP(c, f)}`, '@@ -10,7 +10,7 @@ function x() {',
        ...Array.from({ length: 3 }, (_, i) => `   const keep_${i} = ${i};`), `-  old(${c}, ${f});`, `+  new(${c}, ${f});`, ...Array.from({ length: 3 }, (_, i) => `   const tail_${i} = ${i};`)]).flat(), ''].join('\n')).join('\n');
    const r3 = compress({ data: real }, { ...O, plainBytes: 4096, budgetBytes: 4096 });
    const rl3 = r3.text.split('\n');
    check('EC-diff-log-p-real-paths', r3.decision === 'compressed' && bytes(r3.text) <= 4096 && real.split('\n').filter((l) => /^(commit |    fix)/.test(l)).every((l) => rl3.includes(l))
      && rl3[0] === real.split('\n')[0] && prefix(real, rl3, /^diff --git /) >= 1 && acct(real, r3), `${bytes(r3.text)} ${JSON.stringify(r3.window)}`);
    // A 40-file diff at the persisted 4,096 B budget: the `diff` lines of the first files, changed lines of the
    // first and last file, never over budget; with room every file header and changed line stays.
    const files = Array.from({ length: 40 }, (_, f) => [`diff --git a/sections/file-${f}.liquid b/sections/file-${f}.liquid`, `index ${'1'.repeat(7)}..${'2'.repeat(7)} 100644`,
      `--- a/sections/file-${f}.liquid`, `+++ b/sections/file-${f}.liquid`, '@@ -1,5 +1,5 @@', ' ctx one', ' ctx two', `-old ${f}`, `+new ${f}`, ' ctx three'].join('\n')).join('\n');
    const diffs = files.split('\n').filter((l) => l.startsWith('diff --git '));
    for (const [budget, minFiles] of [[4096, 24], [6144, 40]]) {
      const r = compress({ data: files }, { ...O, plainBytes: budget, budgetBytes: budget });
      const rl = r.text.split('\n');
      const marks = rl.filter((l) => / lines hidden \(/.test(l));
      const vis = rl.filter((l) => !l.startsWith('[slim: '));
      const kept = diffs.filter((l) => rl.includes(l));
      eq(`EC-diff-40-files-${budget}`, [r.decision, bytes(r.text) <= budget, kept.length >= minFiles && kept.every((l, i) => l === diffs[i]), rl.includes('+new 0') && rl.includes('+new 39'),
        vis.every((l) => files.split('\n').includes(l)), marks.reduce((n, m) => n + num(m, /^\[slim: ([\d,]+) of/), 0) + vis.length, r.window.bytes_hidden + bytes(vis.join('\n')) + 1],
      ['compressed', true, true, true, true, 400, bytes(files) + 1]);
    }
    const r8 = compress({ data: files }, { ...O, plainBytes: 8192, budgetBytes: 8192 });
    check('EC-diff-40-files-8192', bytes(r8.text) <= 8192 && diffs.every((l) => r8.text.split('\n').includes(l)) && files.split('\n').filter((l) => /^[-+](old|new) /.test(l)).every((l) => r8.text.split('\n').includes(l)), `${bytes(r8.text)}`);
    // File headers that alone overflow the budget: a window, never the input back or an output over budget.
    const renP = (f) => `src/components/very/long/path/name/for-file-${String(f).padStart(3, '0')}`;
    for (const [nf, budget] of [[40, 4096], [400, 4096], [400, 12288]]) {
      const ren = Array.from({ length: nf }, (_, f) => [`diff --git a/${renP(f)}-x.liquid b/${renP(f)}-y.liquid`, 'similarity index 90%', `rename from ${renP(f)}-x.liquid`, `rename to ${renP(f)}-y.liquid`,
        'index 1111111..2222222 100644', `--- a/${renP(f)}-x.liquid`, `+++ b/${renP(f)}-y.liquid`, '@@ -1,3 +1,3 @@', ' a', `-old ${f}`, `+new ${f}`, ' b'].join('\n')).join('\n');
      const r = compress({ data: ren }, { ...O, plainBytes: budget, budgetBytes: budget });
      check(`EC-diff-${nf}-renames-${budget}`, r.decision === 'compressed' && bytes(r.text) <= budget && r.window.lines_hidden > 0 && r.text.startsWith(`diff --git a/${renP(0)}`) && acct(ren, r), `${bytes(r.text)} ${JSON.stringify(r.window)}`);
    }
  }
  {
    // Omitted counts mean 1; a no-newline note and a zero-count side close the hunk on time.
    const commits = Array.from({ length: 20 }, (_, c) => [`commit ${String(c).padStart(40, '0')}`, '', `    subject ${c}: keep this message line`, `    second message line of ${c}`, '',
      `diff --git a/a${c} b/a${c}`, `--- a/a${c}`, `+++ b/a${c}`, `@@ -${c + 1} +${c + 1} @@ section`, `-old ${c}`, `+new ${c}`, '\\ No newline at end of file',
      `diff --git a/n${c} b/n${c}`, 'new file mode 100644', '--- /dev/null', `+++ b/n${c}`, '@@ -0,0 +1 @@', `+fresh ${c}`, ''].join('\n')).join('\n');
    const r = compress({ data: commits }, { ...O, plainBytes: 4096, budgetBytes: 4096 });
    const rl = r.text.split('\n');
    const vis = rl.filter((l) => !l.startsWith('[slim: '));
    // A hunk left open would read the next commit line as hunk body, ranked below every commit.
    const shown = Array.from({ length: 20 }, (_, c) => c).filter((c) => rl.includes(`commit ${String(c).padStart(40, '0')}`) && rl.includes(`    subject ${c}: keep this message line`));
    check('EC-diff-omitted-counts', r.decision === 'compressed' && bytes(r.text) <= 4096 && vis.every((l) => commits.split('\n').includes(l))
      && shown.length === 20 && rl.includes('diff --git a/a0 b/a0') && rl.includes('\\ No newline at end of file'), `${bytes(r.text)} ${shown}`);
  }
  {
    // Context lines that read like a commit message are still context inside their hunk's counts.
    const ctx = (t, n) => Array.from({ length: n }, (_, i) => `    ${t} line ${i} reads like an indented commit message body`);
    const d = ['diff --git a/NOTES.md b/NOTES.md', 'index 1..2 100644', '--- a/NOTES.md', '+++ b/NOTES.md', '@@ -1,121 +1,121 @@',
      ...ctx('before', 60).map((l) => ` ${l}`), '-    fix(slim): old subject', '+    fix(slim): new subject', ...ctx('after', 60).map((l) => ` ${l}`)].join('\n');
    const r = compress({ data: d }, { ...O, plainBytes: 4096, budgetBytes: 4096 });
    const marks = r.text.split('\n').filter((l) => / lines hidden \(/.test(l));
    eq('EC-diff-context-like-commit-text', [r.decision, marks.map((m) => m.match(/^\[slim: (\d+) of/)[1]), r.text.includes('-    fix(slim): old subject\n+    fix(slim): new subject')],
      ['compressed', ['60'], true]);
  }
  {
    // A combined diff: @@@ counts per parent, a two-column prefix, context hidden, changes kept.
    const d = ['diff --git a/a.js b/a.js', '--- a/a.js', '+++ b/a.js', '@@ -1 +1 @@', '-a', '+b', 'diff --cc cart.js', 'index 1,2..3', '@@@ -1,81 -1,81 +1,82 @@@',
      ...Array.from({ length: 40 }, (_, i) => `  const keep_${i} = settings.cart_${i} || 'fallback value';`), ' -const a = 1;', '+ const a = 2;', '++const b = 3;',
      ...Array.from({ length: 40 }, (_, i) => `  const tail_${i} = settings.cart_${i} || 'fallback value';`), 'commit after the hunk closes'].join('\n');
    const r = compress({ data: d }, { ...O, plainBytes: 2048, budgetBytes: 2048 });
    const marks = r.text.split('\n').filter((l) => / lines hidden \(/.test(l));
    eq('EC-diff-combined', [r.decision, marks.map((m) => m.match(/^\[slim: (\d+) of/)[1]), [' -const a = 1;', '+ const a = 2;', '++const b = 3;', 'commit after the hunk closes', 'diff --cc cart.js'].every((l) => r.text.split('\n').includes(l))],
      ['compressed', ['40', '40'], true]);
  }
  {
    const env = JSON.stringify({ isError: true, content: [{ type: 'text', text: JQL }] });
    const r = compress({ data: env }, O);
    eq('EC-error-shape', [r.decision, r.reason], ['passthrough', 'error-shape']);
  }
  {
    const r = compress({ data: ORDERS }, O);
    check('EC-orders-sentinel', r.decision === 'compressed' && !r.text.includes('SENTINEL-ORDER-0217') && r.spill.payload.includes('SENTINEL-ORDER-0217'), r.decision);
  }
  {
    const r = compress({ data: ADF }, O);
    check('EC-adf', r.engine === 'adf' && r.decision === 'compressed' && r.text.startsWith('**Paragraph 0 of the technical approach.**'), r.text.slice(0, 60));
  }
  {
    const r = compress({ data: JQL }, { ...O, engines: ['html'] });
    eq('EC-allow-list', [r.decision, r.reason, r.text === JQL], ['passthrough', 'engine-not-allowed', true]);
    const f = compress({ data: GREP }, { ...O, engine: 'text', plainBytes: 8192, budgetBytes: 4096 });
    check('EC-forced-engine', f.engine === 'text' && bytes(f.text) <= 4096, `${f.engine} ${bytes(f.text)}`);
    const b = compress({ data: JQL }, { maxMs: -1 });
    eq('EC-budget-expired', [b.decision, b.reason], ['passthrough', 'budget-exceeded']);
    // Every engine honours an expired budget, not only json.
    for (const [name, data, o] of [['html', PAGE], ['log', APPLOG], ['figma', fx('figma-design-context.jsx')], ['figma-nodes', REST], ['jsonl', JSONL], ['adf', ADF], ['text', TESTOUT, { plainBytes: 8192 }]]) {
      const x = compress({ data }, { maxMs: -1, ...(o || {}) });
      eq(`EC-budget-expired-${name}`, [x.engine, x.decision, x.reason, x.text === data], [name, 'passthrough', 'budget-exceeded', true]);
    }
    // Unclosed tags cost one bounded scan per `<`: 160 KB of `x<y ` finishes well inside a second.
    const flood = `<!doctype html><html><body>${'x<y '.repeat(40000)}${'<a x="'.repeat(20000)}`;
    const t0 = Date.now();
    const h = compress({ data: flood }, { maxMs: 0 });
    check('EC-html-linear', Date.now() - t0 < 1500 && h.engine === 'html', `${Date.now() - t0} ms ${h.engine} ${h.decision}`);
  }
  return out;
}
const EC = ecRows();

// EW — the text window's hint.focus: the section a question names is kept when head and tail would hide it.
{
  const L = [];
  for (let s = 0; s < 60; s++) {
    L.push(`## Section ${s}: ${s === 23 ? 'Rate limits and quotas' : s === 0 ? 'Introduction' : `General topic ${s}`}`);
    for (let i = 0; i < 22; i++) L.push(s === 23 ? `Requests per minute for tier ${i} are capped by the rate limiter at ${i * 100}.` : `Paragraph ${s}.${i} lorem ipsum dolor sit amet.`);
  }
  const DOC = L.join('\n');
  const opt = { ...O, engine: 'text', plainBytes: 8192, budgetBytes: 12288 };
  const plain = compress({ data: DOC }, opt);
  const f = compress({ data: DOC, hint: { focus: 'What are the rate limits per tier?' } }, opt);
  check('EW-plain-hides-section', plain.decision === 'compressed' && !plain.text.includes('Rate limits and quotas'), plain.text.slice(0, 80));
  check('EW-focus-keeps-section', f.decision === 'compressed' && f.text.includes('## Section 23: Rate limits and quotas') && f.text.includes('tier 21 are capped'), f.text.slice(0, 80));
  check('EW-focus-budget', bytes(f.text) <= 12288, String(bytes(f.text)));
  check('EW-focus-head-tail', f.text.startsWith(L[0]) && f.text.endsWith(L[L.length - 1]), f.text.slice(-80));
  const marks = f.text.split('\n').filter((l) => l.startsWith('[slim: '));
  const hid = marks.reduce((n, m) => n + Number(m.match(/^\[slim: ([\d,]+) of/)[1].replace(/,/g, '')), 0);
  eq('EW-focus-counts', [marks.length, hid, f.window.lines_hidden, f.text.split('\n').length - marks.length + hid], [2, hid, hid, L.length]);
  check('EW-focus-lines-verbatim', f.text.split('\n').filter((l) => !l.startsWith('[slim: ')).every((l) => L.includes(l)), 'a line was rewritten');
  for (const [name, focus] of [['none', undefined], ['no-match', 'zebra giraffe'], ['stopwords', 'Summarize the page content'], ['common', 'lorem paragraph']]) {
    const x = compress({ data: DOC, ...(focus ? { hint: { focus } } : {}) }, opt);
    check(`EW-unfocused-${name}`, x.text === plain.text, x.text.slice(0, 80));
  }
  const head = compress({ data: DOC, hint: { focus: 'Introduction?' } }, opt);
  check('EW-focus-in-head-unchanged', head.text === plain.text, head.text.slice(0, 80));
  const d = compress({ data: DIFF, hint: { focus: 'anything at all' } }, opt);
  check('EW-diff-ignores-focus', d.text === compress({ data: DIFF }, opt).text, d.engine);
}

// ET — targetBytes: the trim and fit stages on a crushed body still above the target
{
  const JN = fx('jql-nodes-ELC.json');
  const src = JSON.parse(JN).issues.nodes;
  const target = 32768;
  const spillDir = '/spill/root';
  const r = compress({ data: JN }, { ...O, trace: true, spillDir, targetBytes: target });
  eq('ET-decision', [r.decision, r.engine], ['compressed', 'json']);
  check('ET-stages', ['noise', 'trim', 'fit'].every((s) => r.stats.stages.includes(s)), r.stats.stages.join(' '));
  check('ET-under-target', r.stats.bytesOut <= target && bytes(r.text) === r.stats.bytesOut, String(r.stats.bytesOut));
  check('ET-warnings', r.warnings.some((w) => /^trim: \d+ long strings cut to 300 chars$/.test(w)) && r.warnings.some((w) => /^fit: \d+ of 50 rows offloaded/.test(w)), JSON.stringify(r.warnings));
  const v = JSON.parse(r.text);
  const nodes = v.issues.nodes;
  const kept = nodes.filter((n) => !('_ccr_dropped' in n));
  const byKey = new Map(src.map((n) => [n.key, n]));
  eq('ET-ends-kept', [kept[0].key, kept[0].id, kept[kept.length - 1].key, kept[kept.length - 1].id], ['ELC-1401', src[0].id, 'ELC-1450', src[49].id]);
  check('ET-rows-scalars-intact', kept.every((n) => { const o = byKey.get(n.key); return o && n.id === o.id && n.webUrl === o.webUrl && n.fields.summary === o.fields.summary && n.fields.created === o.fields.created; }), 'an id, url or short string changed');
  const cutRe = /^([\s\S]{299,300})… \[\+(\d+) chars\]$/;
  check('ET-trimmed-form', kept.every((n) => { const o = byKey.get(n.key).fields.description; const m = cutRe.exec(n.fields.description); return m && o.startsWith(m[1]) && o.length === m[1].length + Number(m[2]); }), 'a cut description is not head + [+N chars]');
  const cite = /<<full=(\S+) (\d+)_rows_offloaded>>/.exec(nodes[nodes.length - 1]._ccr_dropped || '');
  const part = cite && (r.parts || []).find((p) => `${spillDir}/${p.suggestedName}` === cite[1]);
  check('ET-rows-part-untrimmed', !!part && JSON.parse(part.payload).every((n) => JSON.stringify(n.fields.description) === JSON.stringify(byKey.get(n.key).fields.description)) && kept.length + Number(cite[2]) === 50, cite && cite[0]);
  check('ET-spill-original', r.spill.payload === JN, 'the original spill changed');
  const again = compress({ data: JN }, { ...O, trace: true, spillDir, targetBytes: target });
  eq('ET-deterministic', { ...again, stats: { ...again.stats, ms: 0 } }, { ...r, stats: { ...r.stats, ms: 0 } });

  const plain = compress({ data: JN }, { ...O, trace: true });
  check('ET-no-target-no-trim', plain.decision === 'compressed' && !plain.stats.stages.includes('trim') && !plain.stats.stages.includes('fit') && plain.warnings.length === 0, plain.stats.stages.join(' '));
  const fieldNames = new Set();
  const names = (x) => { if (x && typeof x === 'object') for (const k of Object.keys(x)) { if (!Array.isArray(x)) fieldNames.add(k); names(x[k]); } };
  names(JSON.parse(plain.text).issues.nodes);
  const missing = [...fieldNames].filter((k) => k !== '_ccr_dropped' && !r.text.includes(`"${k}":`));
  check('ET-field-names-kept', fieldNames.size > 20 && missing.length === 0, missing.join(' '));
  const roomy = compress({ data: JN }, { ...O, trace: true, targetBytes: 1e9 });
  eq('ET-target-met-untouched', roomy.text, plain.text);
  const jql = compress({ data: JQL }, { ...O, spillDir, targetBytes: 1e9 });
  eq('ET-crush-unchanged', jql.text, EC.jql.text);
  // The text cannot reach the target: the row fit stops at two rows and says so.
  const tight = compress({ data: JN }, { ...O, targetBytes: 2000 });
  check('ET-target-not-met', tight.decision === 'compressed' && JSON.parse(tight.text).issues.nodes.filter((n) => n.key).length === 2 && tight.warnings.some((w) => /^targetBytes 2000 not met: \d+ B$/.test(w)), JSON.stringify(tight.warnings));

  // Only prose leaves are cut: an id-named field and a whitespace-free token keep every char.
  const prose = (i) => `row ${i} ${'some words here '.repeat(60)}`;
  const synth = JSON.stringify({ items: Array.from({ length: 6 }, (_, i) => ({ id: i, sortKey: prose(i), token: `${i}-`.repeat(300), body: prose(i) })) });
  const s6 = compress({ data: synth }, { ...O, trace: true, targetBytes: Math.floor(bytes(synth) * 0.8) });
  const items = s6.decision === 'compressed' ? JSON.parse(s6.text).items : [];
  check('ET-only-prose-cut', items.length === 6 && s6.stats.stages.join(' ') === 'trim' && items.every((x, i) => x.sortKey === prose(i) && x.token === `${i}-`.repeat(300))
    && items.some((x) => / \[\+\d+ chars\]$/.test(x.body)), `${s6.decision} ${s6.stats.stages}`);

  for (const bad of [0, -1, '32k', NaN, Infinity]) {
    const b = compress({ data: JN }, { ...O, targetBytes: bad });
    eq(`ET-bad-option-${String(bad)}`, [b.decision, b.reason, b.warnings], ['refused', 'bad-option', ['invalid option: targetBytes']]);
  }
  const strip = (x) => ({ ...x, stats: { ...x.stats, ms: 0 } });
  for (const [name, data, o] of [['html', PAGE], ['log', APPLOG], ['figma', fx('figma-design-context.jsx')], ['text', TESTOUT, { plainBytes: 8192, budgetBytes: 8192 }]]) {
    eq(`ET-ignored-by-${name}`, strip(compress({ data }, { ...O, ...(o || {}), targetBytes: 1024 })), strip(compress({ data }, { ...O, ...(o || {}) })));
  }

  // The prose around a dominant fence counts against the target, so the whole text fits.
  const fenced = `${'The search returned these issues for the requested project and sprint. '.repeat(14)}\n\`\`\`json\n${JN}\n\`\`\`\nNOTE: results are paged.`;
  const fr = compress({ data: fenced }, { ...O, trace: true, spillDir, targetBytes: target });
  check('ET-fenced-under-target', fr.decision === 'compressed' && fr.stats.stages.includes('fence') && fr.stats.bytesOut <= target && !fr.warnings.some((w) => /not met/.test(w)), `${fr.decision} ${fr.stats.bytesOut} ${JSON.stringify(fr.warnings)}`);

  // Trim cuts prose in every row array before fit offloads any row.
  const para = (tag, i, n) => `${tag} ${i} ${'plain words about the change '.repeat(n)}`;
  const two = JSON.stringify({
    issues: Array.from({ length: 20 }, (_, i) => ({ key: `I-${i}`, body: para('issue', i, 140) })),
    comments: Array.from({ length: 20 }, (_, i) => ({ id: `c${i}`, body: para('comment', i, 88) })),
  });
  const tw = compress({ data: two }, { ...O, trace: true, spillDir, targetBytes: target });
  const twv = tw.decision === 'compressed' ? JSON.parse(tw.text) : { issues: [], comments: [] };
  check('ET-trim-every-array', tw.stats.bytesOut <= target && !tw.stats.stages.includes('fit') && twv.issues.length === 20 && twv.comments.length === 20
    && twv.issues.every((x) => / \[\+\d+ chars\]$/.test(x.body)) && twv.comments.some((x) => / \[\+\d+ chars\]$/.test(x.body)), `${tw.stats.stages} ${twv.issues.length}/${twv.comments.length} ${tw.stats.bytesOut}`);

  // A first row alone above the target walks fit down to two rows; it registers at most two rows
  // parts on the way (plus the crush's one), not one per subset it tries.
  const json = require(path.join(ENGINES, 'json.cjs'));
  const heavy = JSON.parse(JN);
  heavy.issues.nodes[0].labels = Array.from({ length: 4000 }, (_, i) => `label-${i}`);
  let calls = 0;
  const fitRun = json.run(JSON.stringify(heavy), { targetBytes: target }, { deadline: null, part: (kind) => { calls++; return `/spill/${kind}-0123456789abcdef.json`; } });
  check('ET-fit-parts-bounded', fitRun.decision === 'compressed' && calls <= 3 && JSON.parse(fitRun.text).issues.nodes.filter((n) => n.key).length === 2, `${calls} part calls`);
}

// EN — figma-nodes: the REST nodes response as a markdown build tree
{
  const fn = require(path.join(ENGINES, 'figma-nodes.cjs'));
  const k = compress({ data: KITCHEN, hint: { variables: VARS, filename: '/x/ABC123-10-1.nodes.json' } }, { ...O, trace: true, spillDir: '/spill/root' });
  eq('EN-kitchen', [k.engine, k.decision, k.stats.stages], ['figma-nodes', 'compressed', ['nodes']]);
  eq('EN-kitchen-meta', k.meta, { nodes: 5, hidden: 3, folded: 0 });
  const kids = idsIn(k.text);
  const want = visibleIds(KITCHEN.nodes['10:1'].document);
  check('EN-kitchen-ids-lossless', want.every((id) => kids.has(id)), want.filter((id) => !kids.has(id)).join(' '));
  check('EN-kitchen-hidden-dropped', !k.text.includes('SENTINEL-HIDDEN-COPY') && !kids.has('10:7') && !kids.has('10:6') && k.text.includes('3 hidden dropped'), k.text.slice(0, 400));
  check('EN-kitchen-texts', texts(KITCHEN.nodes['10:1'].document).every((t) => k.text.includes(JSON.stringify(t))), 'a TEXT value is missing');
  check('EN-kitchen-variables', k.text.includes('tokens: variables') && k.text.includes('fill:$Core/Surface/Card (#FFFFFF; modes Light #FFFFFF · Dark #111111)') && k.text.includes('gap $Core/Space/Gutter (12; var default 20)') && k.text.includes('[$Core/Type/Body Size (16)]/24'), k.text);
  check('EN-kitchen-geometry-dropped', !k.text.includes('NONZERO') && !k.text.includes('overriddenFields') && k.text.includes('props:{Label="Add to bundle"}'), 'geometry or overrides survived');
  check('EN-file-key', k.text.includes('\nfile: ABC123 · "Bundle System"\n'), k.text.slice(0, 200));
  check('EN-header-bytes', k.text.includes(`\nbytes: ${bytes(JSON.stringify(KITCHEN))} → ${bytes(k.text)} (`), /bytes: .*/.exec(k.text)[0]);
  check('EN-spill-json', k.spill && /^slim-original-[0-9a-f]{16}\.json$/.test(k.spill.suggestedName) && k.spill.payload === JSON.stringify(KITCHEN), k.spill && k.spill.suggestedName);

  const raw = compress({ data: KITCHEN }, O);
  check('EN-raw-tokens', raw.decision === 'compressed' && raw.text.includes('tokens: raw values') && raw.text.includes('fill:$var:2:11 (#FFFFFF)') && raw.text.includes('\nfile: (key unknown) · '), raw.text.slice(0, 600));
  for (const [name, hint] of [['array', []], ['string', 'K1-1-2.nodes.json'], ['vars-not-object', { variables: 'x', filename: 7 }]]) {
    const h = compress({ data: KITCHEN, hint }, O);
    eq(`EN-bad-hint-${name}`, [h.decision, h.text], ['compressed', raw.text]);
  }

  const c = compress({ data: CARDS }, O);
  const doc = CARDS.nodes['20:1'].document;
  const cids = idsIn(c.text);
  eq('EN-cards', [c.engine, c.decision, c.meta.nodes, c.meta.hidden, c.meta.folded], ['figma-nodes', 'compressed', 25, 0, 21]);
  check('EN-cards-fold', /\[INSTANCE\] "Product Card" #20:100 .* ×8$/m.test(c.text) && c.text.includes('folds ×7 ('), c.text);
  check('EN-cards-ids-lossless', visibleIds(doc).every((id) => cids.has(id)), visibleIds(doc).filter((id) => !cids.has(id)).join(' '));
  check('EN-cards-texts-and-refs', texts(doc).every((t) => c.text.includes(JSON.stringify(t))) && Array.from({ length: 8 }, (_, i) => `ref-${i}`).every((r) => c.text.includes(r)), 'a folded text or image ref is missing');

  const r = compress({ data: REST }, O);
  const rdoc = JSON.parse(REST).nodes['3326:39542'].document;
  const rids = idsIn(r.text);
  check('EN-rest', r.engine === 'figma-nodes' && r.decision === 'compressed' && r.stats.pct > 75 && r.meta.nodes === visibleIds(rdoc).length, `${r.engine} ${r.decision} ${r.stats.pct} ${JSON.stringify(r.meta)}`);
  check('EN-rest-ids-lossless', visibleIds(rdoc).every((id) => rids.has(id)), 'an id is missing');

  // targetBytes: the deepest level folds first, one level per pass, never past the root's children.
  const strip = (x) => ({ ...x, stats: { ...x.stats, ms: 0 } });
  const depthOf = (n, d = 0) => (n.visible === false ? [] : [[n.id, d], ...(n.children || []).flatMap((k) => depthOf(k, d + 1))]);
  const t1 = compress({ data: REST }, { ...O, trace: true, targetBytes: 27952 });
  const t1ids = idsIn(t1.text);
  check('EN-target-one-fold', r.stats.bytesOut > 27952 && t1.decision === 'compressed' && t1.engine === 'figma-nodes' && t1.stats.bytesOut <= 27952
    && t1.stats.stages.join(' ') === 'nodes depth' && t1.warnings.join() === 'depth: 240 nodes below depth 2 folded to meet targetBytes'
    && /^ {6}… 4 nodes deeper folded$/m.test(t1.text) && t1.text.includes('\nnodes: 303 visible · 0 hidden dropped · 0 folded · 240 below depth 2 folded to fit (the original has them)\n')
    && t1.meta.nodes === r.meta.nodes && t1.text.includes(`\nbytes: ${bytes(REST)} → ${bytes(t1.text)} (`), `${t1.stats.bytesOut} ${t1.stats.stages} ${JSON.stringify(t1.warnings)}`);
  check('EN-target-fold-keeps-shallow-ids', depthOf(rdoc).filter(([, d]) => d <= 2).every(([id]) => t1ids.has(id)) && depthOf(rdoc).filter(([, d]) => d === 3).every(([id]) => !t1ids.has(id)), 'a shallow id is missing or a deep one stayed');
  // The 60 cards differ below the cap (titles, prices, fills): each keeps its own line, none folds as identical.
  check('EN-target-cap-no-false-fold', !/×\d+$/m.test(t1.text) && Array.from({ length: 60 }, (_, i) => `#100:${1000 + i} `).every((id) => t1.text.includes(id)), 'a card folded although its hidden subtree differs');
  const same = JSON.parse(JSON.stringify(CARDS));
  for (const k of same.nodes['20:1'].document.children) { k.children[0].fills[0].imageRef = 'ref-0'; k.children[1].characters = 'Bundle 0'; }
  const capped = (p) => fn.compact(p, { depthCap: 1 }).md;
  check('EN-target-cap-folds-identical', /"Product Card" #20:100 .* ×8$/m.test(capped(same)) && !/×\d+$/m.test(capped(CARDS)), capped(CARDS));
  const t2 = compress({ data: REST }, { ...O, targetBytes: 2000 });
  check('EN-target-two-folds', t2.decision === 'compressed' && t2.stats.bytesOut <= 2000 && t2.warnings.join() === 'depth: 300 nodes below depth 1 folded to meet targetBytes', `${t2.stats.bytesOut} ${JSON.stringify(t2.warnings)}`);
  eq('EN-target-unreachable-whole', strip(compress({ data: REST }, { ...O, targetBytes: 1024 })), strip(r));
  eq('EN-target-under-untouched', strip(compress({ data: REST }, { ...O, targetBytes: r.stats.bytesOut })), strip(r));
  const ft = compress({ data: `Saved nodes:\n\`\`\`json\n${REST}\n\`\`\`\n` }, { ...O, targetBytes: 27952 });
  check('EN-target-fence-counts', ft.decision === 'compressed' && ft.stats.bytesOut <= 27952 && ft.text.startsWith('Saved nodes:\n\n# figma node 3326:39542') && ft.text.includes('deeper folded'), `${ft.stats.bytesOut}`);

  const fenced = `Saved nodes:\n\`\`\`json\n${REST}\n\`\`\`\n`;
  const fr = compress({ data: fenced }, O);
  check('EN-fence', fr.engine === 'figma-nodes' && fr.decision === 'compressed' && fr.text.startsWith('Saved nodes:\n\n# figma node 3326:39542'), fr.text.slice(0, 80));
  check('EN-fence-header-bytes', fr.text.includes(`\nbytes: ${bytes(fenced)} → ${bytes(fr.text)} (`) && fr.stats.bytesOut === bytes(fr.text), /bytes: .*/.exec(fr.text)[0]);
  const trailed = `Saved nodes:\n\`\`\`json\n${REST}\n\`\`\`\nAll nodes fetched — ${'ü'.repeat(40)}.`;
  const tr = compress({ data: trailed }, O);
  check('EN-fence-trailer-header-bytes', tr.decision === 'compressed' && tr.text.endsWith(`${'ü'.repeat(40)}.`) && tr.text.includes(`\nbytes: ${bytes(trailed)} → ${bytes(tr.text)} (`), /bytes: .*/.exec(tr.text)[0]);

  // Long copy (legal text, descriptions) stays whole, on a node line and inside a fold's delta row.
  const long = (i) => `Terms apply ${i}. ${'Offer valid while stocks last and subject to availability. '.repeat(9)}END-SENTINEL-${i}`;
  const longCard = (i) => { const k = card(i); k.children[1].characters = long(i); return k; };
  const LONG = nodesPayload({ ...CARDS.nodes['20:1'].document, children: Array.from({ length: 4 }, (_, i) => longCard(i)) });
  const lt = compress({ data: LONG }, O);
  check('EN-long-text-full', lt.decision === 'compressed' && lt.meta.folded > 0 && [0, 1, 2, 3].every((i) => long(i).length > 500 && lt.text.includes(JSON.stringify(long(i)))) && !/\(\+\d+ chars, \d+ total\)/.test(lt.text), lt.text);
  check('EN-long-text-opt-in-cut', fn.compact(LONG, { maxText: 200 }).md.includes(`(+${long(0).length - 200} chars, ${long(0).length} total)`), 'maxText 200 no longer cuts');

  const forced = compress({ data: JQL }, { ...O, engine: 'figma-nodes' });
  eq('EN-forced-non-nodes', [forced.engine, forced.decision, forced.reason, forced.text === JQL], ['figma-nodes', 'passthrough', 'non-figma-nodes', true]);
  const tiny = JSON.stringify(nodesPayload({ id: '1:1', name: 'A', type: 'FRAME', absoluteBoundingBox: box(0, 0, 1, 1) }));
  eq('EN-no-gain', [compress({ data: tiny }, O).decision, compress({ data: tiny }, O).reason], ['passthrough', 'no-gain']);
  const allHidden = nodesPayload({ id: '1:1', name: 'A', type: 'FRAME', visible: false, absoluteBoundingBox: box(0, 0, 1, 1), fillGeometry: geometry(80), children: [] });
  const ah = compress({ data: allHidden }, O);
  check('EN-hidden-root', ah.decision === 'compressed' && ah.meta.hidden === 1 && ah.text.includes('(the requested node is hidden — visible:false)'), ah.decision);

  const fig = fn.figureLine(c.stats.bytesIn, c.stats.bytesOut, c.meta);
  check('EN-figure', /^figma-nodes: \d+ B → \d+ B \(-\d+\.\d%\) nodes=25 hidden=0 folded=21$/.test(fig) && fig.includes(`(-${c.stats.pct.toFixed(1)}%)`), fig);
  eq('EN-figure-grown', fn.figureLine(100, 150, { nodes: 1, hidden: 2, folded: 3 }), 'figma-nodes: 100 B → 150 B (+50.0%) nodes=1 hidden=2 folded=3');
  eq('EN-key-from-name', [fn.keyFromName('/a/b/AbC123-1-2.nodes.json'), fn.keyFromName('AbC123-1-2.nodes.json'), fn.keyFromName('nodes.json'), fn.keyFromName(undefined)], ['AbC123', 'AbC123', '', '']);
  eq('EN-is-nodes', [fn.isNodesResponse(KITCHEN), fn.isNodesResponse({ nodes: {} }), fn.isNodesResponse(null), fn.isNodesResponse([KITCHEN])], [true, false, false, false]);

  // Angles on a 0.01° rounding edge, where the last bits of Math.atan2 differ between macOS arm64, Linux arm64 and Linux amd64.
  eq('EN-gradient-angle', compress({ data: fx('slim-engines-package/gradients.json') }, O).text.match(/[\d.]+(?=deg)/g),
    ['15.02', '23.22', '109.09', '180.02', '194.58', '199.7', '200.56', '201.01', '202.63', '217.26', '248.72', '251.35', '256.08', '263.39']);

  // SPACE_BETWEEN: the gap is measured from the flow children's boxes, never read from itemSpacing.
  const kid = (i, x, y, w, extra = {}) => ({ id: `30:${i}`, name: `K${i}`, type: 'RECTANGLE', absoluteBoundingBox: box(x, y, w, 40), constraints: TL, fills: [], strokes: [], effects: [], ...extra });
  const between = (children, extra = {}) => fn.compact(nodesPayload({ id: '30:1', name: 'Row', type: 'FRAME', absoluteBoundingBox: box(0, 0, 1000, 200), constraints: TL,
    layoutMode: 'HORIZONTAL', primaryAxisAlignItems: 'SPACE_BETWEEN', itemSpacing: 86, fills: [], strokes: [], effects: [], children, ...extra }), { variables: VARS }).md;
  const gapOf = (md) => (/#30:1 .*?(gap auto[^·\n]*?)(?= primary:| wrap|$)/m.exec(md) || [])[1];
  const three = [kid(2, 0, 0, 100), kid(3, 239, 0, 100), kid(4, 478, 0, 100)];
  eq('EN-between-measured', gapOf(between(three)), 'gap auto (measured 139)');
  eq('EN-between-absolute-skipped', gapOf(between([...three, kid(5, 10, 0, 20, { layoutPositioning: 'ABSOLUTE' })])), 'gap auto (measured 139)');
  eq('EN-between-hidden-skipped', gapOf(between([kid(2, 0, 0, 100), kid(5, 120, 0, 20, { visible: false }), kid(3, 239, 0, 100), kid(4, 478, 0, 100)])), 'gap auto (measured 139)');
  eq('EN-between-median', gapOf(between([kid(2, 0, 0, 100), kid(3, 110, 0, 100), kid(4, 230, 0, 100), kid(6, 800, 0, 100)])), 'gap auto (measured 20)');
  eq('EN-between-one-flow-child', gapOf(between([kid(2, 0, 0, 100), kid(5, 300, 0, 20, { layoutPositioning: 'ABSOLUTE' })])), 'gap auto');
  eq('EN-between-no-children', gapOf(between([])), 'gap auto');
  eq('EN-between-wrap-row-only', gapOf(between([kid(2, 0, 0, 100), kid(3, 139, 0, 100), kid(4, 0, 60, 100), kid(6, 139, 60, 100)], { layoutWrap: 'WRAP', counterAxisSpacing: 20 })), 'gap auto (measured 39)');
  eq('EN-between-wrap-one-per-row', gapOf(between([kid(2, 0, 0, 900), kid(3, 0, 60, 900)], { layoutWrap: 'WRAP' })), 'gap auto');
  eq('EN-between-bound', gapOf(between(three, { boundVariables: { itemSpacing: alias('VariableID:2:12') } })), 'gap auto (measured 139; $Core/Space/Gutter (86; var default 20) ignored)');
  eq('EN-between-bound-one-child', gapOf(between([kid(2, 0, 0, 100)], { boundVariables: { itemSpacing: alias('VariableID:2:12') } })), 'gap auto ($Core/Space/Gutter (86; var default 20) ignored)');
  check('EN-between-legend', between(three).includes('`gap auto (measured g)` = SPACE_BETWEEN'), 'legend line missing');
  check('EN-gap-plain-unchanged', /layout:row gap 86 /.test(between(three, { primaryAxisAlignItems: 'CENTER' })), 'non-SPACE_BETWEEN gap changed');

  // Variable modes: one `; modes …` suffix per binding, only when ≥ 2 modes resolve to distinct values.
  const col = (id, name, modes) => ({ id, name, defaultModeId: modes[0][0], modes: modes.map(([modeId, n]) => ({ modeId, name: n })) });
  const mvar = (id, name, colId, valuesByMode) => ({ id, name, variableCollectionId: colId, valuesByMode });
  const MV = { meta: {
    variableCollections: {
      L: col('L', 'Layout', [['d', 'Desktop'], ['m', 'Mobile']]), B: col('B', 'Base', [['b1', 'One'], ['b2', 'Two']]),
      S: col('S', 'Solo', [['s', 'Only']]), C: col('C', 'Cyc', [['p', 'P'], ['q', 'Q'], ['r', 'R']]),
      G: col('G', 'Big', ['A', 'B', 'C', 'D', 'E', 'F'].map((x) => [x, x])),
    },
    variables: {
      gap: mvar('gap', 'Gap', 'L', { d: 20, m: 15 }), eq: mvar('eq', 'Equal', 'L', { d: 8, m: 8 }), one: mvar('one', 'Single', 'S', { s: 4 }),
      ref: mvar('ref', 'Ref', 'L', { d: alias('bx'), m: alias('by') }), bx: mvar('bx', 'X', 'B', { b1: 10, b2: 99 }), by: mvar('by', 'Y', 'B', { b1: 4, b2: 77 }),
      loop: mvar('loop', 'Loop', 'C', { p: 1, q: 2, r: alias('loop2') }), loop2: mvar('loop2', 'Loop2', 'C', { p: 1, q: 1, r: alias('loop') }),
      big: mvar('big', 'Size', 'G', { A: 1, B: 2, C: 3, D: 4, E: 5, F: 6 }), body: mvar('body', 'Body', 'L', { d: 16, m: 14 }),
      ink: mvar('ink', 'Ink', 'L', { d: { r: 1, g: 1, b: 1, a: 1 }, m: { r: 0, g: 0, b: 0, a: 0.5 } }),
    },
  } };
  const modeRow = (extra) => fn.compact(nodesPayload({ id: '40:1', name: 'M', type: 'FRAME', absoluteBoundingBox: box(0, 0, 100, 100), constraints: TL,
    layoutMode: 'HORIZONTAL', fills: [], strokes: [], effects: [], children: [], ...extra }), { variables: MV }).md;
  const gapBy = (id) => (/#40:1 .*? (gap .*?) primary:/m.exec(modeRow({ itemSpacing: 7, primaryAxisAlignItems: 'CENTER', boundVariables: { itemSpacing: alias(id) } })) || [])[1];
  eq('EN-modes-single', gapBy('one'), 'gap $Solo/Single (7; var default 4)');
  eq('EN-modes-equal', gapBy('eq'), 'gap $Layout/Equal (7; var default 8)');
  eq('EN-modes-distinct', gapBy('gap'), 'gap $Layout/Gap (7; var default 20; modes Desktop 20 · Mobile 15)');
  eq('EN-modes-capped', gapBy('big'), 'gap $Big/Size (7; var default 1; modes A 1 · B 2 · C 3 · D 4 · +2 more)');
  eq('EN-modes-cross-collection', gapBy('ref'), 'gap $Layout/Ref (7; var default 10; modes Desktop 10 · Mobile 4)');
  eq('EN-modes-alias-cycle', gapBy('loop'), 'gap $Cyc/Loop (7; var default 1; modes P 1 · Q 2)');
  check('EN-modes-pad', modeRow({ paddingTop: 20, paddingLeft: 2, boundVariables: { paddingTop: alias('gap') } })
    .includes('pad $Layout/Gap (20; modes Desktop 20 · Mobile 15)/0/0/2'), 'pad lost its modes or separators');
  check('EN-modes-fill', modeRow({ fills: [solid(1, 1, 1, 1, { boundVariables: { color: alias('ink') } })] })
    .includes('fill:$Layout/Ink (#FFFFFF; modes Desktop #FFFFFF · Mobile #000000 50%)'), 'fill lost its modes');
  const sized = fn.compact(nodesPayload({ id: '40:2', name: 'T', type: 'TEXT', characters: 'Hi', absoluteBoundingBox: box(0, 0, 10, 10), constraints: TL, fills: [], strokes: [], effects: [],
    style: { fontFamily: 'Inter', fontPostScriptName: 'Inter-Regular', fontWeight: 400, fontSize: 16, lineHeightPx: 24, lineHeightUnit: 'PIXELS' }, boundVariables: { fontSize: alias('body') } }), { variables: MV }).md;
  check('EN-modes-font-size', sized.includes('[$Layout/Body (16; modes Desktop 16 · Mobile 14)]/24'), sized);
  check('EN-modes-between-ignored', modeRow({ itemSpacing: 7, primaryAxisAlignItems: 'SPACE_BETWEEN', boundVariables: { itemSpacing: alias('gap') } })
    .includes('gap auto ($Layout/Gap (7; var default 20; modes Desktop 20 · Mobile 15) ignored)'), 'measured-gap ignored form lost its modes');
  check('EN-modes-legend', modeRow({}).includes('`; modes Desktop 20 · Mobile 15` = its value per mode'), 'legend line missing');
}

// EM — media planning: kind from the leading bytes, outputs from probe facts, the figure line
{
  const media = require(path.join(ENGINES, 'media.cjs'));
  const head = (...parts) => Buffer.concat(parts.map((x) => (typeof x === 'string' ? Buffer.from(x, 'latin1') : Buffer.from(x))));
  const box = (brand) => head([0, 0, 0, 0x20], 'ftyp', brand, [0, 0, 2, 0]);
  eq('EM-kind', [
    head([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 'IHDR'), head([0xff, 0xd8, 0xff, 0xe0]), head('GIF89a'), head('RIFF', [1, 2, 3, 4], 'WEBPVP8 '),
    box('isom'), box('qt  '), head([0x1a, 0x45, 0xdf, 0xa3], 'B\u0082\u0084webm'), head([0x1a, 0x45, 0xdf, 0xa3], 'B\u0082\u0088matroska'),
    head('RIFF', [1, 2, 3, 4], 'AVI LIST'), box('heic'), box('avif'), head('{"a":1}'), Buffer.alloc(0), 'not a buffer',
  ].map((b) => media.kindOf(b)), [
    { kind: 'image', format: 'png' }, { kind: 'image', format: 'jpeg' }, { kind: 'image', format: 'gif' }, { kind: 'image', format: 'webp' },
    { kind: 'video', format: 'mp4' }, { kind: 'video', format: 'mov' }, { kind: 'video', format: 'webm' }, { kind: 'video', format: 'mkv' },
    { kind: 'video', format: 'avi' }, null, null, null, null, null,
  ]);

  const img = (w, h, extra) => media.plan({ kind: 'image', format: 'png', name: 'shot', ext: 'png', width: w, height: h, ...extra });
  const STEPS = [[1568, 1568, 1176], [1280, 1280, 960], [1024, 1024, 768], [800, 800, 600], [640, 640, 480]].map(([longEdge, w, h]) => ({ longEdge, w, h, resized: true }));
  eq('EM-plan-landscape', img(4000, 3000), { kind: 'image', outputs: [{ rel: 'shot.1568.jpg' }], source: { w: 4000, h: 3000 }, scale: { w: 1568, h: 1176 }, resized: true, same: false, steps: STEPS, quality: 60, maxBytes: 153600 });
  eq('EM-plan-over-cap', [img(1200, 900, { bytes: 600000 }).same, img(1200, 900, { bytes: 600000 }).outputs, img(1200, 900, { bytes: 600000 }).steps.map((x) => [x.longEdge, x.w, x.resized]),
    img(1200, 900, { bytes: 153600 }).same, media.plan({ kind: 'image', format: 'png', name: 'shot', ext: 'png', width: 1200, height: 900, bytes: 20 }, { maxBytes: 10 }).same],
    [false, [{ rel: 'shot.1568.jpg' }], [[1200, 1200, false], [1024, 1024, true], [800, 800, true], [640, 640, true]], true, false]);
  eq('EM-plan-gif-over-cap', media.plan({ kind: 'image', format: 'gif', name: 'anim', ext: 'gif', width: 400, height: 300, bytes: 900000 }).outputs, [{ rel: 'anim.1568.jpg' }]);
  eq('EM-plan-portrait', media.plan({ kind: 'image', format: 'jpeg', name: 'p', ext: 'JPG', width: 1000, height: 3000 }).scale, { w: 523, h: 1568 });
  eq('EM-plan-portrait-name', media.plan({ kind: 'image', format: 'jpeg', name: 'p', ext: 'JPG', width: 1000, height: 3000 }).outputs, [{ rel: 'p.1568.jpg' }]);
  eq('EM-plan-small', [img(800, 600).outputs, img(800, 600).same, img(800, 600, { bytes: 90000 }).same], [[{ rel: 'shot.png' }], true, true]);
  const copy = (name, ext, w, h, extra) => media.plan({ kind: 'image', format: 'png', name, ext, width: w, height: h, ...extra });
  const jcopy = (name, ext, w, h, extra) => media.plan({ kind: 'image', format: 'jpeg', name, ext, width: w, height: h, ...extra });
  eq('EM-plan-same', [
    jcopy('shot.1568', 'jpg', 1568, 1000).outputs, jcopy('shot.1568', 'jpg', 1568, 1000, { bytes: 900000 }).same, copy('shot', 'png', 800, 600, { rotation: 180 }).outputs,
    copy('shot', 'PNG', 800, 600).outputs, media.plan({ kind: 'image', format: 'webp', name: 'w', ext: 'webp', width: 10, height: 10 }).outputs,
    media.plan({ kind: 'image', format: 'jpeg', name: 'w', ext: 'png', width: 10, height: 10 }).same, copy('s.800', 'png', 800, 10, {}).outputs,
    copy('old.1568', 'png', 1000, 800).same, copy('old.1568', 'png', 1000, 800, { bytes: 900000 }).outputs,
  ], [[{ rel: 'shot.1568.jpg' }], true, [{ rel: 'shot.1568.jpg' }], [{ rel: 'shot.PNG' }], [{ rel: 'w.webp' }], false, [{ rel: 's.800.png' }], true, [{ rel: 'old.1568.1568.jpg' }]]);
  eq('EM-plan-copy-unfit', [jcopy('shot.1568', 'jpg', 3000, 2000), copy('shot.1568', 'jpg', 800, 600), jcopy('shot.1568', 'jpg', 800, 600, { rotation: 90 }), media.plan({ kind: 'image', format: 'jpeg', name: 's.800', ext: 'jpg', width: 900, height: 10 }, { longEdge: 800 })],
    [{ refused: 'copy-unfit' }, { refused: 'copy-unfit' }, { refused: 'copy-unfit' }, { refused: 'copy-unfit' }]);
  eq('EM-target-copy-is-itself', [
    media.target({ kind: 'image', name: 'shot.1568', ext: 'png' }), media.target({ kind: 'image', name: 'shot.1568', ext: 'JPG' }),
    media.target({ kind: 'image', name: 'shot.1568', ext: 'webp' }), media.target({ kind: 'image', name: 's.800', ext: 'gif' }, { longEdge: 800 }),
    media.target({ kind: 'image', name: 's.800', ext: 'gif' }), media.target({ kind: 'video', name: 'clip.1568', ext: 'mp4' }),
  ], ['shot.1568.1568.jpg', 'shot.1568.JPG', 'shot.1568.1568.jpg', 's.800.800.jpg', 's.800.1568.jpg', 'clip.1568.frames/001.jpg']);
  eq('EM-target-idempotent', ['shot.JPG', 'a.webp', 'screenshot', 'x.y.gif'].map((b) => {
    const dot = b.lastIndexOf('.');
    const once = media.target({ kind: 'image', name: dot > 0 ? b.slice(0, dot) : b, ext: dot > 0 ? b.slice(dot + 1) : '' });
    const d2 = once.lastIndexOf('.');
    return media.target({ kind: 'image', name: once.slice(0, d2), ext: once.slice(d2 + 1) }) === once;
  }), [true, true, true, true]);
  eq('EM-plan-edge', img(1568, 10).resized, false);
  eq('EM-plan-webp-as-jpg', media.plan({ kind: 'image', format: 'webp', name: 'w', ext: 'webp', width: 2000, height: 10 }).outputs, [{ rel: 'w.1568.jpg' }]);
  const p800 = media.plan({ kind: 'image', format: 'png', name: 's', ext: 'png', width: 4000, height: 2000 }, { longEdge: 800 });
  eq('EM-plan-long-edge-opt', [p800.outputs[0].rel, p800.steps.map((x) => x.longEdge)], ['s.800.jpg', [800, 640]]);
  eq('EM-target', [
    media.target({ kind: 'image', name: 'shot', ext: 'jpg' }), media.target({ kind: 'image', name: 'screenshot', ext: '' }),
    media.target({ kind: 'image', name: 'a', ext: 'WEBP' }), media.target({ kind: 'image', name: 'a', ext: 'dat' }), media.target({ kind: 'image', name: 'a', ext: 'JPG' }),
    media.target({ kind: 'image', name: 's', ext: 'png' }, { longEdge: 800 }), media.target({ kind: 'video', name: 'clip', ext: 'mov' }),
    media.target({ kind: 'image', ext: 'png' }), media.target({ kind: 'audio', name: 'x' }), media.target(null),
  ], ['shot.1568.jpg', 'screenshot.1568.jpg', 'a.1568.jpg', 'a.1568.jpg', 'a.1568.jpg', 's.800.jpg', 'clip.frames/001.jpg', null, null, null]);
  eq('EM-plan-name-from-ext-not-content', [
    media.plan({ kind: 'image', format: 'webp', name: 'shot', ext: 'jpg', width: 10, height: 10 }).outputs[0].rel,
    media.plan({ kind: 'image', format: 'png', name: 'screenshot', ext: '', width: 10, height: 10 }).outputs[0].rel,
  ], ['shot.1568.jpg', 'screenshot.1568.jpg']);
  const turned = (rotation, kind = 'video') => media.plan({ kind, format: 'mp4', name: 'phone', ext: 'mp4', width: 1920, height: 1080, durationS: 4, rotation });
  eq('EM-plan-rotated', [turned(-90), turned(90), turned(270), turned(180), turned(0), turned(-90, 'image')].map((p) => [p.source, p.scale]), [
    [{ w: 1080, h: 1920 }, { w: 882, h: 1568 }], [{ w: 1080, h: 1920 }, { w: 882, h: 1568 }], [{ w: 1080, h: 1920 }, { w: 882, h: 1568 }],
    [{ w: 1920, h: 1080 }, { w: 1568, h: 882 }], [{ w: 1920, h: 1080 }, { w: 1568, h: 882 }], [{ w: 1080, h: 1920 }, { w: 882, h: 1568 }],
  ]);

  const vid = (dur, opts) => media.plan({ kind: 'video', format: 'mp4', name: 'clip', ext: 'mp4', width: 1920, height: 1080, durationS: dur }, opts);
  const v7 = vid(7);
  eq('EM-plan-video-7s', [v7.dir, v7.outputs.map((o) => o.rel), v7.outputs.map((o) => o.t), v7.interval, v7.scale, v7.resized, v7.scene],
    ['clip.frames', ['clip.frames/001.jpg', 'clip.frames/002.jpg', 'clip.frames/003.jpg', 'clip.frames/004.jpg'], [0, 2, 4, 6], 2, { w: 1568, h: 882 }, true, false]);
  eq('EM-plan-video-small', [media.plan({ kind: 'video', format: 'mp4', name: 'c', ext: 'mp4', width: 640, height: 360, durationS: 2 }).resized, media.target({ kind: 'video', name: 'c' })], [false, 'c.frames/001.jpg']);
  const v120 = vid(120);
  eq('EM-plan-video-120s', [v120.outputs.length, v120.interval, v120.outputs[23].t, v120.outputs[23].rel], [24, 5, 115, 'clip.frames/024.jpg']);
  eq('EM-plan-video-short', vid(0.4).outputs.map((o) => o.t), [0]);
  eq('EM-plan-video-opts', vid(10, { everyS: 1, maxFrames: 3 }).outputs.map((o) => o.t), [0, 3.333, 6.667]);
  const sc = vid(30, { scene: true });
  eq('EM-plan-scene', [sc.outputs.length, sc.outputs[0].t, sc.interval, sc.scene], [24, null, null, true]);
  eq('EM-plan-refused', [
    media.plan({ kind: 'image', name: 'x', width: 0, height: 10 }), media.plan({ kind: 'video', name: 'x', width: 10, height: 10 }),
    media.plan({ kind: 'video', name: 'x', width: 10, height: 10, durationS: NaN }), media.plan({ kind: 'audio', name: 'x', width: 1, height: 1 }),
    media.plan({ kind: 'image', width: 10, height: 10 }), media.plan(null),
  ], [{ refused: 'no-probe' }, { refused: 'no-probe' }, { refused: 'no-probe' }, { refused: 'not-media' }, { refused: 'no-probe' }, { refused: 'not-media' }]);

  eq('EM-figure', [media.figureLine(5000, 1250, 1), media.figureLine(100, 173, 4), media.figureLine(3, 3, 1)],
    ['media: 5000 B → 1250 B (-75%) frames=1', 'media: 100 B → 173 B (+73%) frames=4', 'media: 3 B → 3 B (-0%) frames=1']);
  eq('EM-image-line', [media.imageLine('shot.png', 2411724, 98304, 1280), media.imageLine('a.png', 100000, 120000, 640), media.imageLine('b.gif', 900, 900, 10)],
    ['view shot.png: 2.3 MB → 96 KB (-96%) · 1280 px · jpeg', 'view a.png: 98 KB → 117 KB (+20%) · 640 px · jpeg', 'view b.gif: 900 B → 900 B (-0%) · 10 px · jpeg']);
  eq('EM-shrink-figure', media.shrinkFigure(2411724, 98304, 1280), '2.3 MB → 96 KB (-96%) · 1280 px · jpeg');
  eq('EM-figure-backend', [media.imageLine('a.png', 2048, 1024, 640, 'js'), media.imageLine('a.png', 2048, 1024, 640, 'sips'), media.shrinkFigure(2048, 1024, 640, 'magick')],
    ['view a.png: 2 KB → 1 KB (-50%) · 640 px · jpeg · js', 'view a.png: 2 KB → 1 KB (-50%) · 640 px · jpeg', '2 KB → 1 KB (-50%) · 640 px · jpeg · magick']);
  eq('EM-same-line', media.sameLine('small.png', 92160, 1000), 'view small.png: 90 KB · 1000 px — fits, no copy');
}

// EI — the JS image codecs: the PNG decoder on hand-built PNGs, the box resize, the vendored JPEG encoder
{
  const zlib = require('node:zlib');
  const png = require(path.join(ENGINES, 'codec/png.cjs'));
  const { resize } = require(path.join(ENGINES, 'codec/resize.cjs'));
  const { encode } = require(path.join(ENGINES, 'codec/jpeg-encode.cjs'));
  const CRC = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc32 = (b) => { let c = 0xffffffff; for (const x of b) c = CRC[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => {
    const td = Buffer.concat([Buffer.from(type, 'latin1'), data]);
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
    return Buffer.concat([len, td, crc]);
  };
  // A PNG of `rows` (unfiltered sample bytes per row), each row sent with filters[y % filters.length].
  const build = ({ w, h, depth = 8, type, rows, filters = [0], plte, trns, interlace = 0 }) => {
    const ih = Buffer.alloc(13);
    ih.writeUInt32BE(w, 0); ih.writeUInt32BE(h, 4); ih[8] = depth; ih[9] = type; ih[12] = interlace;
    const bpp = Math.max(1, ({ 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 }[type] * depth) >> 3);
    const raw = rows.map((row, y) => {
      const f = filters[y % filters.length];
      const prev = y ? rows[y - 1] : Buffer.alloc(row.length);
      const out = Buffer.alloc(row.length + 1);
      out[0] = f;
      for (let x = 0; x < row.length; x++) {
        const a = x >= bpp ? row[x - bpp] : 0;
        const b = prev[x];
        const c = x >= bpp ? prev[x - bpp] : 0;
        const p = a + b - c;
        const pred = [0, a, b, (a + b) >> 1, Math.abs(p - a) <= Math.abs(p - b) && Math.abs(p - a) <= Math.abs(p - c) ? a : Math.abs(p - b) <= Math.abs(p - c) ? b : c][f];
        out[x + 1] = (row[x] - pred) & 0xff;
      }
      return out;
    });
    return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ih), ...(plte ? [chunk('PLTE', Buffer.from(plte))] : []),
      ...(trns ? [chunk('tRNS', Buffer.from(trns))] : []), chunk('IDAT', zlib.deflateSync(Buffer.concat(raw))), chunk('IEND', Buffer.alloc(0))]);
  };
  const px = (r) => (r.rgb ? [r.w, r.h, [...r.rgb]] : r);
  const B = (...a) => Buffer.from(a);

  eq('EI-png-rgb', px(png.decode(build({ w: 2, h: 2, type: 2, rows: [B(255, 0, 0, 0, 255, 0), B(0, 0, 255, 10, 20, 30)] }))),
    [2, 2, [255, 0, 0, 0, 255, 0, 0, 0, 255, 10, 20, 30]]);
  eq('EI-png-rgba-on-white', px(png.decode(build({ w: 3, h: 1, type: 6, rows: [B(0, 0, 0, 0, 255, 0, 0, 128, 9, 9, 9, 255)] }))),
    [3, 1, [255, 255, 255, 255, 127, 127, 9, 9, 9]]);
  eq('EI-png-palette', px(png.decode(build({ w: 3, h: 1, type: 3, rows: [B(0, 1, 2)], plte: [10, 20, 30, 40, 50, 60, 0, 0, 0], trns: [255, 255, 0] }))),
    [3, 1, [10, 20, 30, 40, 50, 60, 255, 255, 255]]);
  eq('EI-png-palette-2bit', px(png.decode(build({ w: 3, h: 1, depth: 2, type: 3, rows: [B(0b00011000)], plte: [1, 1, 1, 2, 2, 2, 3, 3, 3] }))),
    [3, 1, [1, 1, 1, 2, 2, 2, 3, 3, 3]]);
  eq('EI-png-grey', [px(png.decode(build({ w: 2, h: 1, type: 0, rows: [B(0, 200)] }))), px(png.decode(build({ w: 3, h: 1, depth: 1, type: 0, rows: [B(0b10100000)] }))),
    px(png.decode(build({ w: 2, h: 1, type: 4, rows: [B(100, 255, 0, 0)] }))), px(png.decode(build({ w: 2, h: 1, type: 0, rows: [B(7, 8)], trns: [0, 7] })))],
  [[2, 1, [0, 0, 0, 200, 200, 200]], [3, 1, [255, 255, 255, 0, 0, 0, 255, 255, 255]], [2, 1, [100, 100, 100, 255, 255, 255]], [2, 1, [255, 255, 255, 8, 8, 8]]]);
  eq('EI-png-16bit', px(png.decode(build({ w: 1, h: 1, depth: 16, type: 2, rows: [B(0x12, 0x34, 0xab, 0xcd, 0xff, 0x00)] }))), [1, 1, [0x12, 0xab, 0xff]]);
  const rows = Array.from({ length: 5 }, (_, y) => Buffer.from(Array.from({ length: 9 }, (_, i) => (y * 53 + i * 31 + ((i * y) % 7) * 17) & 0xff)));
  eq('EI-png-filters', [0, 1, 2, 3, 4].map((f) => px(png.decode(build({ w: 3, h: 5, type: 2, rows, filters: [f, (f + 1) % 5, (f + 2) % 5, (f + 3) % 5, (f + 4) % 5] }))))
    .every((r) => JSON.stringify(r) === JSON.stringify([3, 5, rows.flatMap((r) => [...r])])), true);
  // Filters 1–4 against filter 0 where a pixel is not 3 bytes: 16-bit RGB (6 B), RGBA16 (8 B), 2-bit grey (under a byte).
  const bytes = (n, k) => Array.from({ length: 5 }, (_, y) => Buffer.from(Array.from({ length: n }, (_, i) => (y * 71 + i * 29 + k + ((i * y) % 5) * 13) & 0xff)));
  eq('EI-png-filters-bpp', [[16, 2, 3, 18], [16, 6, 3, 24], [2, 0, 7, 2]].map(([depth, type, w, n]) => {
    const rs = bytes(n, depth + type);
    const want = JSON.stringify(px(png.decode(build({ w, h: 5, depth, type, rows: rs }))));
    return [1, 2, 3, 4].every((f) => JSON.stringify(px(png.decode(build({ w, h: 5, depth, type, rows: rs, filters: [f] })))) === want);
  }), [true, true, true]);
  eq('EI-png-refused', [png.decode(build({ w: 1, h: 1, type: 2, rows: [B(1, 2, 3)], interlace: 1 })), png.decode(Buffer.from('not a png')),
    png.decode(build({ w: 1, h: 1, type: 5, rows: [B(1)] })), png.decode(build({ w: 9000, h: 9000, type: 0, rows: [B(0)] })), png.decode(build({ w: 4, h: 4, type: 0, rows: [B(0)] }))],
  [{ refused: 'png-interlaced' }, { refused: 'png-invalid' }, { refused: 'png-invalid' }, { refused: 'png-too-large' }, { refused: 'png-invalid' }]);
  const bomb = build({ w: 1, h: 1, type: 0, rows: [B(0)] });
  const at = bomb.indexOf(Buffer.from('IDAT', 'latin1')) - 4;
  const bombed = Buffer.concat([bomb.subarray(0, at), chunk('IDAT', zlib.deflateSync(Buffer.alloc(64 * 1024 * 1024))), bomb.subarray(bomb.indexOf(Buffer.from('IEND', 'latin1')) - 4)]);
  eq('EI-png-inflate-capped', png.decode(bombed), { refused: 'png-invalid' });
  eq('EI-png-header', png.header(build({ w: 7, h: 3, type: 2, rows: [B(0)] })), { w: 7, h: 3, depth: 8, type: 2, interlace: 0 });

  const grey = (w, h, vals) => ({ w, h, rgb: Buffer.from(vals.flatMap((v) => [v, v, v])) });
  const r22 = resize(grey(4, 4, [0, 10, 100, 100, 20, 31, 100, 101, 0, 0, 255, 255, 0, 0, 255, 254]), 2);
  eq('EI-resize-box', [r22.w, r22.h, [...r22.rgb].filter((_, i) => i % 3 === 0)], [2, 2, [15, 100, 0, 255]]);
  const r21 = resize(grey(4, 2, [10, 20, 30, 40, 50, 60, 70, 80]), 2);
  const same = grey(3, 2, [1, 2, 3, 4, 5, 6]);
  eq('EI-resize-aspect', [r21.w, r21.h, [...r21.rgb].filter((_, i) => i % 3 === 0), resize(same, 3) === same], [2, 1, [35, 55], true]);

  let seed = 7;
  const rnd = () => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return seed >>> 24; };
  const noisy = { w: 64, h: 48, rgb: Buffer.from(Array.from({ length: 64 * 48 * 3 }, rnd)) };
  const q60 = encode(noisy, 60);
  const q90 = encode(noisy, 90);
  eq('EI-jpeg-markers', [q60.subarray(0, 2).toString('hex'), q60.subarray(-2).toString('hex'), q60.indexOf(B(0xff, 0xc0)) > 0], ['ffd8', 'ffd9', true]);
  const sof = q60.indexOf(B(0xff, 0xc0));
  eq('EI-jpeg-sof', [q60.readUInt16BE(sof + 5), q60.readUInt16BE(sof + 7), q60[sof + 9]], [48, 64, 3]);
  check('EI-jpeg-quality-order', q60.length < q90.length, `${q60.length} vs ${q90.length}`);
  check('EI-jpeg-odd-size', encode({ w: 13, h: 5, rgb: Buffer.alloc(13 * 5 * 3, 200) }, 60).subarray(-2).toString('hex') === 'ffd9', 'odd size');
}

// EQ — jq narrowing: the grammar, the evaluator, and what narrow() refuses
{
  const jq = require(path.join(ENGINES, 'jq.cjs'));
  const DOC = { total: 3, issues: [{ key: 'A-1', fields: { status: { name: 'Open' }, labels: ['x'] } }, { key: 'A-2', fields: { status: { name: 'Done' }, labels: [] } }, { key: 'A-3', fields: {} }], '@type': 'page', '2fa': true };
  const T = JSON.stringify(DOC);
  const val = (src) => { const r = jq.narrow(T, src); return r.decision === 'narrowed' ? r.value : r.reason; };
  eq('EQ-paths', [val('.total'), val('.issues[0].key'), val('issues.1.key'), val('.issues.[2].key'), val('.@type'), val('.2fa')], [3, 'A-1', 'A-2', 'A-3', 'page', true]);
  eq('EQ-fan', [val('.issues[].key'), val('.issues[].fields.status.name'), val('.issues[] | .key')], [['A-1', 'A-2', 'A-3'], ['Open', 'Done', null], ['A-1', 'A-2', 'A-3']]);
  eq('EQ-filters', [val('. | keys'), val('.issues | length'), val('.issues[] | .fields.labels | length'), val('.issues[0] | keys')],
    [['2fa', '@type', 'issues', 'total'], 3, [1, 0, 0], ['fields', 'key']]);
  eq('EQ-multi', val('.total, .issues[1].key'), [3, 'A-2']);
  eq('EQ-unsupported', ['.a | select(.b)', '.. | .x', '.a // 1', '.a?', '.a | add', '.a,', '.["k"]', '.a == 1'].map((e) => jq.narrow(T, e).reason), Array(8).fill('jq-unsupported'));
  check('EQ-unsupported-names-token', jq.narrow(T, '.a | select(.b)').message.startsWith("jq: unsupported syntax near 'select(' — supported: "), jq.narrow(T, '.a | select(.b)').message);
  eq('EQ-whole', ['.', '..', '.[]', '. | .', '., .'].map((e) => jq.narrow(T, e).decision), Array(5).fill('whole'));
  const miss = jq.narrow(T, '.issuez');
  eq('EQ-miss', [miss.reason, miss.message], ['jq-miss', "jq: 'issuez' not found at top level; keys: total, issues, @type, 2fa"]);
  eq('EQ-partial-miss-is-null', val('.issues[].fields.status.name'), ['Open', 'Done', null]);
  eq('EQ-not-json', jq.narrow('plain text, not json', '.a').reason, 'jq-not-json');
  eq('EQ-precision', jq.narrow('{"id":12345678901234567890}', '.id').reason, 'number-precision');
  eq('EQ-jsonl-and-fence', [jq.narrow('{"k":1}\n{"k":2}\n', '.[].k').value, jq.narrow(`Result:\n\`\`\`json\n{"a":{"b":7},"pad":"${'p'.repeat(200)}"}\n\`\`\`\n`, '.a.b').value], [[1, 2], 7]);
  eq('EQ-text-is-json', jq.narrow(T, '.issues[0].fields').text, '{"status":{"name":"Open"},"labels":["x"]}');
  // Inherited members (Object.prototype, an array's or a string's length) are not keys of the document.
  eq('EQ-own-members-only', ['.constructor', '.__proto__', '.issues[0].constructor', '.issues.length', '.toString', '.issues[0].key.length'].map((e) => jq.narrow(T, e).reason), Array(6).fill('jq-miss'));
  eq('EQ-own-proto-key', jq.narrow('{"__proto__":{"a":1},"b":2}', '.__proto__.a').value, 1);
  eq('EQ-inherited-in-fan-misses', val('.issues[].constructor'), 'jq-miss');
  let long = null;
  try { long = jq.narrow(T, Array(130000).fill('.').join('|')).decision; } catch (e) { long = String(e); }
  eq('EQ-long-pipe', long, 'whole');
  let threw = null;
  try { for (const g of [undefined, null, 42, '', '{', '[]']) for (const e of [undefined, '', '.a', '|', ',,']) jq.narrow(g, e); } catch (e) { threw = e; }
  check('EQ-never-throws', threw === null, String(threw));
}

// EG — guarantees
{
  const circular = {};
  circular.self = circular;
  const garbage = [
    ['undefined', undefined], ['null', null], ['number', 42], ['empty-object', {}], ['circular', { data: circular }],
    ['random-buffer', { data: Buffer.from(Array.from({ length: 4096 }, (_, i) => (i * 7919) % 256)) }],
    ['brace-flood', { data: '{'.repeat(1e6) }], ['bad-profile', { data: 'x' }, { profile: 'z' }],
    ['bad-option-type', { data: 'x' }, { plainBytes: 'many' }], ['bad-engine', { data: 'x' }, { engines: ['zip'] }],
    ['number-data', { data: 7 }], ['too-large', { data: 'x'.repeat(2048) }, { maxInputBytes: 1024 }],
  ];
  for (const [name, input, opts] of garbage) {
    let r;
    let threw = null;
    try { r = compress(input, opts); } catch (e) { threw = e; }
    check(`EG-${name}-no-throw`, threw === null, String(threw));
    check(`EG-${name}-shape`, r && r.v === 1 && ['compressed', 'passthrough', 'refused'].includes(r.decision) && typeof r.text === 'string' && Array.isArray(r.warnings) && r.stats && typeof r.stats.bytesIn === 'number', JSON.stringify(r && { ...r, text: undefined }));
    if (r && r.decision !== 'compressed') check(`EG-${name}-reason`, typeof r.reason === 'string' && r.reason.length > 0, JSON.stringify(r.reason));
  }
  eq('EG-refusals', [compress(undefined).reason, compress({ data: circular }).reason, compress({ data: 'x' }, { profile: 'z' }).reason, compress({ data: 'x'.repeat(2048) }, { maxInputBytes: 1024 }).reason, compress({ data: PNG }).reason],
    ['bad-input', 'bad-input', 'bad-option', 'too-large', 'binary']);
  for (const [name, data] of [['undefined', undefined], ['number', 42], ['object', { a: 1 }], ['buffer', PNG]]) {
    let threw = null;
    try { sniff({ data }); sniff(data); } catch (e) { threw = e; }
    check(`EG-sniff-${name}-no-throw`, threw === null, String(threw));
  }
  eq('EG-peek', [peek(JQL).format, peek(PAGE).format, peek(null).format], ['json', 'html', 'text']);

  const strip = (r) => ({ ...r, stats: { ...r.stats, ms: 0 } });
  for (const [name, data, o, hint] of [['jql', JQL], ['page', PAGE], ['log', APPLOG], ['grep', GREP, { engines: ['text'] }], ['figma', fx('figma-design-context.jsx')], ['figma-nodes', REST, {}, { variables: VARS }], ['nodes-cards', JSON.stringify(CARDS)]]) {
    const a = compress({ data, hint }, { ...O, ...(o || {}) });
    const b = compress({ data, hint }, { ...O, ...(o || {}) });
    eq(`EG-deterministic-${name}`, strip(a), strip(b));
  }

  // Never writes: every fs write path throws, and the EC rows still pass.
  const names = ['writeFileSync', 'writeFile', 'appendFileSync', 'appendFile', 'openSync', 'open', 'mkdirSync', 'mkdir', 'renameSync', 'createWriteStream', 'writeSync', 'unlinkSync'];
  const saved = {};
  for (const n of names) { saved[n] = fs[n]; fs[n] = () => { throw new Error(`EG: fs.${n} called`); }; }
  const before = pass;
  const failBefore = fail;
  let threw = null;
  let again;
  try { again = ecRows(); } catch (e) { threw = e; }
  for (const n of names) fs[n] = saved[n];
  check('EG-no-fs-writes', threw === null && fail === failBefore && pass > before, String(threw));
  check('EG-spill-returned-not-written', again && again.jql.spill && again.jql.spill.payload === JQL, 'no spill in the result');
}

// EG — flat input of 130,000 lines or columns: a call that takes one argument for each overflows the stack near 120,000
{
  const N = 130000;
  const run = (line, n = N) => Array(n).fill(line);
  {
    // Head, focus range and tail each keep at least N lines.
    const gap = 50000;
    const doc = [...run('x'), ...run('x', gap), 'needle', ...run('x'), 'needle', ...run('xxxxxx', gap + 2 * N)];
    const r = compress({ data: doc.join('\n'), hint: { focus: 'needle' } }, { ...O, engine: 'text', budgetBytes: 12 * N });
    const marks = r.text.split('\n').flatMap((l, i) => (l.startsWith('[slim: ') ? [[i, Number(l.match(/^\[slim: ([\d,]+) of/)[1].replace(/,/g, ''))]] : []));
    const [[a, hidA], [b, hidB]] = marks.length === 2 ? marks : [[0, 0], [0, 0]];
    eq('EG-flat-focus-window', [r.decision, a, b - a - 1, r.text.split('\n').length - b - 1 >= N], ['compressed', N, N + 2, true]);
    const kept = [...doc.slice(0, a), ...doc.slice(a + hidA, a + hidA + b - a - 1), ...doc.slice(a + hidA + b - a - 1 + hidB)];
    check('EG-flat-focus-window-verbatim', r.text.split('\n').filter((l) => !l.startsWith('[slim: ')).join('\n') === kept.join('\n'), 'a line was lost or moved');
  }
  const tsc = Array.from({ length: 1500 }, (_, i) => `src/f${i % 40}.ts(${i + 1},5): error TS2322: Type 'A${i % 7}' is not assignable to type 'B'.`);
  // The report on N lines is the report on three of them with the run repeated.
  for (const [name, input, line] of [
    ['summary', (n) => [...tsc, ...run('Found 3 errors.', n)], 'Found 3 errors.'],
    ['detail', (n) => [...tsc, 'src/z.ts(1,1): error TS9999: Deep.', ...run('  a      ', n)], '    a'],
  ]) {
    const [few, many] = [3, N].map((n) => compress({ data: input(n).join('\n') }, O));
    eq(`EG-flat-lint-${name}`, [few.decision, few.text.split(line).length, many.decision, many.reason], ['compressed', 4, 'compressed', undefined]);
    check(`EG-flat-lint-${name}-verbatim`, many.text === few.text.replace(run(line, 3).join('\n'), () => run(line).join('\n')), many.text.slice(0, 80));
  }
  {
    // One name longer than all the others together makes the histogram the longer form: the directory stays listed.
    const names = [...Array.from({ length: N }, (_, i) => `${i}.b`), `x.${'y'.repeat(12 * N)}`];
    const r = compress({ data: [...names.map((n) => `d/${n}`), ...Array.from({ length: 50 }, (_, i) => `e/f${i}.js`)].join('\n') }, O);
    eq('EG-flat-listing', [r.engine, r.decision, r.text.includes(`\n${names.map((n) => `  ${n}`).join('\n')}\n`)], ['listing', 'compressed', true]);
  }
  {
    // The BOM hides the opening quote from the 64 KB scan, so the first name may be longer than the scan and the
    // columns after it uncounted. That name also makes the input larger than one line per column.
    const r = compress({ data: `\uFEFF"${'a, b, c\n'.repeat(7 * N)}"${',h'.repeat(N)}\nv,1` }, O);
    eq('EG-flat-csv', [r.engine, r.decision, r.reason, r.text.split('\nh ').length - 1], ['csv', 'compressed', undefined, N]);
  }
}

// EP — parity
{
  const json = require(path.join(ENGINES, 'json.cjs'));
  const T = json.__test;
  const normJSON = (s) => { try { return JSON.stringify(JSON.parse(s)); } catch { return s; } };
  let byteExact = 0;
  let valueOnly = 0;
  const dir = path.join(ROOT, 'tests/parity/fixtures/smart_crusher');
  for (const f of readdirSync(dir).filter((x) => x.endsWith('.json')).sort()) {
    const p = JSON.parse(readFileSync(path.join(dir, f), 'utf8'));
    const cfg = { markerMode: 'ccr' };
    if (p.config && p.config.min_items_to_analyze != null) cfg.minItemsToAnalyze = p.config.min_items_to_analyze;
    const got = T.crush(p.input.content, cfg);
    const exp = p.output;
    const okByte = got.compressed === exp.compressed;
    const okVal = normJSON(got.compressed) === normJSON(exp.compressed);
    if (okByte) byteExact++; else if (got.wasModified === exp.was_modified && got.strategy === exp.strategy && okVal) valueOnly++;
    check(`EP-crush:${f.replace(/_[0-9a-f]{12}\.json$/, '')}`, got.wasModified === exp.was_modified && got.strategy === exp.strategy && (okByte || okVal), `strategy ${got.strategy} vs ${exp.strategy}`);
  }
  eq('EP-crush-counts', [byteExact, valueOnly], [16, 1]);
  const T0 = { maxItems: T.MAX_ITEMS_AFTER_CRUSH, first: T.FIRST_FRACTION, last: T.LAST_FRACTION, variance: T.VARIANCE_THRESHOLD };
  eq('EP-crush-constants', T0, { maxItems: 15, first: 0.3, last: 0.15, variance: 2 });

  const log = require(path.join(ENGINES, 'log.cjs'));
  const MAP = {
    dedupe_warnings: 'dedupeWarnings', enable_ccr: 'enableCcr', error_context_lines: 'errorContextLines', keep_first_error: 'keepFirstError',
    keep_last_error: 'keepLastError', keep_summary_lines: 'keepSummaryLines', max_errors: 'maxErrors', max_stack_traces: 'maxStackTraces',
    max_total_lines: 'maxTotalLines', max_warnings: 'maxWarnings', min_lines_for_ccr: 'minLinesForCcr', stack_trace_max_lines: 'stackTraceMaxLines',
  };
  const ldir = path.join(ROOT, 'tests/parity/fixtures/log_compressor');
  let upstreamExact = 0;
  for (const f of readdirSync(ldir).filter((x) => x.endsWith('.json')).sort()) {
    const p = JSON.parse(readFileSync(path.join(ldir, f), 'utf8'));
    const cfg = { ccrStore: true };
    for (const [k, v] of Object.entries(p.config || {})) if (MAP[k]) cfg[MAP[k]] = v;
    if (log.compressLog(p.input, cfg).compressed === p.output.compressed) upstreamExact++;
  }
  eq('EP-log-upstream-byte-exact', upstreamExact, 19);
}

// ESP — data spans inside a pasted prompt (spans.cjs): kinds, offsets, prose never a span, already-slim skipped
{
  const { spans, jsonBlobs } = lib;
  const ISSUES = JSON.stringify({ issues: Array.from({ length: 300 }, (_, i) => ({ key: `ACME-${i}`, status: 'open' })) }, null, 2);
  const LOG = Array.from({ length: 400 }, (_, i) => `2026-10-08T10:00:${String(i % 60).padStart(2, '0')}Z ${i % 5 ? 'INFO' : 'WARN'} job ${i} took ${i % 90} ms`).join('\n');
  const ROWS = Array.from({ length: 400 }, (_, i) => JSON.stringify({ id: i, sku: `SKU-${i % 40}` })).join('\n');
  const PAGE_DOC = `<!doctype html>\n<html><head><title>T</title></head>\n<body>\n${'<p>synthetic paragraph</p>\n'.repeat(500)}</body></html>`;
  const parts = ['Look at this:\n', ISSUES, '\n\nthen the log\n', LOG, '\n\nrows:\n', ROWS, '\n\npage:\n', PAGE_DOC, '\n\nwhy?'];
  const text = parts.join('');
  const got = spans(text);
  eq('ESP-kinds', got.map((x) => x.kind), ['json', 'log', 'jsonl', 'html']);
  eq('ESP-offsets', got.map((x) => text.slice(x.start, x.end)), [ISSUES, LOG, ROWS, PAGE_DOC]);
  check('ESP-ordered', got.every((x, i) => i === 0 || got[i - 1].end <= x.start), JSON.stringify(got));
  eq('ESP-prose', spans('Plain prose, nothing else. '.repeat(1000)), []);
  eq('ESP-small', spans(`a ${JSON.stringify({ a: 'x'.repeat(4000) })} b ${'words '.repeat(3000)}`), []);
  const fenced = `notes\n\`\`\`\n${LOG}\n\`\`\`\nend`;
  const f = spans(fenced);
  eq('ESP-fence-body', f.map((x) => [x.kind, fenced.slice(x.start, x.end) === LOG]), [['log', true]]);
  const code = `\`\`\`ts\n${Array.from({ length: 900 }, (_, i) => `const v${i} = ${i};`).join('\n')}\n\`\`\``;
  eq('ESP-fenced-code', spans(code), []);
  eq('ESP-already-slim-after', spans(`${ISSUES}\n\nslim: compressed 1 B → 1 B (−0.0%)\n\n<<full=/x original_result>>`), []);
  eq('ESP-already-slim-inside', spans(`${ISSUES.replace('"ACME-0"', '"<<full=/x/slim-prompt-1.json original_result>>"')}`), []);
  const truncated = `{"issues": [${ISSUES}, ${'{"k": 1}, '.repeat(1200)}`;
  eq('ESP-truncated-paste-rail', spans(truncated).filter((x) => x.kind === 'json'), []);
  const adv = '{"a":'.repeat(200000);
  const t0 = Date.now();
  eq('ESP-adversarial-bails', [spans(adv), jsonBlobs(adv).bailed], [[], true]);
  check('ESP-adversarial-fast', Date.now() - t0 < 3000, `${Date.now() - t0} ms`);
  eq('ESP-min', spans(text, { min: 1e9 }), []);
  eq('ESP-deterministic', JSON.stringify(spans(text)), JSON.stringify(got));
  for (const [name, ask] of [['spaces', '    why does worker-3 keep timing out here? please check'], ['tab', '\twhy does worker-3 keep timing out?'], ['at', '    at what point does it fail?']]) {
    const t = `${LOG}\n${ask}`;
    eq(`ESP-log-indented-question:${name}`, spans(t).map((x) => [x.kind, t.slice(x.start, x.end) === LOG, t.slice(x.end)]), [['log', true, `\n${ask}`]]);
  }
  const FRAMES = '\n    at Worker.run (/srv/app/worker.js:12:7)\n    at async Pool.next (/srv/app/pool.js:40:3)\n\tat com.acme.Job.call(Job.java:88)\n\t... 12 more';
  const traced = `${LOG}${FRAMES}\n\nwhy?`;
  eq('ESP-log-stack-tail-kept', spans(traced).map((x) => traced.slice(x.start, x.end)), [`${LOG}${FRAMES}`]);
  const trailing = `page:\n${PAGE_DOC} why is the header missing?`;
  eq('ESP-html-ends-at-tag', spans(trailing).map((x) => [x.kind, trailing.slice(x.start, x.end) === PAGE_DOC, trailing.slice(x.end)]), [['html', true, ' why is the header missing?']]);
  eq('ESP-jsonBlobs-unclosed', jsonBlobs(`x ${ISSUES.slice(0, -2)} y ${'z'.repeat(9000)}`, 8192).openAt, 2);
}

// EF — the committed fixtures are the generators' output
eq('EF-page', gen('make-page.cjs') === PAGE, true);
eq('EF-app-log', gen('make-log.cjs') === APPLOG, true);
eq('EF-jql-nodes', gen('make-jql-nodes.cjs') === fx('jql-nodes-ELC.json'), true);
check('EF-orders-size', bytes(ORDERS) < 256 * 1024 && bytes(ORDERS) > 150 * 1024 && JSON.parse(ORDERS).orders.length === 240, String(bytes(ORDERS)));

// EL — the layer is pure, except media-backend.cjs: every other file refuses to require it, so no other
// entry can load fs, path or child_process
{
  const banned = /\bprocess\.|require\(['"](node:)?(fs|fs\/promises|os|child_process|net|http|https|worker_threads|readline)['"]\)|\bset(Timeout|Interval|Immediate)\b|\bglobalThis\b/;
  const files = readdirSync(ENGINES).filter((f) => f.endsWith('.cjs'));
  check('EL-files', ['index.cjs', 'registry.cjs', 'sniff.cjs', 'json.cjs', 'log.cjs', 'html.cjs', 'figma.cjs', 'figma-nodes.cjs', 'adf.cjs', 'media.cjs', 'media-backend.cjs', 'jq.cjs', 'spans.cjs', 'text-window.cjs', 'util.cjs'].every((f) => files.includes(f)), files.join(' '));
  for (const f of files) {
    const src = readFileSync(path.join(ENGINES, f), 'utf8');
    const reqs = [...src.matchAll(/require\(['"]([^'"]+)['"]\)/g)].map((m) => m[1]);
    check(`EL-literal-requires-${f}`, (src.match(/\brequire\(/g) || []).length === reqs.length, 'a require() without a literal name');
    if (f === 'media-backend.cjs') {
      check(`EL-requires-${f}`, reqs.every((r) => ['fs', 'path', 'child_process'].includes(r) || /^\.\/(codec\/)?[\w-]+\.cjs$/.test(r)), reqs.join(' '));
      continue;
    }
    check(`EL-pure-${f}`, !banned.test(src), (banned.exec(src) || [])[0]);
    check(`EL-requires-${f}`, reqs.every((r) => r === 'crypto' || (/^\.\/[\w-]+\.cjs$/.test(r) && r !== './media-backend.cjs')), reqs.join(' '));
  }
  check('EL-contract-doc', readFileSync(path.join(ENGINES, 'CONTRACT.md'), 'utf8').includes('compress(input, options)'), 'CONTRACT.md');
}

// EK — the npm manifest: Node parses it on every relative require from this folder, so it must stay valid
{
  const pkg = JSON.parse(readFileSync(path.join(ENGINES, 'package.json'), 'utf8'));
  eq('EK-package-name', [pkg.name, pkg.private], ['slim-engines', true]);
  check('EK-package-major', /^\d+\.\d+\.\d+$/.test(pkg.version) && Number(pkg.version.split('.')[0]) === lib.VERSION, `${pkg.version} vs Result.v ${lib.VERSION}`);
  eq('EK-package-no-install', Object.keys(pkg).filter((k) => k === 'scripts' || /dependencies/i.test(k)), []);
  eq('EK-package-node', pkg.engines, { node: '>=22' });
  // TypeScript 5 with `module: commonjs` reads no `exports`: it finds an entry's types by the entry's name
  eq('EK-types-commonjs', pkg.typesVersions, { '*': { '*': ['*.d.cts'] } });
  for (const f of pkg.files.filter((g) => !g.includes('*'))) check(`EK-files-${f}`, existsSync(path.join(ENGINES, f)), 'missing');
  for (const [entry, target] of Object.entries(pkg.exports)) {
    const file = path.join(ENGINES, target);
    const types = file.replace(/\.cjs$/, '.d.cts');
    check(`EK-entry-${entry}`, existsSync(file) && existsSync(types), target);
    eq(`EK-types-by-name-${entry}`, target, entry === '.' ? './index.cjs' : `${entry}.cjs`);
    const esm = await import(pathToFileURL(file));
    eq(`EK-esm-${entry}`, Object.keys(require(file)).filter((k) => !(k in esm)), []);
    const dts = readFileSync(types, 'utf8');
    const declared = [...dts.matchAll(/^export (?:function|const) (\w+)/gm)].map((m) => m[1]);
    const passedOn = [...dts.matchAll(/^export \{([^}]*)\}/gm)].flatMap((m) => m[1].split(',').map((n) => n.trim()));
    eq(`EK-types-${entry}`, [...declared, ...passedOn].sort(), Object.keys(require(file)).sort());
  }
}

// EK — the option names of index.d.cts are the option rows of CONTRACT.md §1
{
  const dts = readFileSync(path.join(ENGINES, 'index.d.cts'), 'utf8');
  const fields = [...((/export interface Options \{([^}]*(?:\{[^}]*\}[^}]*)*)\n\}/.exec(dts) || [])[1] || '').matchAll(/^ {2}(\w+)\?:/gm)].map((m) => m[1]);
  const doc = readFileSync(path.join(ENGINES, 'CONTRACT.md'), 'utf8');
  const table = doc.slice(doc.indexOf('`options` (all optional)'), doc.indexOf('## 2. Detection'));
  eq('EK-types-options', fields.sort(), [...table.matchAll(/^\| `(\w+)` \|/gm)].map((m) => m[1]).sort());
}

// ER — registry.cjs is the one engine table; the hooks module and the types cannot require it, so
// their literal id lists are pinned to it here (order-free: parallel additions merge in any order).
{
  const { ROWS } = require(path.join(ENGINES, 'registry.cjs'));
  const ids = ROWS.map((r) => r.id);
  eq('ER-ids', lib.ENGINES, ids);
  eq('ER-unique', new Set(ids).size, ids.length);
  for (const r of ROWS) {
    check(`ER-row-${r.id}`, typeof r.module.run === 'function' && ['.json', '.txt'].includes(r.ext) && typeof r.fit === 'boolean' && typeof r.stub === 'boolean' && typeof r.mcp === 'boolean', JSON.stringify({ ...r, module: typeof r.module }));
    eq(`ER-flags-${r.id}`, lib.REGISTRY[r.id], { ext: r.ext, fit: r.fit, stub: r.stub, mcp: r.mcp });
  }
  const SLIM = path.join(ROOT, 'plugins/slim');
  const src = (f) => readFileSync(path.join(SLIM, f), 'utf8');
  const quoted = (s) => [...String(s || '').matchAll(/'([^']+)'/g)].map((m) => m[1]).sort();
  const want = (...extra) => [...ids, ...extra].sort();
  eq('ER-node-hook', quoted((/export const ENGINES: readonly SlimEngine\[\] = \[([^\]]*)\]/.exec(src('hooks/mods/node-hook.ts')) || [])[1]), want('media', 'stub'));
  eq('ER-types', quoted((/export type SlimEngine = ([^\n]*)/.exec(src('types/index.d.ts')) || [])[1]), want('media', 'stub'));
  eq('ER-package-types', quoted((/export type EngineId = ([^\n]*)/.exec(src('scripts/engines/index.d.cts')) || [])[1]), want());
  eq('ER-view', quoted((/export const VIEW_ENGINES = \[([^\]]*)\] as const/.exec(src('hooks/mods/view.ts')) || [])[1]), want('media'));
  // Every compressed result is spilled under its engine's suffix.
  for (const [data, engine] of [[JQL, 'json'], [APPLOG, 'log'], [ADF, 'adf']]) {
    const r = compress({ data }, { ...O, engine });
    check(`ER-ext-${engine}`, r.decision === 'compressed' && r.spill.suggestedName.endsWith(lib.REGISTRY[engine].ext), r.decision);
  }
}

// EX — the CONTRACT.md microservice example, run as written (its import pointed at this checkout, port 0)
async function serverExample() {
  const doc = readFileSync(path.join(ENGINES, 'CONTRACT.md'), 'utf8');
  const m = /<!-- example:server -->\s*```js\n([\s\S]*?)```/.exec(doc);
  check('EX-found', !!m, 'no example:server block in CONTRACT.md');
  if (!m) return;
  check('EX-ten-lines', m[1].trim().split('\n').length <= 12, `${m[1].trim().split('\n').length} lines`);
  const T = realpathSync(mkdtempSync(path.join(tmpdir(), 'slim-ex-')));
  const file = path.join(T, 'server.mjs');
  const src = m[1].replace("'./engines/index.cjs'", JSON.stringify(path.join(ENGINES, 'index.cjs')));
  check('EX-rewrites', src !== m[1] && src.includes('process.env.PORT'), 'the example no longer has the import the test rewrites, or no PORT');
  writeFileSync(file, src);
  const child = spawn('node', [file], { env: { PATH: process.env.PATH, PORT: '0' }, stdio: ['ignore', 'pipe', 'pipe'] });
  try {
    const port = await new Promise((resolve, reject) => {
      let out = '';
      const t = setTimeout(() => reject(new Error('no port line')), 10000);
      child.stdout.on('data', (d) => { out += d; const p = /:(\d+)/.exec(out); if (p) { clearTimeout(t); resolve(Number(p[1])); } });
      child.on('exit', (c) => reject(new Error(`exit ${c}`)));
    });
    const reply = await new Promise((resolve, reject) => {
      const req = http.request({ host: '127.0.0.1', port, method: 'POST', path: '/', headers: { 'content-type': 'text/html' } }, (res) => {
        let body = '';
        res.on('data', (d) => { body += d; });
        res.on('end', () => resolve(body));
      });
      req.on('error', reject);
      req.end(PAGE);
    });
    const r = JSON.parse(reply);
    eq('EX-reply', [r.v, r.engine, r.decision, r.text.startsWith('# Northwind')], [1, 'html', 'compressed', true]);
  } catch (e) {
    check('EX-run', false, String(e));
  } finally {
    child.kill();
    rmSync(T, { recursive: true, force: true });
  }
}
await serverExample();

// EX — the CONTRACT.md delivery example, run as written: stdin page → compressed text + a handle to the spill it wrote
{
  const doc = readFileSync(path.join(ENGINES, 'CONTRACT.md'), 'utf8');
  const m = /<!-- example:delivery -->\s*```js\n([\s\S]*?)```/.exec(doc);
  check('EX-delivery-found', !!m, 'no example:delivery block in CONTRACT.md');
  if (m) {
    const T = realpathSync(mkdtempSync(path.join(tmpdir(), 'slim-exd-')));
    const file = path.join(T, 'delivery.cjs');
    const src = m[1].replace("'./engines/index.cjs'", JSON.stringify(path.join(ENGINES, 'index.cjs')));
    writeFileSync(file, src);
    const r = spawnSync('node', [file], { input: PAGE, env: { PATH: process.env.PATH, TMPDIR: T }, encoding: 'utf8' });
    const handle = /<<full=(\S+) original_result>>\n$/.exec(r.stdout || '');
    eq('EX-delivery-run', [r.status, (r.stdout || '').startsWith('# Northwind'), !!handle && existsSync(handle[1]) && readFileSync(handle[1], 'utf8') === PAGE],
      [0, true, true]);
    rmSync(T, { recursive: true, force: true });
  }
}

// ED — the vendored JPEG decoder on a 16×8 sips baseline JPEG (left half #c82828, right half #2828c8):
// colours, EXIF orientation via an injected APP1, refusals
{
  const { decode } = require(path.join(ENGINES, 'codec/jpeg-decode.cjs'));
  const JPG = Buffer.from('/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAAIABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwABAQEBAQECAQECAwICAgMEAwMDAwQFBAQEBAQFBgUFBQUFBQYGBgYGBgYGBwcHBwcHCAgICAgJCQkJCQkJCQkJ/9sAQwEBAQECAgIEAgIECQYFBgkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJ/90ABAAB/9oADAMBAAIRAxEAPwD8v6+D6+8K+D6/tT9j3/zUX/cr/wC7J/oZ+1R/5kP/AHM/+4D/2Q==', 'base64');
  const exif = (o, jpg = JPG) => {
    const tiff = Buffer.from([0x4d, 0x4d, 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, o, 0, 0, 0, 0, 0, 0, 0, 0]);
    const body = Buffer.concat([Buffer.from('Exif\0\0', 'latin1'), tiff]);
    const seg = Buffer.from([0xff, 0xe1, 0, 0]);
    seg.writeUInt16BE(body.length + 2, 2);
    return Buffer.concat([jpg.subarray(0, 2), seg, body, jpg.subarray(2)]);
  };
  const mean = (r, x0, y0, x1, y1) => {
    const s = [0, 0, 0];
    for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) for (let k = 0; k < 3; k++) s[k] += r.rgb[(y * r.w + x) * 3 + k];
    const n = (x1 - x0) * (y1 - y0);
    return s.map((v) => v / n);
  };
  const near = (a, b) => a.every((v, i) => Math.abs(v - b[i]) <= 3);
  const RED = [200, 40, 40], BLUE = [40, 40, 200];
  const r = decode(JPG);
  eq('ED-dims', [r.w, r.h, r.rgb && r.rgb.length], [16, 8, 16 * 8 * 3]);
  check('ED-colour', near(mean(r, 0, 0, 8, 8), RED) && near(mean(r, 8, 0, 16, 8), BLUE), JSON.stringify([mean(r, 0, 0, 8, 8), mean(r, 8, 0, 16, 8)]));
  // A 32×16 JPEG of four 16×8 quadrants A B / C D; each orientation's upright quadrants, read clockwise from the top left.
  const Q = { A: [200, 40, 40], B: [40, 40, 200], C: [40, 200, 40], D: [220, 220, 40] };
  const quad = Buffer.alloc(32 * 16 * 3);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 32; x++) Q[y < 8 ? (x < 16 ? 'A' : 'B') : x < 16 ? 'C' : 'D'].forEach((v, k) => { quad[(y * 32 + x) * 3 + k] = v; });
  const QJ = require(path.join(ENGINES, 'codec/jpeg-encode.cjs')).encode({ w: 32, h: 16, rgb: quad }, 90);
  const UPRIGHT = { 1: 'ABCD', 2: 'BADC', 3: 'DCBA', 4: 'CDAB', 5: 'ACBD', 6: 'CADB', 7: 'DBCA', 8: 'BDAC' };
  const quadrants = (o) => {
    const q = decode(exif(o, QJ));
    const hw = q.w / 2, hh = q.h / 2;
    const names = [[0, 0], [hw, 0], [0, hh], [hw, hh]].map(([x, y]) => Object.keys(Q).find((n) => near(mean(q, x + 2, y + 2, x + hw - 2, y + hh - 2), Q[n])) || '?');
    return `${q.w}x${q.h} ${names.join('')}`;
  };
  eq('ED-orient-all', [1, 2, 3, 4, 5, 6, 7, 8].map(quadrants), [1, 2, 3, 4, 5, 6, 7, 8].map((o) => `${o >= 5 ? '16x32' : '32x16'} ${UPRIGHT[o]}`));
  const big = Buffer.from(JPG);
  const sof = big.indexOf(Buffer.from([0xff, 0xc0]));
  big.writeUInt16BE(8000, sof + 5); big.writeUInt16BE(8000, sof + 7);
  // The 512 MB budget: a 4:4:4 JPEG decodes at 24 MP and is refused at 27 MP.
  const J27 = require(path.join(ENGINES, 'codec/jpeg-encode.cjs')).encode({ w: 6000, h: 4500, rgb: Buffer.alloc(6000 * 4500 * 3, 90) }, 60);
  const J24 = Buffer.from(J27);
  J24.writeUInt16BE(4000, J24.indexOf(Buffer.from([0xff, 0xc0])) + 5);
  const d24 = decode(J24);
  eq('ED-budget-444', [d24.refused || `${d24.w}x${d24.h}`, decode(J27)], ['6000x4000', { refused: 'jpeg-too-large' }]);
  eq('ED-refuse', [decode(big), decode(Buffer.from('not a jpeg')), decode(JPG.subarray(0, 300))],
    [{ refused: 'jpeg-too-large' }, { refused: 'jpeg-decode-failed' }, { refused: 'jpeg-decode-failed' }]);
}

console.log(`slim engines: ${pass} passed, ${fail} failed`);
if (fail) { console.log(failures.join('\n')); process.exitCode = 1; }
