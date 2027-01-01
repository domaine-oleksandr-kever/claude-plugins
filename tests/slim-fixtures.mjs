#!/usr/bin/env node
// Suite for plugins/slim/scripts/slim.cjs — slim's Claude Code delivery — run end to end on the real
// fixtures in tests/fixtures/ and on synthetic inputs built inline: decisions, restored result shapes,
// records and the report, per channel. Every case spawns the core in its own temp dir with an explicit
// env, so a developer's exported SLIM_* never reaches it and no row writes to the real report log. The engines themselves are tested as pure functions in tests/slim-engines.mjs.
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import {
  readFileSync, writeFileSync, mkdtempSync, mkdirSync, rmSync, existsSync, readdirSync, realpathSync,
  utimesSync, copyFileSync, unlinkSync, symlinkSync, statSync, chmodSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

const ROOT = realpathSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..'));
const SCRIPTS = path.join(ROOT, 'plugins/slim/scripts');
const SLIM = path.join(SCRIPTS, 'slim.cjs');
const MODS = path.join(ROOT, 'plugins/slim/hooks/mods');
const BOUND = 32768 + 1200;
const FIX = path.join(ROOT, 'tests/fixtures');
const LOG = 'slim-debug.log';

// The envelope the hooks module sends, keys in its order (agentId, pre, bytes_in, bash_output_max_chars only when set).
const ENVELOPE_KEYS = ['v', 'channel', 'tool', 'tool_use_id', 'tool_input', 'tool_response', 'is_error', 'cwd', 'session_id', 'agentId', 'pre', 'bytes_in', 'bash_output_max_chars'];
const M1_KEYS = ENVELOPE_KEYS.slice(0, 9);
const CHANNELS = ['mcp', 'bash', 'read', 'webfetch', 'websearch', 'grep', 'agent', 'attachment', 'prompt', 'lookup', 'view'];
const ENGINES = [...createRequire(import.meta.url)(path.join(SCRIPTS, 'engines/index.cjs')).ENGINES, 'media', 'stub'];

const F1 = readFileSync(path.join(FIX, 'jql-search-ELC.json'), 'utf8');
const F2 = JSON.parse(readFileSync(path.join(FIX, 'mcp-envelope-jira.json'), 'utf8'));
const F3 = readFileSync(path.join(FIX, 'figma-design-context.jsx'), 'utf8');
const F4 = readFileSync(path.join(FIX, 'jira-issue-ELC-104.json'), 'utf8');
const F5 = readFileSync(path.join(FIX, 'figma-metadata-3326-39542.xml'), 'utf8');
const REST = readFileSync(path.join(FIX, 'figma-node-rest.json'), 'utf8');
// Three re-id'd copies of the fixture's frame: its node tree (~90 KB) is over every egress cap.
const REST_BIG = (() => {
  const v = JSON.parse(REST);
  const doc = Object.values(v.nodes)[0].document;
  const reid = (n, k) => ({ ...n, id: `${n.id}~${k}`, children: (n.children || []).map((c) => reid(c, k)) });
  doc.children = [0, 1, 2].flatMap((k) => doc.children.map((c) => reid(c, k)));
  return JSON.stringify(v);
})();
// The fixture's frame with 500 distinct direct children: even the root and its children are over every
// egress cap, so no depth fold fits.
const REST_WIDE = (() => {
  const v = JSON.parse(REST);
  const doc = Object.values(v.nodes)[0].document;
  doc.children = Array.from({ length: 500 }, (_, i) => ({ id: `9:${i}`, name: `Slot ${i} of the wide frame`, type: 'FRAME', absoluteBoundingBox: { x: i, y: 0, width: 10 + i, height: 20 } }));
  return JSON.stringify(v);
})();

let pass = 0;
let fail = 0;
const failures = [];
function check(name, cond, detail) {
  if (cond) pass++;
  else { fail++; failures.push(`[${name}] ${detail || ''}`); }
}
const eq = (name, actual, expected) => check(name, JSON.stringify(actual) === JSON.stringify(expected),
  `\n  expected: ${JSON.stringify(expected)}\n  actual:   ${JSON.stringify(actual)}`);

const TEMPS = [];
const LOG_DIRS = [];
function newT() {
  const T = realpathSync(mkdtempSync(path.join(tmpdir(), 'slimfx-')));
  TEMPS.push(T);
  return T;
}

function envFor(T, extra = {}) {
  const env = {
    PATH: process.env.PATH, HOME: `${T}/home`, XDG_CONFIG_HOME: `${T}/xdg`, CLAUDE_CONFIG_DIR: `${T}/cfg`,
    SLIM_DIR: `${T}/spill`, SLIM_DEBUG: '2', ...extra,
  };
  for (const k of Object.keys(env)) if (env[k] === undefined) delete env[k];
  return env;
}

function envelope(T, response, extra = {}) {
  const all = {
    v: 1, channel: 'mcp', tool: 'mcp__x__y', tool_use_id: 'toolu_fx', tool_input: {}, tool_response: response,
    is_error: false, cwd: T, session_id: 's1', ...extra,
  };
  const out = {};
  for (const k of ENVELOPE_KEYS) if (all[k] !== undefined) out[k] = all[k];
  return out;
}

// The hooks module's parseOut rules, restated: what the core prints must survive them.
function contractProblem(a) {
  if (!a || typeof a !== 'object' || Array.isArray(a) || typeof a.decision !== 'string') return 'decision is not a string';
  const r = a.record;
  if (!r || typeof r.bytes_in !== 'number' || typeof r.bytes_out !== 'number' || typeof r.ms !== 'number') return 'record bytes_in/bytes_out/ms not numeric';
  if (a.decision === 'compressed' || a.decision === 'stubbed') {
    if (!('result' in a)) return 'no result';
    if (!ENGINES.includes(r.engine)) return `engine ${r.engine}`;
  } else if (r.engine !== null) return `engine ${r.engine} on ${a.decision}`;
  return null;
}

function spawn(T, input, { extra = {}, args = [], script = SLIM, cwd = T } = {}) {
  const env = envFor(T, extra);
  if (env.SLIM_DIR) LOG_DIRS.push(env.SLIM_DIR);
  return spawnSync('node', [script, ...args], { cwd, env, input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
}

// One tool result through the core → its parsed answer (null when stdout is not JSON).
function call(name, T, env, extra) {
  const r = spawn(T, JSON.stringify(env), { extra });
  check(`${name}-exit`, r.status === 0, `exit ${r.status} stderr=${r.stderr}`);
  let a = null;
  try { a = JSON.parse(r.stdout); } catch (_) {}
  const problem = contractProblem(a);
  check(`${name}-contract`, problem === null, `${problem}: ${String(r.stdout).slice(0, 300)}`);
  return a || { record: {} };
}

function logLines(dir) {
  const f = path.join(dir, LOG);
  if (!existsSync(f)) return [];
  return readFileSync(f, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
}
const textOf = (v) => (typeof v === 'string' ? v : JSON.stringify(v));
const handleOf = (s) => { const m = /<<full=(\S+) original_result>>$/.exec(s); return m ? m[1] : null; };
const mcpSpills = (dir) => (existsSync(dir) ? readdirSync(dir).filter((n) => /^slim-mcp-[0-9a-f]{16}(-[0-9a-f]+)?\.json$/.test(n)) : []);
const FIGURE_OUT = /^slim: (?:compressed|stub) [\d,]+ B → ([\d,]+) B \(/m;
const figureOf = (t) => { const m = FIGURE_OUT.exec(t); return m ? Number(m[1].replace(/,/g, '')) : null; };
const bytes = (s) => Buffer.byteLength(s, 'utf8');
const old = (p) => { const t = new Date(Date.now() - 48 * 3600 * 1000); utimesSync(p, t, t); };

let F1_OUT = null;
{
  const T = newT();
  const a = call('F1', T, envelope(T, F1));
  eq('F1-decision', [a.decision, a.reason, a.record.engine], ['compressed', null, 'json']);
  const res = typeof a.result === 'string' ? a.result : '';
  check('F1-handle', /\n\n<<full=.*\/spill\/slim-mcp-[0-9a-f]{16}(-[0-9a-f]+)?\.json original_result>>$/.test(res), res.slice(-200));
  const h = handleOf(res);
  check('F1-spill-is-original', !!h && existsSync(h) && readFileSync(h, 'utf8') === F1, `spill ${h}`);
  check('F1-figure-shape', /^slim: compressed 110,794 B → [\d,]+ B \(−\d+\.\d%\)$/.test(a.figure || ''), a.figure);
  check('F1-figure-in-body', !!a.figure && res.includes(`\n\n${a.figure}\n\n`), 'figure not verbatim in the result');
  eq('F1-figure-is-size', figureOf(a.figure || ''), bytes(res));
  check('F1-under-30k', a.record.bytes_out < 30000 && a.record.bytes_out === bytes(res), `bytes_out ${a.record.bytes_out}`);
  F1_OUT = res;
}
{
  const T = newT();
  const a = call('F2', T, envelope(T, F2));
  eq('F2-decision', [a.decision, a.record.engine], ['compressed', 'json']);
  check('F2-shape', Array.isArray(a.result) && a.result.length === F2.length, 'block array length changed');
}
{
  const T = newT();
  const a = call('F3', T, envelope(T, [{ type: 'text', text: F3 }]));
  eq('F3-decision', [a.decision, a.record.engine], ['compressed', 'figma']);
}
// A stub limit no row fit can meet still stubs; the default one is met by the trim and fit stages.
{
  const T = newT();
  const a = call('F4', T, envelope(T, F4), { SLIM_STUB_BYTES: '4000' });
  eq('F4-decision', [a.decision, a.reason, a.record.engine], ['stubbed', 'weak-gain', 'stub']);
  const res = typeof a.result === 'string' ? a.result : '';
  check('F4-stub-header', res.startsWith('<<slim stub>> mcp__x__y returned '), res.slice(0, 80));
  check('F4-recipe-view', res.includes('mcp__slim__view({ path: ') && res.includes('windowed (offset/limit)') && !res.includes('json-slim'), 'recipe does not name the view tool and a windowed Read');
  check('F4-figure', (a.figure || '').startsWith('slim: stub ') && res.includes(a.figure), a.figure);
  const f = call('F4-fit', T, envelope(T, F4));
  eq('F4-fit-decision', [f.decision, f.reason, f.record.engine], ['compressed', null, 'json']);
  check('F4-fit-stages', ['trim', 'fit'].every((x) => (f.record.stages || []).includes(x)), JSON.stringify(f.record.stages));
}
// The Atlassian MCP's {issues:{nodes}} search: long markdown rows, no crush signal. Fitted under the stub limit, not stubbed.
{
  const T = newT();
  const JN = readFileSync(path.join(FIX, 'jql-nodes-ELC.json'), 'utf8');
  const tool = 'mcp__plugin_base_atlassian__searchJiraIssuesUsingJql';
  const a = call('JN', T, envelope(T, { content: [{ type: 'text', text: JN }] }, { tool }));
  eq('JN-decision', [a.decision, a.reason, a.record.engine], ['compressed', null, 'json']);
  const res = ((a.result || {}).content || [{}])[0].text || '';
  check('JN-not-stub', !res.includes('<<slim stub>>'), res.slice(0, 80));
  check('JN-stats-line', /^slim: compressed [\d,]+ B → [\d,]+ B \(−\d+\.\d%\)$/m.test(res) && res.includes(a.figure), a.figure);
  const h = handleOf(res);
  check('JN-handle', !!h && readFileSync(h, 'utf8') === JSON.stringify({ content: [{ type: 'text', text: JN }] }), `spill ${h}`);
  check('JN-stages', ['noise', 'trim', 'fit'].every((x) => (a.record.stages || []).includes(x)), JSON.stringify(a.record.stages));
  const body = res.slice(0, res.indexOf('\n\nslim: '));
  check('JN-under-limit', bytes(body) <= 32768, String(bytes(body)));
  const v = JSON.parse(body);
  const nodes = v.issues.nodes;
  const kept = nodes.filter((n) => n.key);
  const rowsCite = /<<full=(\S+) (\d+)_rows_offloaded>>/.exec(nodes[nodes.length - 1]._ccr_dropped || '');
  check('JN-rows-part', !!rowsCite && JSON.parse(readFileSync(rowsCite[1], 'utf8')).length === Number(rowsCite[2]) && kept.length + Number(rowsCite[2]) === 50, rowsCite && rowsCite[0]);
  eq('JN-ends-kept', [kept[0].key, kept[kept.length - 1].key], ['ELC-1401', 'ELC-1450']);
  const L = logLines(`${T}/spill`).filter((r) => r.tool === tool);
  check('JN-record-stages', L.length === 1 && L[0].stages.includes('trim') && L[0].decision === 'compressed', JSON.stringify(L.map((r) => [r.decision, r.stages])));
  // Two blocks share the limit: each is fitted to half, so their joined text is not stubbed either.
  const two = call('JN-two', T, envelope(T, { content: [{ type: 'text', text: JN }, { type: 'text', text: JN }] }, { tool }));
  const texts = ((two.result || {}).content || []).map((b) => b.text || '');
  check('JN-two-blocks', two.decision === 'compressed' && texts.length === 2 && bytes(texts[0]) <= 16384 && !texts.join('').includes('<<slim stub>>'), `${two.decision} ${texts.map(bytes)}`);
}
{
  const T = newT();
  // Figma get_metadata is XML: the xml engine drops the closing tags, every node id stays. This one saves
  // under 10%, so the result passes through whole (thin-gain) and leaves no spill behind.
  const a = call('F5', T, envelope(T, [{ type: 'text', text: F5 }]));
  eq('F5-decision', [a.decision, a.reason, a.record.engine], ['passthrough', 'thin-gain', null]);
  check('F5-no-spill', mcpSpills(`${T}/spill`).length === 0, readdirSync(`${T}/spill`).join(','));
  const ids = [...F5.matchAll(/ id="([^"]+)"/g)].map((m) => m[1]);
  const x = createRequire(import.meta.url)(path.join(SCRIPTS, 'engines/index.cjs')).compress({ data: F5 }, { engine: 'xml' });
  check('F5-every-id', x.decision === 'compressed' && ids.length > 40 && ids.every((id) => x.text.includes(`id="${id}"`)), `${ids.length} ids`);
  // Over the stub limit the alternative is a stub, not the whole result: any gain is kept.
  const ls = F5.trimEnd().split('\n');
  const copy = (k) => ls.slice(1, -1).map((l) => l.replace(/id="(\d+):(\d+)"/g, (_, p, n) => `id="${p}:${Number(n) + k * 100000}"`));
  const BIG = [ls[0], ...[0, 1, 2, 3, 4, 5].flatMap(copy), ...copy(9).slice(0, 20), ls[ls.length - 1]].join('\n');
  const b = call('F5-big', T, envelope(T, [{ type: 'text', text: BIG }]));
  eq('F5-big-decision', [b.decision, b.reason, b.record.engine], ['compressed', null, 'xml']);
  check('F5-big-size', bytes(BIG) > 32768, String(bytes(BIG)));
  const sm = call('F5-small', T, envelope(T, [{ type: 'text', text: [ls[0], ...[0, 1, 2, 3, 4].flatMap(copy), ls[ls.length - 1]].join('\n') }]));
  eq('F5-small-decision', [sm.decision, sm.reason], ['passthrough', 'thin-gain']);
}
// A Bash JSON output that only loses its indentation saves under 10%: it passes through whole.
{
  const T = newT();
  const rows = Array.from({ length: 40 }, (_, i) => ({ id: i, title: `Issue ${i} ${'lorem ipsum dolor sit amet '.repeat(3)}${i}`, body: `unique text ${i} `.repeat(12) }));
  const a = call('TG-bash', T, chEnv(T, 'bash', 'Bash', { command: 'cat rows.json' }, { stdout: JSON.stringify(rows, null, 1), stderr: '', interrupted: false, isImage: false }));
  eq('TG-bash-decision', [a.decision, a.reason], ['passthrough', 'thin-gain']);
}
{
  const T = newT();
  const a = call('F6', T, envelope(T, F1, { tool: 'mcp__plugin_figma_figma__get_metadata' }));
  eq('F6-tool-name-ignored', [a.decision, a.record.engine], ['compressed', 'json']);
}
// MCP text is sniffed with the guards: theme-check output quoting Liquid is template text, never a log.
{
  const T = newT();
  const TC = readFileSync(path.join(FIX, 'theme-check.txt'), 'utf8');
  const tool = 'mcp__plugin_base_shopify-dev-mcp__validate_theme';
  const a = call('MS1', T, envelope(T, [{ type: 'text', text: TC }], { tool }));
  eq('MS1-template-pass', [a.decision, a.reason, a.record.format], ['passthrough', 'template', 'text']);
  const big = call('MS1-stub', T, envelope(T, [{ type: 'text', text: TC }], { tool }), { SLIM_STUB_BYTES: '4096' });
  eq('MS1-template-stub', [big.decision, big.reason, big.record.engine], ['stubbed', 'template', 'stub']);
  const fenced = call('MS1-fence', T, envelope(T, [{ type: 'text', text: `Theme check found offenses:\n\`\`\`\n${TC}\`\`\`\n` }], { tool }));
  eq('MS1-fence-pass', [fenced.decision, fenced.reason], ['passthrough', 'template']);
  // A browser snapshot runs the a11y engine.
  const SNAP = readFileSync(path.join(FIX, 'playwright-snapshot.txt'), 'utf8');
  const s = call('MS2', T, envelope(T, { content: [{ type: 'text', text: SNAP }] }, { tool: 'mcp__plugin_base_playwright__browser_snapshot' }));
  eq('MS2-snapshot', [s.decision, s.reason, s.record.engine], ['compressed', null, 'a11y']);
  // A log on MCP still reaches the log stage through the json route.
  const lg = call('MS3', T, envelope(T, [{ type: 'text', text: readFileSync(path.join(FIX, 'app.log'), 'utf8') }], { tool: 'mcp__x__logs' }));
  eq('MS3-log', [lg.decision, lg.record.engine], ['compressed', 'log']);
  // a11y: a second pass is already slim; SLIM_A11Y=0 restores the json route; a stub limit under the
  // folded tree walks the fit stages before any stub; a DevTools snapshot from any tool name.
  const snapTool = { tool: 'mcp__plugin_base_playwright__browser_click' };
  const again = call('MS4-again', T, envelope(T, s.result, snapTool));
  eq('MS4-already-slim', [again.decision, again.reason], ['passthrough', 'already-slim']);
  const off = call('MS4-off', T, envelope(T, { content: [{ type: 'text', text: SNAP }] }, snapTool), { SLIM_A11Y: '0' });
  eq('MS4-off', [off.decision, off.reason, off.record.format, off.record.engine], ['passthrough', 'non-json', 'text', null]);
  const PLP = readFileSync(path.join(FIX, 'a11y-plp.txt'), 'utf8');
  const fit = call('MS4-fit', T, envelope(T, { content: [{ type: 'text', text: PLP }] }, snapTool), { SLIM_STUB_BYTES: '4096' });
  const fitText = ((fit.result || {}).content || [{}])[0].text || '';
  eq('MS4-fit', [fit.decision, fit.record.engine, fit.record.stages], ['compressed', 'a11y', ['fold', 'fold1', 'prune', 'depth']]);
  check('MS4-fit-under-limit', bytes(fitText.slice(0, fitText.indexOf('\n\nslim: '))) <= 4096 && fitText.startsWith('<<slim-a11y>> playwright'), fitText.slice(0, 120));
  const dt = call('MS4-devtools', T, envelope(T, { content: [{ type: 'text', text: readFileSync(path.join(FIX, 'a11y-plp-devtools.txt'), 'utf8') }] }, { tool: 'mcp__plugin_base_chrome-devtools-mcp__take_snapshot' }));
  eq('MS4-devtools', [dt.decision, dt.record.engine], ['compressed', 'a11y']);
}

{
  const lines = [];
  for (let i = 0; i < 600; i++) {
    const lvl = i % 97 === 0 ? 'ERROR' : 'INFO';
    lines.push(`2026-10-07 10:${String(Math.floor(i / 60)).padStart(2, '0')}:${String(i % 60).padStart(2, '0')}.123 ${lvl} [worker-${i % 7}] sync.Job - processed batch ${i} of the nightly catalogue import`);
  }
  const T = newT();
  const a = call('S1', T, envelope(T, lines.join('\n')));
  eq('S1-plain-log', [a.decision, a.record.engine], ['compressed', 'log']);
}
{
  const rows = [];
  for (let i = 0; i < 600; i++) rows.push(JSON.stringify({ id: i, sku: `SKU-${i % 40}`, status: i % 50 ? 'ok' : 'error', qty: i % 9, price: 19.99 }));
  const T = newT();
  const a = call('S2', T, envelope(T, rows.join('\n')));
  eq('S2-jsonl', [a.decision, a.record.engine, a.record.stages], ['compressed', 'jsonl', ['jsonl', 'crush']]);
}
{
  const T = newT();
  const a = call('S3', T, envelope(T, '{"issues":[]}'));
  eq('S3-size-gate', [a.decision, a.reason], ['passthrough', 'size-gate']);
  eq('S3-line-at-2', logLines(`${T}/spill`).map((l) => l.reason), ['size-gate']);
  const T1 = newT();
  call('S3b', T1, envelope(T1, '{"issues":[]}'), { SLIM_DEBUG: '1' });
  eq('S3-no-line-at-1', logLines(`${T1}/spill`).length, 0);
}
{
  const T = newT();
  const a = call('S4', T, envelope(T, F1, { is_error: true }));
  eq('S4-is-error', [a.decision, a.reason], ['passthrough', 'error-shape']);
  const b = call('S5', T, envelope(T, { isError: true, content: [{ type: 'text', text: F1 }] }));
  eq('S5-error-envelope', [b.decision, b.reason], ['passthrough', 'error-shape']);
}
let STUB0_OUT = null;
{
  const rows = [];
  for (let i = 0; rows.join(',').length < 5000; i++) rows.push({ id: i, key: `ELC-${i}`, summary: 'a short summary line' });
  const shapes = { b: F1_OUT };
  const T = newT();
  const x = call('S6d-make', T, envelope(T, F4), { SLIM_STUB: '0' });
  STUB0_OUT = typeof x.result === 'string' ? x.result : null;
  check('S6d-over-bound', x.decision === 'compressed' && !!STUB0_OUT && bytes(STUB0_OUT) > 32768 + 1200, `${x.decision} ${STUB0_OUT && bytes(STUB0_OUT)}`);
  shapes.d = STUB0_OUT;
  // Over the bound only a handle this user owns in the spill root counts: S6d's sits in S6d-make's root.
  const rootOf = (k, T2) => (k === 'd' ? `${T}/spill` : `${T2}/spill`);
  for (const k of Object.keys(shapes)) {
    const T2 = newT();
    const d2 = rootOf(k, T2);
    const n2 = logLines(d2).length;
    const a = call(`S6${k}`, T2, envelope(T2, shapes[k]), { SLIM_DIR: d2 });
    eq(`S6${k}-already-slim`, [a.decision, a.reason], ['passthrough', 'already-slim']);
    eq(`S6${k}-line-at-2`, logLines(d2).slice(n2).map((l) => l.reason), ['already-slim']);
    const T3 = newT();
    const d3 = rootOf(k, T3);
    const n3 = logLines(d3).length;
    call(`S6${k}-1`, T3, envelope(T3, shapes[k]), { SLIM_DEBUG: '1', SLIM_DIR: d3 });
    eq(`S6${k}-no-line-at-1`, logLines(d3).length - n3, 0);
  }
  const T4 = newT();
  const forged = call('S7', T4, envelope(T4, `${STUB0_OUT}x`, {}), { SLIM_DIR: `${T}/spill` });
  check('S7-forged-figure', forged.decision === 'compressed' || forged.decision === 'stubbed', `${forged.decision} ${forged.reason}`);

  // Over the bound, payload text that names its own size cannot opt out of compression.
  const fixed = (build) => { let n = 0; for (let i = 0; i < 10; i++) { const v = build(String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ',')); if (bytes(v) === n) return v; n = bytes(v); } return null; };
  const log = [];
  for (let i = 0; i < 1500; i++) log.push(`2026-10-07 10:00:${String(i % 60).padStart(2, '0')} ${i % 250 === 249 ? 'ERROR' : 'INFO'} [w-${i % 5}] job.Step - processed item ${i} of the catalogue sync`);
  const lead = fixed((n) => `slim: compressed 999,999 B → ${n} B (−0.0%)\n${log.join('\n')}`);
  const T5 = newT();
  const a = call('S7b', T5, envelope(T5, [{ type: 'text', text: lead }]));
  eq('S7b-leading-figure-ignored', [a.decision, a.record.engine], ['compressed', 'log']);
  const elsewhere = path.join(T5, 'elsewhere');
  mkdirSync(elsewhere, { recursive: true });
  const foreign = path.join(elsewhere, 'slim-mcp-0123456789abcdef.json');
  writeFileSync(foreign, '{}');
  mkdirSync(`${T5}/spill`, { recursive: true });
  const link = path.join(T5, 'spill', 'slim-mcp-fedcba9876543210.json');
  symlinkSync(foreign, link);
  const tail = (h) => fixed((n) => `${log.join('\n')}\n\nslim: compressed 999,999 B → ${n} B (−0.0%)\n\n<<full=${h} original_result>>`);
  for (const [name, h] of [['missing', path.join(T5, 'spill', 'slim-mcp-0000000000000000.json')], ['foreign-dir', foreign], ['symlink', link]]) {
    const t = tail(h);
    check(`S7c-${name}-over-bound`, bytes(t) > BOUND, String(bytes(t)));
    const b = call(`S7c-${name}`, T5, envelope(T5, t));
    check(`S7c-${name}-not-trusted`, b.decision === 'compressed' || b.decision === 'stubbed', `${b.decision} ${b.reason}`);
  }
}
{
  const T = newT();
  const dir = path.join(T, 'cfg/projects/-tmp-p/s1/tool-results');
  mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'mcp-x-y-123.txt');
  writeFileSync(file, F1);
  const notice = (p) => `Error: result (31,250 tokens) exceeds maximum allowed tokens (25000). Output has been saved to ${p}.\nUse offset and limit to read it in parts.`;
  const a = call('S8', T, envelope(T, notice(file)));
  eq('S8-expand', [a.decision, a.reason, a.record.engine], ['compressed', 'mod-expand', 'json']);
  eq('S8-handle-is-host-file', handleOf(typeof a.result === 'string' ? a.result : ''), realpathSync(file));
  eq('S8-no-own-copy', mcpSpills(`${T}/spill`), []);
  eq('S8-bytes-seen-is-the-notice', a.record.bytes_seen, bytes(notice(file)));

  const evil = path.join(T, 'evil/tool-results');
  mkdirSync(evil, { recursive: true });
  writeFileSync(path.join(evil, 'mcp-x-y-1.txt'), F1);
  const s9 = [
    ['S9a', notice(path.join(evil, 'mcp-x-y-1.txt')), 's1', 'expand-refused'],
    ['S9b', notice(file), 's2', 'expand-refused'],
    ['S9c', notice(file), '../s1', 'expand-refused'],
    ['S9d', notice(path.join(dir, 'mcp-x-y-999.txt')), 's1', 'expand-missing'],
  ];
  for (const [name, text, sid, why] of s9) {
    const r = call(name, T, envelope(T, text, { session_id: sid }));
    eq(`${name}-${why}`, [r.decision, r.reason], ['passthrough', why]);
  }
  const e = call('S8e', T, envelope(T, notice(file), { is_error: true }));
  eq('S8e-error-notice', [e.decision, e.reason], ['passthrough', 'error-shape']);

  // A small slimmed result that quotes the phrase above its own host-file handle is no fresh notice,
  // whichever plugin slimmed it.
  const issues = [];
  for (let i = 0; i < 80; i++) {
    const summary = `${i === 79 ? 'MCP result exceeds maximum allowed tokens on search ' : ''}Fix ${['header', 'footer', 'cart', 'PDP', 'search', 'menu', 'filter'][i % 7]} spacing on ${['iPhone', 'Android', 'desktop'][i % 3]} build ${(i * 7919) % 1000}`;
    issues.push({ key: `ELC-${i}`, fields: { summary, status: { name: ['Open', 'Done', 'QA'][i % 3], id: String(i % 3) }, assignee: { displayName: `Dev ${i % 11}` }, updated: `2026-10-0${(i % 9) + 1}T10:00:00.000+0000` } });
  }
  const quoting = path.join(dir, 'mcp-x-y-456.txt');
  writeFileSync(quoting, JSON.stringify({ issues }));
  const own = call('S8f-make', T, envelope(T, notice(quoting)));
  const ownOut = typeof own.result === 'string' ? own.result : '';
  check('S8f-quotes-the-phrase', own.reason === 'mod-expand' && bytes(ownOut) <= 8192 && ownOut.includes('exceeds maximum allowed tokens'), `${own.decision} ${own.reason} ${bytes(ownOut)}`);
  const back = call('S8f-own', T, envelope(T, ownOut));
  eq('S8f-own-already-slim', [back.decision, back.reason], ['passthrough', 'already-slim']);
  // A 2,400 B bound puts the same output under the exact rule: its handle is this session's host spill.
  const exact = call('S8f-own-exact', T, envelope(T, ownOut), { SLIM_STUB_BYTES: '1200' });
  check('S8f-exact-over-bound', bytes(ownOut) > 2400, String(bytes(ownOut)));
  eq('S8f-own-exact-already-slim', [exact.decision, exact.reason], ['passthrough', 'already-slim']);
}
// The stub's recovery recipe: the view tool and a windowed Read, never a CLI; the cap holds with a long path.
{
  const require = createRequire(import.meta.url);
  const emit = require(path.join(SCRIPTS, 'delivery/emit.cjs'));
  const file = `/${'d'.repeat(180)}/slim-mcp-0123456789abcdef.json`;
  const stats = 'slim: stub 250,000 B → 1,100 B (−99.6%)';
  const noGain = emit.stubText('mcp__x__y', 250000, 'json', '{"a":1}', file, 'no-gain', false, stats);
  check('Rs-no-gain-jq', noGain.includes(`\nfull=${file}\n`) && noGain.includes('mcp__slim__view({ path: <full>, jq: "<jq-path>" })') && noGain.split(file).length === 2, noGain);
  check('Rs-no-gain-windowed', noGain.includes('Read it windowed (offset/limit)'), noGain);
  const general = emit.stubText('mcp__x__y', 250000, 'text', 'hello', file, 'weak-gain', false, stats);
  check('Rs-general-view', general.includes('mcp__slim__view({ path: <full> })') && general.includes('Read it windowed (offset/limit)'), general);
  for (const [k, t] of [['no-gain', noGain], ['general', general]]) {
    check(`Rs-${k}-no-cli`, !/json-slim|\bnode /.test(t), t);
    check(`Rs-${k}-cap`, bytes(t) <= emit.STUB_CAP, String(bytes(t)));
  }
}
{
  const T = newT();
  const r = spawn(T, '{not json');
  let a = null;
  try { a = JSON.parse(r.stdout); } catch (_) {}
  check('S10-exit-0', r.status === 0, `exit ${r.status}`);
  eq('S10-error-answer', a && [a.decision, a.reason], ['error', 'SyntaxError']);
  const lines = logLines(`${T}/spill`);
  eq('S10-one-line', lines.map((l) => [l.src, l.decision, l.reason]), [['slim', 'error', 'SyntaxError']]);
  check('S10-no-payload', lines.length === 1 && !String(lines[0].error).includes('not json'), JSON.stringify(lines[0]));

  // The error line goes out at every level, so a link planted at the log's name is never followed.
  const T2 = newT();
  mkdirSync(`${T2}/spill`, { recursive: true });
  writeFileSync(`${T2}/target`, '');
  symlinkSync(`${T2}/target`, `${T2}/spill/${LOG}`);
  const l = spawn(T2, '{not json');
  check('S10-link-not-followed', l.status === 0 && statSync(`${T2}/target`).size === 0, `exit ${l.status}, target ${statSync(`${T2}/target`).size} B`);
}
{
  const T = newT();
  const r = spawn(T, JSON.stringify({ v: 1, channel: 'mcp', tool: 'mcp__x__y', tool_use_id: 'toolu_e', cwd: T, error: { name: 'spawn-rejected', message: 'spawn ENOENT' } }), { args: ['--error'] });
  check('S11-silent', r.status === 0 && r.stdout === '', `exit ${r.status} stdout=${r.stdout}`);
  const lines = logLines(`${T}/spill`);
  eq('S11-line', lines.map((l) => [l.src, l.channel, l.entry, l.decision, l.reason, l.error, l.tool_use_id]),
    [['slim', 'mcp', 'mod', 'error', 'spawn-rejected', 'spawn ENOENT', 'toolu_e']]);
}
{
  const T = newT();
  mkdirSync(path.join(T, 'p/scripts'), { recursive: true });
  mkdirSync(path.join(T, 'p/scripts/delivery'), { recursive: true });
  copyFileSync(path.join(SCRIPTS, 'slim.cjs'), path.join(T, 'p/scripts/slim.cjs'));
  for (const f of readdirSync(path.join(SCRIPTS, 'delivery'))) copyFileSync(path.join(SCRIPTS, 'delivery', f), path.join(T, 'p/scripts/delivery', f));
  const r = spawn(T, JSON.stringify(envelope(T, F1)), { script: path.join(T, 'p/scripts/slim.cjs') });
  let a = null;
  try { a = JSON.parse(r.stdout); } catch (_) {}
  check('S12-error', r.status === 0 && a && a.decision === 'error', `exit ${r.status} ${r.stdout.slice(0, 200)}`);
  eq('S12-line', logLines(`${T}/spill`).map((l) => [l.src, l.decision, l.entry]), [['slim', 'error', 'hook']]);
}
{
  const T = newT();
  call('S14-f1', T, envelope(T, F1));
  call('S14-f4', T, envelope(T, F4));
  const log = path.join(T, 'spill', LOG);
  writeFileSync(log, `${readFileSync(log, 'utf8')}${JSON.stringify({ ts: new Date().toISOString(), lvl: 2, entry: 'hook', tool: 't', decision: 'compressed', bytes_in: 1000, bytes_out: 400 })}\n`);
  const BY_SRC = /^ {2}by src: other 1000 → 400 B \(60\.0% saved\) · slim \d+ → \d+ B \([\d.]+% saved\)$/m;
  const r = spawn(T, '', { args: ['--report', log] });
  check('S14-report', r.status === 0 && r.stdout.includes('  totals:') && BY_SRC.test(r.stdout), r.stdout + r.stderr);
  const d = spawn(T, '', { args: ['--report'] });
  check('S14-default-file', d.status === 0 && BY_SRC.test(d.stdout) && d.stdout.includes(log), d.stdout + d.stderr);
  const m = spawn(T, '', { args: ['--report', path.join(T, 'nope.log')] });
  eq('S14-missing-file', m.status, 1);
  const s = spawn(T, '', { args: ['--report', log, '--since', 'not-a-date'] });
  eq('S14-bad-since', s.status, 1);
  const u = spawn(T, '', { args: ['--bogus'] });
  check('S14-unknown-flag', u.status === 2 && u.stdout === '' && u.stderr.includes('usage'), `exit ${u.status}`);
  const h = spawn(T, '', { args: ['--help'] });
  check('S14-help', h.status === 0 && h.stdout.trim().split('\n').length === 9 && ['--view', '--prompt', '--prompt-drop', '--access'].every((m) => h.stdout.includes(m)), h.stdout);
  check('S14-by-channel', /^ {2}by channel: mcp \d+ → \d+ B \([\d.]+% saved\)$/m.test(r.stdout), r.stdout);
  const rec = spawn(T, JSON.stringify({ tool_use_id: 'toolu_l', decision: 'answered', rung: 'url', engine: 'html', model: 'haiku', tokens: { input: 1200, output: 40 }, bytes_in: 60000, bytes_out: 300, ms: 900, cwd: T }), { args: ['--record'] });
  check('S14-record-silent', rec.status === 0 && rec.stdout === '', `exit ${rec.status}`);
  const l = spawn(T, '', { args: ['--report', log] });
  check('S14-lookup-line', /^ {2}lookup: 1 calls \(1 answered\) · 1200 in \/ 40 out tokens · haiku×1$/m.test(l.stdout), l.stdout);
  check('S14-lookup-not-in-totals', (/^ {2}by channel: (.*)$/m.exec(l.stdout) || [])[1] === (/^ {2}by channel: (.*)$/m.exec(r.stdout) || [])[1], 'a lookup line moved the byte totals');
}
{
  const T = newT();
  // With SLIM_DIR unset the spill root is the system temp dir.
  mkdirSync(`${T}/tmp`);
  const a = call('S15a', T, envelope(T, F1), { SLIM_DIR: undefined, TMPDIR: `${T}/tmp` });
  check('S15a-tmpdir-default', (handleOf(a.result || '') || '').startsWith(`${T}/tmp/`) && logLines(`${T}/tmp`).length === 1, handleOf(a.result || ''));
  const T4 = newT();
  call('S15d', T4, envelope(T4, F1), { SLIM_DEBUG: '0' });
  check('S15d-debug-off', !existsSync(path.join(T4, 'spill', LOG)), 'a log was written at SLIM_DEBUG=0');
  const T6 = newT();
  const f = call('S15f', T6, envelope(T6, F1), { SLIM_DIR: '~/spill' });
  check('S15f-tilde-expanded', (handleOf(f.result || '') || '').startsWith(`${T6}/home/spill/`) && !existsSync(`${T6}/~`), handleOf(f.result || ''));
  const T7 = newT();
  mkdirSync(`${T7}/tmp`);
  const g = call('S15g', T7, envelope(T7, F1), { SLIM_DIR: 'rel/spill', TMPDIR: `${T7}/tmp` });
  check('S15g-relative-to-tmpdir', (handleOf(g.result || '') || '').startsWith(`${T7}/tmp/`) && !existsSync(`${T7}/rel`), handleOf(g.result || ''));
}
{
  const T = newT();
  eq('S16-stub-off', call('S16a', T, envelope(T, F4), { SLIM_STUB: '0' }).decision, 'compressed');
  eq('S16-stub-bytes', call('S16b', T, envelope(T, F4), { SLIM_STUB_BYTES: '400000' }).decision, 'compressed');
  const b = call('S16c', T, envelope(T, F1), { SLIM_BUDGET_MS: '-1' });
  eq('S16-budget', [b.decision, b.reason], ['stubbed', 'budget-exceeded']);
}
{
  const seed = (T) => {
    mkdirSync(`${T}/spill`, { recursive: true });
    writeFileSync(`${T}/spill/slim-crush-dead.json`, '[]');
    old(`${T}/spill/slim-crush-dead.json`);
  };
  const T = newT();
  seed(T);
  call('S17', T, envelope(T, F1));
  check('S17-swept', !existsSync(`${T}/spill/slim-crush-dead.json`) && existsSync(`${T}/spill/.slim-sweep`), 'stale spill kept or no marker');
  const T2 = newT();
  seed(T2);
  call('S17-ttl0', T2, envelope(T2, F1), { SLIM_TTL: '0' });
  check('S17-ttl0-kept', existsSync(`${T2}/spill/slim-crush-dead.json`), 'SLIM_TTL=0 still swept');
  const T3 = newT();
  seed(T3);
  call('S17-ttl-own', T3, envelope(T3, F1), { SLIM_TTL: '1' });
  check('S17-ttl-own-swept', !existsSync(`${T3}/spill/slim-crush-dead.json`), 'SLIM_TTL=1 kept a 48 h file');
}
{
  const T = newT();
  const a = call('S19', T, envelope(T, F1, { pre: 'size-gate', bytes_in: 9999 }));
  eq('S19-pre', [a.decision, a.reason], ['passthrough', 'size-gate']);
  eq('S19-line', logLines(`${T}/spill`).map((l) => [l.reason, l.bytes_in, l.bytes_out]), [['size-gate', 9999, 9999]]);
  eq('S19-tree-not-run', mcpSpills(`${T}/spill`), []);
  const T2 = newT();
  const b = call('S19b', T2, envelope(T2, null, { pre: 'already-slim', bytes_in: 5000 }), { SLIM_DEBUG: '1' });
  eq('S19b-pre-quiet', [b.decision, b.reason, logLines(`${T2}/spill`).length], ['passthrough', 'already-slim', 0]);
}
{
  const require = createRequire(import.meta.url);
  const { capAnswer, OUTPUT_CAP } = require(SLIM);
  eq('S20-cap-value', OUTPUT_CAP, 4_128_768);
  const answer = {
    decision: 'compressed', reason: null, result: 'x'.repeat(500), figure: 'slim: compressed 1,000 B → 200 B (−80.0%)',
    record: { src: 'slim', channel: 'mcp', entry: 'hook', tool: 't', decision: 'compressed', reason: null, engine: 'json', bytes_in: 1000, bytes_out: 200, pct: 80, stages: [], spill: '/s', spills: ['/s'], ms: 1 },
  };
  const c = capAnswer(answer, 100);
  eq('S20-capped', [c.decision, c.reason, 'result' in c], ['passthrough', 'output-cap', false]);
  eq('S20-record', [c.record.decision, c.record.reason, c.record.engine, c.record.bytes_out, c.record.pct, c.record.spill], ['passthrough', 'output-cap', null, 1000, 0, null]);
  check('S20-under-cap', capAnswer(answer) === answer, 'an answer under the cap must come back as is');
}
{
  const T = newT();
  spawn(T, '{not json', { extra: { SLIM_DEBUG: undefined } });
  eq('S21-error-at-level-0', logLines(`${T}/spill`).map((l) => [l.decision, l.lvl]), [['error', 0]]);
}
// The envelope keys as the hooks module writes them and as its kit test pins them, against this suite's.
{
  const kit = /const ENVELOPE_KEYS = (\[[^\]]*\])/.exec(readFileSync(path.join(MODS, 'tests/mcp.test.ts'), 'utf8'));
  eq('S23-kit-keys', kit && JSON.parse(kit[1].replace(/'/g, '"')), ENVELOPE_KEYS);
  const src = readFileSync(path.join(MODS, 'intake.ts'), 'utf8');
  const block = /const envelope = \{\n([\s\S]*?)\n {4}\}\n/.exec(src);
  const keys = [];
  for (const line of (block ? block[1] : '').split('\n')) for (const m of line.matchAll(/(?:^\s*|[{,]\s*)([A-Za-z_]\w*)\s*(?=[:,}])/g)) keys.push(m[1]);
  eq('S23-mod-keys', keys, ENVELOPE_KEYS);
  const T = newT();
  eq('S23-envelope-keys', Object.keys(envelope(T, F1)), M1_KEYS);
}

// The hooks module's pre-filter sizes and the core's channel table must agree.
{
  const lit = /export const GATES = (\{[^}]*\}) as const/.exec(readFileSync(path.join(MODS, 'channels.ts'), 'utf8'));
  const mod = lit ? JSON.parse(lit[1].replace(/(\w+):/g, '"$1":')) : null;
  const require = createRequire(import.meta.url);
  eq('S24-gates', mod, require(path.join(SCRIPTS, 'delivery/channels.cjs')).GATES);
  const fetchLit = /export const FETCH_CMD = (\/.*\/)\n/.exec(readFileSync(path.join(MODS, 'channels.ts'), 'utf8'));
  eq('S24-fetch-cmd', fetchLit && fetchLit[1], String(require(path.join(SCRIPTS, 'delivery/channels.cjs')).FETCH_CMD));
  // The module cannot require the core, so it keeps its own copies: each pinned to the core's literal.
  const src = (f) => readFileSync(f, 'utf8');
  const literal = (file, name) => ((new RegExp(`\\b${name} = (.+?);?(?: *\\/\\/.*)?$`, 'm').exec(src(file)) || [])[1] || null);
  const M = (f) => path.join(MODS, f);
  const C = (f) => path.join(SCRIPTS, f);
  for (const [mf, mn, cf, cn] of [
    ['channels.ts', 'LOG_CMD', 'delivery/channels.cjs', 'LOG_CMD'],
    ['channels.ts', 'LOG_EXT', 'delivery/channels.cjs', 'READ_LOG_EXT'],
    ['channels.ts', 'SOURCE_JSON', 'delivery/channels.cjs', 'SOURCE_JSON_DIR'],
    ['channels.ts', 'SOURCE_JSON_NAME', 'delivery/channels.cjs', 'SOURCE_JSON_BASE'],
    ['channels.ts', 'ACCESS_MAX', 'slim.cjs', 'ACCESS_MAX'],
    ['node-hook.ts', 'OVERFLOW_MSG', 'slim.cjs', 'OVERFLOW_MSG'],
    ['node-hook.ts', 'OVERFLOW_PATH', 'slim.cjs', 'OVERFLOW_PATH'],
    ['node-hook.ts', 'OVERFLOW_WINDOW', 'slim.cjs', 'OVERFLOW_WINDOW'],
    ['node-hook.ts', 'OVERFLOW_MAX_BYTES', 'slim.cjs', 'OVERFLOW_MAX_BYTES'],
    ['node-hook.ts', 'STATS', 'delivery/emit.cjs', 'STATS'],
    ['node-hook.ts', 'MARKS', 'delivery/emit.cjs', 'MARKS'],
    ['node-hook.ts', 'STUB_BYTES_DEFAULT', 'delivery/env.cjs', 'STUB_BYTES_DEFAULT'],
    ['node-hook.ts', 'STUB_CAP', 'delivery/env.cjs', 'STUB_CAP'],
    ['node-hook.ts', 'PLAIN_MIN', 'delivery/env.cjs', 'PLAIN_BYTES_FLOOR'],
    ['node-hook.ts', 'PLAIN_DEFAULT', 'delivery/env.cjs', 'PLAIN_BYTES_DEFAULT'],
    ['lookup.ts', 'DISTILL_BUDGET', 'slim.cjs', 'DISTILL_BUDGET'],
    ['channels.ts', 'LINT_CMD', 'delivery/channels.cjs', 'LINT_CMD'],
    ['channels.ts', 'LINT_GATE', 'delivery/channels.cjs', 'LINT_GATE'],
    ['channels.ts', 'LIST_CMD', 'delivery/channels.cjs', 'LIST_CMD'],
    ['channels.ts', 'LIST_GATE', 'delivery/channels.cjs', 'LIST_GATE'],
    ['channels.ts', 'READ_DATA_EXT', 'delivery/channels.cjs', 'READ_DATA_EXT'],
    ['channels.ts', 'DELIMS', 'engines/csv.cjs', 'DELIMS'],
    ['channels.ts', 'XML_EXT', 'delivery/channels.cjs', 'READ_XML_EXT'],
    ['channels.ts', 'XML_START', 'engines/sniff.cjs', 'XML_START'],
  ]) {
    const m = literal(M(mf), mn);
    const c = literal(C(cf), cn);
    check(`S24-${mn}`, m !== null && m.replace(/\s+/g, ' ') === String(c).replace(/\s+/g, ' '), `${mf} ${m} vs ${cf} ${c}`);
  }
  const ATTACH = /\/\^Called the Read tool with the following input: .*?\/m/;
  eq('S24-attachment-path', (ATTACH.exec(src(M('channels.ts'))) || [])[0], (ATTACH.exec(src(C('delivery/channels.cjs'))) || [])[0]);
  const spillName = new RegExp((/const SPILL_NAME = \/(.+)\/\n/.exec(src(M('channels.ts'))) || [])[1]);
  const { NAMES } = require(C('delivery/spill.cjs'));
  check('S24-spill-names', Object.values(NAMES).every((p) => spillName.test(`${p}0123456789abcdef.json`)), String(spillName));
  check('S24-a11y-mark', (literal(C('delivery/emit.cjs'), 'MARKS') || '').includes(`'${require(C('engines/a11y.cjs')).A11Y_HEADER}'`), literal(C('delivery/emit.cjs'), 'MARKS'));
}

const HOST = (T) => path.join(T, 'cfg/projects/p/s1/tool-results');
const hostFile = (T, name, text) => { mkdirSync(HOST(T), { recursive: true }); const f = path.join(HOST(T), name); writeFileSync(f, text); return f; };
function chEnv(T, channel, tool, toolInput, response, extra = {}) {
  return envelope(T, response, { channel, tool, tool_input: toolInput, ...extra });
}
const bodyOf = (s) => String(s).split('\n\nslim: compressed ')[0];
// The window alone: the note line of a diff or a line-range window ends it too.
const windowOf = (s) => bodyOf(s).split(/\n\nslim: [\d,]+ of [\d,]+ (?:diff )?lines hidden/)[0];
const ORDERS = (n) => spawnSync('node', [path.join(ROOT, 'plugins/slim/evals/_shared/make-orders.cjs'), String(n)], { encoding: 'utf8' }).stdout;
const PAGE = readFileSync(path.join(FIX, 'page.html'), 'utf8');
const APPLOG = readFileSync(path.join(FIX, 'app.log'), 'utf8');
const TESTOUT = readFileSync(path.join(FIX, 'test-output.txt'), 'utf8');
const DIFF = readFileSync(path.join(FIX, 'git-diff.txt'), 'utf8');
const GO_TEST = (() => {
  const l = [];
  for (let i = 0; l.join('\n').length < 70000; i++) {
    l.push(`=== RUN   TestCheckout/case_${i}`, `    checkout_test.go:${40 + (i % 90)}: cart total ${(i * 7) % 300}`, `--- PASS: TestCheckout/case_${i} (0.0${i % 9}s)`);
  }
  l.push('FAIL', 'FAIL\tgithub.com/northwind/shop/checkout\t3.412s', 'ok  \tgithub.com/northwind/shop/catalog\t0.981s');
  return l.join('\n');
})();
const BASH = (stdout, extra = {}) => ({ stdout, stderr: '', interrupted: false, isImage: false, ...extra });

// C-bash
{
  const T = newT();
  const a = call('Cb1', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://elc.atlassian.net/rest/api/3/search' }, BASH(F1, { stderr: 'warn: slow', interrupted: false })));
  eq('Cb1-json', [a.decision, a.reason, a.record.engine, a.record.channel], ['compressed', null, 'json', 'bash']);
  const res = a.result || {};
  eq('Cb1-shape', [res.stderr, res.interrupted, 'persistedOutputPath' in res, 'persistedOutputSize' in res, typeof res.stdout], ['warn: slow', false, false, false, 'string']);
  check('Cb1-handle', !!handleOf(res.stdout || '') && readFileSync(handleOf(res.stdout), 'utf8') === F1, String(res.stdout).slice(-160));
  eq('Cb1-figure', figureOf(res.stdout || ''), bytes(res.stdout || ''));

  const b = call('Cb2', T, chEnv(T, 'bash', 'Bash', { command: 'npx jest --ci' }, BASH(TESTOUT)));
  eq('Cb2-test-output-untouched', [b.decision, b.reason], ['passthrough', 'plain-gate']);
  const b8 = call('Cb2-8k', T, chEnv(T, 'bash', 'Bash', { command: 'npx jest --ci' }, BASH(TESTOUT)), { SLIM_PLAIN_BYTES: '8192' });
  const w = bodyOf((b8.result || {}).stdout);
  const lines = TESTOUT.replace(/\n$/, '').split('\n');
  eq('Cb2-8k-window', [b8.decision, b8.record.engine], ['compressed', 'text']);
  check('Cb2-8k-head-tail-verbatim', w.startsWith(lines.slice(0, 5).join('\n')) && w.includes(lines.slice(-5).join('\n')) && /\n\[slim: [\d,]+ of [\d,]+ lines hidden \([\d,]+ B\)\]\n/.test(w), w.slice(0, 200));
  check('Cb2-8k-lines-unchanged', w.split('\n').filter((l) => !l.startsWith('[slim: ')).every((l) => lines.includes(l)), 'a line was rewritten');
  check('Cb2-8k-record-window', b8.record.window && b8.record.window.lines_total === TESTOUT.split('\n').length && b8.record.window.lines_hidden > 0, JSON.stringify(b8.record.window));

  const d = call('Cb3', T, chEnv(T, 'bash', 'Bash', { command: 'git diff main' }, BASH(DIFF)));
  eq('Cb3-diff-untouched', [d.decision, d.reason], ['passthrough', 'plain-gate']);
  const d8 = call('Cb3-8k', T, chEnv(T, 'bash', 'Bash', { command: 'git diff main' }, BASH(DIFF)), { SLIM_PLAIN_BYTES: '8192' });
  // A diff the host shows inline is read for its hunks: whole, however low SLIM_PLAIN_BYTES is.
  eq('Cb3-8k-diff-whole', [bytes(DIFF) > 8192, d8.decision, d8.reason], [true, 'passthrough', 'plain-gate']);

  const go = hostFile(T, 'b0.txt', GO_TEST);
  const g = call('Cb4', T, chEnv(T, 'bash', 'Bash', { command: 'go test ./...' }, BASH(GO_TEST.slice(0, 2048), { persistedOutputPath: go, persistedOutputSize: bytes(GO_TEST) })));
  eq('Cb4-persisted', [g.decision, g.reason, g.record.engine], ['compressed', 'mod-expand', 'text']);
  const gs = (g.result || {}).stdout || '';
  check('Cb4-window-4096', bytes(bodyOf(gs)) <= 4096 && gs.includes('ok  \tgithub.com/northwind/shop/catalog\t0.981s'), String(bytes(bodyOf(gs))));
  check('Cb4-seen', Number.isFinite(g.record.bytes_seen) && g.record.bytes_seen < 2600 && g.record.pct === Math.round((1 - g.record.bytes_out / g.record.bytes_seen) * 1000) / 10, JSON.stringify(g.record));
  eq('Cb4-no-persisted-keys', ['persistedOutputPath' in (g.result || {}), 'persistedOutputSize' in (g.result || {})], [false, false]);
  eq('Cb4-handle-is-host-file', handleOf(gs), realpathSync(go));

  const pg = hostFile(T, 'b1.txt', PAGE);
  const persistedPage = BASH(PAGE.slice(0, 2048), { persistedOutputPath: pg, persistedOutputSize: bytes(PAGE) });
  const h = call('Cb5', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://shop.example/p' }, persistedPage));
  eq('Cb5-html', [h.decision, h.reason, h.record.engine, h.record.hint], ['compressed', 'mod-expand', 'html', true]);
  const hs = (h.result || {}).stdout || '';
  check('Cb5-hint', hs.includes('\n\nslim hint: for one fact about this page, call mcp__slim__lookup({ url: "https://shop.example/p", question: "…" }) instead of reading it whole\n\nslim: compressed '), hs.slice(-400));
  check('Cb5-html-body', hs.includes('# Northwind Ceramics — Spring Catalogue') && hs.includes('scripts (6):') && !hs.includes('SENTINEL-STYLE-9Q'), hs.slice(0, 200));
  for (const [k, v] of [['SLIM_HINT', '0'], ['SLIM_LOOKUP', '0']]) {
    const n = call(`Cb5-${k}`, T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://shop.example/p' }, persistedPage), { [k]: v });
    check(`Cb5-${k}-no-hint`, n.decision === 'compressed' && !((n.result || {}).stdout || '').includes('slim hint:') && !n.record.hint, n.decision);
  }
  const c = call('Cb6', T, chEnv(T, 'bash', 'Bash', { command: 'cat page.html' }, persistedPage));
  check('Cb6-cat-page-is-text', c.record.engine !== 'html', `${c.decision} ${c.record.engine}`);
  // Under SLIM_PLAIN_BYTES, but the host saved it behind a 2 KB preview: the window beats the preview.
  check('Cb6-persisted-plain-windowed', bytes(PAGE) < 65536 && c.decision === 'compressed' && c.reason === 'mod-expand' && c.record.engine === 'text'
    && bytes(bodyOf(c.result.stdout)) <= 4096 && Number.isFinite(c.record.bytes_seen) && c.record.bytes_seen < 2600, `${c.decision} ${c.reason} ${c.record.engine} ${c.record.bytes_seen}`);
  eq('Cb6-inline-plain-untouched', (({ decision, reason }) => [decision, reason])(call('Cb6-inline', T, chEnv(T, 'bash', 'Bash', { command: 'cat page.html' }, BASH(PAGE)))), ['passthrough', 'plain-gate']);
  // A saved test run is no longer exact text to the model either: windowed, the tail summary kept.
  const jest2 = `${TESTOUT}${TESTOUT}`;
  const jp = call('Cb6-jest', T, chEnv(T, 'bash', 'Bash', { command: 'npx jest --ci' }, BASH(jest2.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b3.txt', jest2), persistedOutputSize: bytes(jest2) })));
  check('Cb6-persisted-test-output-windowed', jp.decision === 'compressed' && jp.record.engine === 'text' && bodyOf(jp.result.stdout).includes(TESTOUT.replace(/\n$/, '').split('\n').slice(-3).join('\n')), `${jp.decision} ${jp.reason}`);
  // A saved 40-file diff at a 4,096 B room: the first files' `diff` lines survive in order, the line count adds up.
  const diff40 = Array.from({ length: 40 }, (_, f) => [`diff --git a/sections/file-${f}.liquid b/sections/file-${f}.liquid`, 'index 1111111..2222222 100644',
    `--- a/sections/file-${f}.liquid`, `+++ b/sections/file-${f}.liquid`, '@@ -1,9 +1,9 @@', ...Array.from({ length: 4 }, (_, i) => ` {%- assign ctx_${i} = settings.block_${i} -%}`),
    `-  {%- render 'card', size: ${f} -%}`, `+  {%- render 'card', size: ${f + 1} -%}`, ...Array.from({ length: 4 }, (_, i) => ` {%- assign end_${i} = settings.block_${i} -%}`)].join('\n')).join('\n');
  const dp = call('Cb6-diff40', T, chEnv(T, 'bash', 'Bash', { command: 'git diff main' }, BASH(diff40.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b4.txt', diff40), persistedOutputSize: bytes(diff40) }), { bash_output_max_chars: 6144 }));
  const dpl = windowOf((dp.result || {}).stdout || '').split('\n');
  const dpHidden = dpl.filter((l) => / lines hidden \(/.test(l)).reduce((n, m) => n + Number(m.match(/^\[slim: ([\d,]+) of/)[1].replace(/,/g, '')), 0);
  const dpDiffs = diff40.split('\n').filter((l) => l.startsWith('diff --git ')).filter((l) => dpl.includes(l));
  eq('Cb6-persisted-diff-40-files', [dp.decision, dp.record.engine, dpDiffs.length >= 20 && dpDiffs.every((l, i) => l === `diff --git a/sections/file-${i}.liquid b/sections/file-${i}.liquid`),
    dpHidden + dpl.filter((l) => !l.startsWith('[slim: ')).length, dp.record.window && dp.record.window.lines_hidden === dpHidden], ['compressed', 'text', true, 600, true]);
  // The window names where the hidden hunks are: the host file, at the diff's own line numbers.
  const dpNote = `\n\nslim: ${dpHidden} of 600 diff lines hidden — the whole diff is ${realpathSync(path.join(HOST(T), 'b4.txt'))}; Read it with offset/limit (line N there is line N of the diff) for the hidden hunks: `;
  check('Cb6-persisted-diff-note', ((dp.result || {}).stdout || '').includes(dpNote), ((dp.result || {}).stdout || '').slice(-500));
  check('Cb4-no-diff-note', !gs.includes('diff lines hidden'), gs.slice(-300));
  // A saved diff past the host's inline limit (a review's `git diff main`): the window takes the room
  // the host still shows inline, so every changed line arrives and the answer is not saved again.
  const review = Array.from({ length: 12 }, (_, f) => [`diff --git a/src/ui/board_${f}.rs b/src/ui/board_${f}.rs`, `index 3a4b5c${f}..9f8e7d${f} 100644`,
    `--- a/src/ui/board_${f}.rs`, `+++ b/src/ui/board_${f}.rs`, ...Array.from({ length: 4 }, (_, h) => [`@@ -${h * 40 + 10},12 +${h * 40 + 10},12 @@ impl Board${f} {`,
      ...Array.from({ length: 4 }, (_, i) => `     let layout_${h}_${i} = self.platform.measure(&ctx, Rect::new(${i}, ${h}, width, height));`),
      `-        self.island.ears(${h}).strip(StripMode::Legacy, &mut renderer);`, `+        self.island.ears(${h}).strip(StripMode::Compact { gap: ${f} }, &mut renderer);`,
      ...Array.from({ length: 3 }, (_, i) => `     renderer.push_layer(Layer::named("board-${f}-${h}-${i}"), z_index + ${i});`),
      `+    debug_assert!(self.island.is_valid(), "island ${f}/${h} invalid after strip");`]).flat()].join('\n')).join('\n');
  const bigEnv = chEnv(T, 'bash', 'Bash', { command: 'git diff main' }, BASH(review.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b5.txt', review), persistedOutputSize: bytes(review) }));
  const bd = call('Cb6-diff-review', T, bigEnv);
  const bdOut = (bd.result || {}).stdout || '';
  const bdl = windowOf(bdOut).split('\n');
  const bigChanged = review.split('\n').filter((l) => /^[-+](?![-+]{2} )/.test(l));
  check('Cb6-diff-review-room', review.length > 30000 && bd.decision === 'compressed' && bd.record.engine === 'text' && bytes(bodyOf(bdOut)) > 4096
    && bytes(windowOf(bdOut)) <= 30000 - 2048 && bdOut.length < 30000, `${review.length} ${bd.decision} ${bytes(bodyOf(bdOut))} ${bdOut.length}`);
  check('Cb6-diff-review-hunks', bigChanged.length === 144 && bigChanged.every((l) => bdl.includes(l)), `${bigChanged.filter((l) => bdl.includes(l)).length} of ${bigChanged.length}`);
  check('Cb6-diff-review-note', bd.record.window.lines_hidden > 0 && bdOut.includes('diff lines hidden, no changed line among them — the whole diff is'), JSON.stringify(bd.record.window));
  // stderr shares the host's limit: the window shrinks with it.
  const bdErr = call('Cb6-diff-review-stderr', T, { ...bigEnv, tool_response: { ...bigEnv.tool_response, stderr: 'w'.repeat(6000) } });
  check('Cb6-diff-review-stderr', bdErr.decision === 'compressed' && bytes(windowOf(bdErr.result.stdout)) <= 30000 - 2048 - 6000 && bdErr.result.stdout.length + 6000 < 30000,
    `${bdErr.decision} ${bytes(windowOf((bdErr.result || {}).stdout || ''))}`);
  // A saved diff the host would show inline arrives whole; one character over, the window takes the room.
  const rl = review.split('\n');
  for (const over of [-2000, -1, 0]) {
    const edge = rl.join('\n').slice(0, 30000 + over);
    const ed = call(`Cb6-diff-edge${over}`, T, chEnv(T, 'bash', 'Bash', { command: 'git diff main' }, BASH(edge.slice(0, 2048), { persistedOutputPath: hostFile(T, `b7${over}.txt`, edge), persistedOutputSize: bytes(edge) })));
    const edOut = (ed.result || {}).stdout || '';
    check(`Cb6-diff-edge${over}`, ed.decision === 'compressed' && ed.reason === 'mod-expand' && (over < 0 ? edOut === edge && !('persistedOutputPath' in ed.result)
      : bytes(windowOf(edOut)) > 25000 && edOut.length < 30000 && ed.record.window.lines_hidden > 0), `${edge.length} ${ed.decision} ${ed.reason} ${edOut.length}`);
  }
  // One commit of ~680 changed lines over 6 files, from every command that prints it, main loop or
  // subagent: commit, subject and file headers stay, and the note counts each file's hidden hunks.
  const commit6 = ['commit 9aaa0490c1d2e3f405162738495a6b7c8d9e0f12', 'Author: Dev <dev@example.com>', 'Date:   Sat Dec 12 16:40:00 2026 +0200', '', '    feat(selection): read web blocks in marker order', '',
    ...Array.from({ length: 6 }, (_, f) => [`diff --git a/src/part_${f}.rs b/src/part_${f}.rs`, `index 3a4b5c${f}..9f8e7d${f} 100644`, `--- a/src/part_${f}.rs`, `+++ b/src/part_${f}.rs`,
      ...Array.from({ length: 4 }, (_, h) => [`@@ -${h * 60 + 10},6 +${h * 60 + 10},34 @@ impl Part${f} {`, ...Array.from({ length: 3 }, (_, i) => `     let before_${h}_${i} = self.marker(${i});`),
        ...Array.from({ length: 28 }, (_, i) => `+        let block_${f}_${h}_${i} = blocks.next().map(|b| b.text(${i}));`),
        ...Array.from({ length: 3 }, (_, i) => `     let after_${h}_${i} = self.marker(${i});`)]).flat()]).flat()].join('\n');
  const c6l = commit6.split('\n');
  const shows = ['git show 9aaa0490', 'git show --stat -p 9aaa0490', 'git log -p -1', 'git show --stat 9aaa0490 && git show 9aaa0490 | head -700'].map((command, k) => call('Cb6-show', T,
    chEnv(T, 'bash', 'Bash', { command }, BASH(commit6.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b8.txt', commit6), persistedOutputSize: bytes(commit6) }), k % 2 ? { agentId: 'agent-1' } : {})));
  const sh = (shows[0].result || {}).stdout || '';
  const shl = windowOf(sh).split('\n');
  check('Cb6-show-every-command', commit6.length > 40000 && shows.every((x) => x.decision === 'compressed' && x.result.stdout === sh), shows.map((x) => x.decision).join());
  check('Cb6-show-room', bytes(windowOf(sh)) > 26000 && sh.length < 30000 && c6l.filter((l) => /^(commit |diff |    feat)/.test(l)).every((l) => shl.includes(l)), `${bytes(windowOf(sh))} ${sh.length}`);
  const named = [...sh.matchAll(/(src\/part_\d\.rs) (\d) \(lines (\d+)–(\d+)\)/g)].map((m) => [m[1], Number(m[2]), Number(m[3]), Number(m[4])]);
  const lost = c6l.map((l, i) => [l, i + 1]).filter(([l]) => /^\+ /.test(l) && !shl.includes(l));
  check('Cb6-show-note-names-hidden-hunks', lost.length > 0 && named.length > 0 && lost.every(([l, n]) => named.some(([f, , a, b]) => l.includes(`block_${f[9]}_`) && n >= a && n <= b))
    && named.every(([f, n]) => new Set(lost.map(([l]) => l).filter((l) => l.includes(`block_${f[9]}_`)).map((l) => l.split('_')[2])).size === n), JSON.stringify(named));
  // A diff of headers only: a renamed or deleted file that went is a loss the note counts and places.
  const headersOnly = {
    renames: Array.from({ length: 400 }, (_, f) => [`diff --git a/src/old/component-${f}.tsx b/src/new/component-${f}.tsx`, 'similarity index 100%', `rename from src/old/component-${f}.tsx`, `rename to src/new/component-${f}.tsx`]).flat(),
    binaries: Array.from({ length: 300 }, (_, f) => [`diff --git a/assets/images/icon-${f}.png b/assets/images/icon-${f}.png`, 'deleted file mode 100644', `index 3a4b5c${f}..0000000`, `Binary files a/assets/images/icon-${f}.png and /dev/null differ`]).flat(),
  };
  for (const [name, body] of Object.entries(headersOnly)) {
    const all = ['commit 9aaa0490c1d2e3f405162738495a6b7c8d9e0f12', 'Author: Dev <dev@example.com>', '', '    chore: move files', '', ...body];
    const text = all.join('\n');
    const out = (call('Cb6-headers', T, chEnv(T, 'bash', 'Bash', { command: 'git show 9aaa0490' }, BASH(text.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b10.txt', text), persistedOutputSize: bytes(text) }))).result || {}).stdout || '';
    const shown = new Set(windowOf(out).split('\n'));
    const gone = all.map((l, i) => [l, i + 1]).filter(([l]) => l && !l.startsWith('index ') && !shown.has(l));
    const m = /Read it with offset\/limit \(line N there is line N of the diff\) for the ([\d,]+) hidden file header or commit lines \(lines (\d+)–(\d+)\)/.exec(out) || [];
    check(`Cb6-headers-only-${name}`, gone.length > 100 && gone.every(([, n]) => n >= m[2] && n <= m[3]) && Number(m[1].replace(',', '')) >= gone.length && !out.includes('no changed line'), `${gone.length} ${m.slice(1)} ${out.slice(-420)}`);
  }
  // A word diff and a diff filtered of its @@ lines: a hidden change is never called context or a header.
  const wordy = Array.from({ length: 4 }, (_, f) => [`diff --git a/src/w${f}.js b/src/w${f}.js`, `index 3a4b5c${f}..9f8e7d${f} 100644`, `--- a/src/w${f}.js`, `+++ b/src/w${f}.js`,
    ...Array.from({ length: 60 }, (_, h) => [`@@ -${h * 9 + 1},3 +${h * 9 + 1},3 @@`, `    const before_${f}_${h} = compute(oldArg);`, `    const value_${f}_${h} = compute([-oldArg-]{+newArg+}, "${'x'.repeat(60)}");`, `    const after_${f}_${h} = compute(oldArg);`]).flat()].join('\n')).join('\n');
  const bare = wordy.split('\n').filter((l) => /^(---|\+\+\+) |value_/.test(l)).flatMap((l) => (l[0] === ' ' ? [`-${l.replace(/\{.*\+\}/, '')}`, `+${l.replace(/\[.*-\]/, '')}`] : [l])).join('\n');
  for (const [name, command, text, counted] of [['word-diff', 'git diff --word-diff main', wordy, true], ['no-hunk-lines', "git diff -U0 main | grep '^[+-]'", bare, false]]) {
    const out = (call(`Cb6-${name}`, T, chEnv(T, 'bash', 'Bash', { command }, BASH(text.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b11.txt', text), persistedOutputSize: bytes(text) }))).result || {}).stdout || '';
    const shown = new Set(windowOf(out).split('\n'));
    const gone = text.split('\n').map((l, i) => [l, i + 1]).filter(([l]) => l.includes('value_') && !shown.has(l));
    const spans = [...out.matchAll(/src\/w(\d)\.js( \d+)? \(lines (\d+)–(\d+)\)/g)];
    check(`Cb6-${name}-note`, text.length > 30000 && gone.length > 0 && !/no changed line|hidden file header/.test(out) && spans.every((m) => Boolean(m[2]) === counted)
      && gone.every(([l, n]) => spans.some((m) => l.includes(`value_${m[1]}_`) && n >= m[3] && n <= m[4])), `${text.length} ${gone.length} ${out.slice(-600)}`);
  }
  eq('Cb6-show-inline-whole', (({ decision, reason }) => [decision, reason])(call('Cb6-show-inline', T, chEnv(T, 'bash', 'Bash', { command: 'git show 9aaa0490' }, BASH(commit6.slice(0, 29000))), { SLIM_PLAIN_BYTES: '8192' })), ['passthrough', 'plain-gate']);

  // Any other saved output keeps the 4,096 B window: a .txt file is data, not source.
  const plainBig = review.replace(/^(diff --git |--- a\/|\+\+\+ b\/|@@ )/gm, '# ');
  const pb = call('Cb6-saved-plain', T, chEnv(T, 'bash', 'Bash', { command: 'cat notes.txt' }, BASH(plainBig.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b6.txt', plainBig), persistedOutputSize: bytes(plainBig) })));
  check('Cb6-saved-plain-4096', pb.decision === 'compressed' && bytes(bodyOf(pb.result.stdout)) <= 4096, `${pb.decision} ${bytes(bodyOf((pb.result || {}).stdout || ''))}`);
  // Files printed to be read (sed -n line ranges; cat, head or tail of source): whole while inline, then a
  // window of the room that names the missing page.
  const src = Array.from({ length: 778 }, (_, i) => `    let row_${i} = self.folders.get(${i}).ok_or(Error::Gone)?;${i % 9 ? '' : ' // keep'}`).join('\n');
  const sedRun = (command, text, env, saved = true) => call('Cb18', T, chEnv(T, 'bash', 'Bash', { command }, saved
    ? BASH(text.slice(0, 2048), { persistedOutputPath: hostFile(T, 'b9.txt', text), persistedOutputSize: bytes(text) }) : BASH(text)), env);
  const crate = path.join(T, 'crate');
  mkdirSync(crate, { recursive: true });
  for (const [name, text] of [['a.rs', src], ['b.rs', src.replaceAll('row_', 'col_')], ['read me.md', src.replaceAll('row_', 'par_')]]) writeFileSync(path.join(crate, name), `${text}\n`);
  const printed = (command) => spawnSync('bash', ['-c', command], { cwd: crate, encoding: 'utf8' }).stdout;
  for (const [command, whole] of [["sed -n '1,380p;425,821p' ui/folders.rs", src], ["cd crates/src; sed -n '330,470p' search.rs; echo =====FILES; sed -n '1,646p' files.rs", src],
    ...['cat a.rs', 'cat -n a.rs', 'cat a.rs b.rs', 'head -n 700 a.rs', 'tail -n 740 b.rs', "cat 'read me.md'", 'cat a.rs; echo =====B; sed -n 1,400p b.rs'].map((c) => [c, printed(c)])]) {
    const sd = sedRun(command, whole);
    const sdOut = (sd.result || {}).stdout || '';
    const got = bodyOf(sdOut).split(/\n\nslim: [\d,]+ of [\d,]+ lines hidden/)[0].split('\n');
    const at = got.findIndex((l) => l.startsWith('[slim: '));
    const page = /lines hidden — Read (\S+) with offset (\d+), limit (\d+) for them, or print shorter ranges with sed -n/.exec(sdOut) || [];
    const back = [...got.slice(0, at), ...whole.split('\n').slice(page[2] - 1, Number(page[2]) - 1 + Number(page[3])), ...got.slice(at + 1)].join('\n');
    check(`Cb18-saved-${command}`, whole.length > 30000 && sd.decision === 'compressed' && bytes(got.join('\n')) > 26000 && sdOut.length < 30000
      && page[1] === handleOf(sdOut) && back === whole, `${whole.length} ${sd.decision} ${sdOut.length} ${page.slice(1)}`);
  }
  const jsonl = Array.from({ length: 120 }, (_, i) => JSON.stringify({ id: i, state: 'open', note: 'same words in every row' })).join('\n');
  eq('Cb18-inline-whole', ["sed -n '1,700p' a.rs", 'cat a.rs', 'head -n 700 a.rs'].map((c) => (({ decision, reason }) => [decision, reason])(sedRun(c, src.slice(0, 29000), { SLIM_PLAIN_BYTES: '8192' }, false))),
    Array(3).fill(['passthrough', 'windowed-read']));
  // Data goes to its engine by content, inline or saved; JSON and JSONL under a source name too.
  const csv = ['id,sku,title,price', ...Array.from({ length: 600 }, (_, i) => `${i},SKU-${1000 + i},Stoneware mug ${i % 7},${(i * 37) % 90}.50`)].join('\n');
  const json = JSON.stringify(Array.from({ length: 160 }, (_, i) => ({ id: i, state: 'open', note: 'same words in every row' })), null, 1);
  for (const [engine, name, text] of [['jsonl', 'rows.jsonl', jsonl], ['json', 'rows.json', json], ['csv', 'rows.csv', csv], ['log', 'app.log', APPLOG.slice(0, APPLOG.lastIndexOf('\n', 28000))]]) {
    for (const saved of [false, true]) {
      const runs = [`cat ${name}`, `sed -n '1,2000p' ${name}`, ...(engine === 'log' || engine === 'csv' ? [] : ['cat rows.md', "sed -n '1,2000p' rows.md"])].map((c) => sedRun(c, text, {}, saved));
      const got = runs.map((x) => [x.decision, x.record.engine, bodyOf((x.result || {}).stdout || '')]);
      check(`Cb18-data-${engine}-${saved ? 'saved' : 'inline'}`, got.every((g) => g[0] === 'compressed' && g[1] === engine && g[2] === got[0][2]), JSON.stringify(got.map((g) => [g[0], g[1], g[2].length])));
    }
  }
  // Code rows that share a comma count look like a table: a read of source files alone stays text.
  const goRows = (n) => Array.from({ length: n }, (_, i) => `\t\t{name: "case ${i}", in: ${i}, want: "out ${i}"},`).join('\n');
  const rsRows = Array.from({ length: 150 }, (_, i) => `        ("audio_mute_${i}", Idempotent, Scope::Audio),`).join('\n');
  for (const [command, text] of [["sed -n '10,159p' parse_test.go", goRows(150)], ['cat parse_test.go', goRows(150)], ["cd crates && sed -n '2581,2700p' src/mcp.rs; echo ==; sed -n 1,9p 'b c.rs'", rsRows]]) {
    const x = sedRun(command, text, {}, false);
    eq(`Cb18-source-rows-${command}`, [bytes(text) > 4096, x.decision, x.reason], [true, 'passthrough', 'windowed-read']);
  }
  const bigRows = sedRun("sed -n '10,900p' parse_test.go", goRows(890));
  check('Cb18-source-rows-saved', bigRows.record.engine === 'text' && bytes(bodyOf(bigRows.result.stdout)) > 26000 && bigRows.result.stdout.includes('shorter ranges'), `${bigRows.decision} ${bigRows.record.engine}`);
  for (const command of ["sed -n '1,601p' rows.txt", "sed -n '1,601p' a.go rows.csv", "cat a.go; sed -n '1,601p' rows.csv", 'cat a.go | head -601', "sed -n '1,601p' \"$F\"", 'psql -c "select 1"']) {
    eq(`Cb18-table-${command}`, (({ decision, record }) => [decision, record.engine])(sedRun(command, csv, {}, false)), ['compressed', 'csv']);
  }
  // A cut inside a long line hides no whole line, yet the note still names the page.
  const longLine = `${src.split('\n').slice(0, 399).join('\n')}\nconst blob = "${'QUJD'.repeat(5000)}";`;
  for (const [name, text] of [['last-line', longLine], ['first-line', longLine.split('\n').reverse().join('\n')], ['two-lines', `${'a1'.repeat(10000)}\n${'b2'.repeat(10000)}`]]) {
    const x = sedRun("sed -n '1,900p' a.js", text);
    const out = (x.result || {}).stdout || '';
    const m = /lines hidden or cut — Read (\S+) with offset (\d+), limit (\d+) for them, or print part of a long line with cut -c/.exec(out) || [];
    const [win, lines] = [windowOf(out).split('\n'), text.split('\n')];
    const at = win.findIndex((l) => /^\[slim: [\d,]+ B hidden\]$/.test(l));
    const [from, to] = [Number(m[2]), Number(m[2]) + Number(m[3]) - 1];
    check(`Cb18-long-line-${name}`, x.record.window.lines_hidden === 0 && x.record.window.bytes_hidden > 0 && m[1] === handleOf(out)
      && win.slice(0, from - 1).join('\n') === lines.slice(0, from - 1).join('\n') && from - 1 <= at && lines[from - 1] !== win[from - 1]
      && lines.slice(to).join('\n') === win.slice(win.length - (lines.length - to)).join('\n') && out.length < 30000, `${m.slice(1)} ${at} ${out.slice(-420)}`);
  }
  // A host limit raised by bashOutputMaxChars: whole up to 32,768 B, the usual threshold over it, then a window of that room.
  const raised = (command, text, env) => call('Cb19', T, chEnv(T, 'bash', 'Bash', { command }, BASH(text), { bash_output_max_chars: 150000 }), env);
  const bigDiff = [0, 1, 2].map((n) => commit6.replaceAll('part_', `part${n}_`)).join('\n');
  const bigSrc = [src, src, src].join('\n');
  for (const [name, command, text, reason] of [['diff', 'git diff main', bigDiff, 'plain-gate'], ['sed', "sed -n '1,2000p' a.rs", bigSrc, 'windowed-read'], ['cat', 'cat a.rs', bigSrc, 'windowed-read']]) {
    const upTo = (n) => text.slice(0, text.lastIndexOf('\n', n));
    const got = [upTo(32000), upTo(60000)].map((t) => raised(command, t)).map((x) => [x.decision, x.reason]);
    eq(`Cb19-raised-whole-${name}`, [...got, raised(command, upTo(32000), { SLIM_PLAIN_BYTES: '8192' }).reason], [['passthrough', reason], ['passthrough', 'plain-gate'], reason]);
    for (const [k, t, env] of [['over-default', text, {}], ['over-set', upTo(60000), { SLIM_PLAIN_BYTES: '8192' }]]) {
      const x = raised(command, t, env);
      const w = bytes(windowOf((x.result || {}).stdout || ''));
      check(`Cb19-raised-${k}-${name}`, bytes(text) > 65536 && x.decision === 'compressed' && w > 30000 && w <= 32768 && x.result.stdout.includes('with offset'), `${bytes(t)} ${x.decision} ${x.reason} ${w}`);
    }
  }
  for (const command of ["sed -n '1,700p' a.rs | grep row", "sed -n '1,700p' a.rs | head -700", "sed -n '1,700p' a.rs; wc -l a.rs", 'cat notes.txt', 'cat a.rs b.log', 'cat a.rs | head -700', 'head -c 40000 a.rs']) {
    const x = sedRun(command, src);
    check(`Cb18-other-4096-${command}`, x.decision === 'compressed' && bytes(bodyOf(x.result.stdout)) <= 4096 && !x.result.stdout.includes('shorter ranges'), `${x.decision} ${bytes(bodyOf((x.result || {}).stdout || ''))}`);
  }
  const { RANGE_CMD, SOURCE_CMD } = createRequire(import.meta.url)(path.join(SCRIPTS, 'delivery/channels.cjs'));
  for (const cmd of ['sed -n 330,470p a.rs', 'sed -n "10,$p" a.rs b.rs', "sed -n -e '5p' 'my file.rs'", 'cd "$DIR" && sed -n 1,9p a.rs\nsed -n 20,40p b.rs;',
    'cat a.rs', 'cat -n a.rs', 'cat a.rs src/b.tsx README.md', "cat 'my file.rs'", 'cat my\\ file.rs', 'cat "$D/a.rs"', 'cat src/*.liquid', 'cat .github/workflows/ci.yml', 'cat lib/min.js src/lock.ts',
    'head a.py', 'head -n 50 a.py', 'head -n50 a.py', 'head -50 a.py', 'tail a.py', 'tail -n 50 a.py', 'tail -n +50 a.py', 'tail -n+50 a.py', 'tail -50 a.py b.py',
    'cat a.rs; sed -n 1,400p b.rs', 'cd src && sed -n 1,9p notes.txt; echo ===B; cat -n b.ts\nhead -20 c.go;']) check(`Cb18-range-${cmd}`, RANGE_CMD.test(cmd), cmd);
  for (const cmd of ["sed -n '/fn a/,/^}/p' a.rs", "sed '1,5p' a.rs", "sed -n '1,5p'", 'sed -n 1,5p a.rs > b.rs', 'sed -n 1,5p <(git log)', 'sed -n 1,5p a.rs; echo $(git log)', 'echo "$(git log)"; sed -n 1,5p a.rs',
    'git log; sed -n 1,5p a.rs', 'sed -n 1,5p a.rs &', 'echo sed -n 1,5p a.rs',
    ...['notes.txt', 'page.html', 'icon.svg', 'dump.sql', 'app.log', 'rows.json', 'rows.jsonl', 'rows.csv', 'feed.xml', 'a.js.map', 'a.patch', 'yarn.lock', 'app.min.js', "'app.min.css'", 'package-lock.json', 'pnpm-lock.yaml',
      'Makefile', '.env', '"$F"', 'docs/adr/0137*', 'a.rsx', 'a.rs b.log', 'b.log a.rs', '-', '-A a.rs', '-n', 'a.rs | head', 'a.rs > b.rs', 'a.rs 2>/dev/null', 'a.rs && git log', 'a.rs || true', 'a.rs &', '<<EOF\na.rs\nEOF', '$(ls).rs', '`ls`.rs', '<(git log) a.rs'].map((x) => `cat ${x}`),
    'cat', 'head -c 500 a.rs', 'tail -c 500 a.rs', 'tail -f a.rs', 'tail -n 5 -f a.rs', 'head -n a.rs', 'head -20 notes.txt', 'tail -n +5 rows.csv', 'cat a.rs; sed -n 1,5p b.rs; cat c.log', 'cat a.rs; wc -l a.rs', 'bat a.rs', 'sudo cat a.rs', 'xcat a.rs']) check(`Cb18-not-range-${cmd}`, !RANGE_CMD.test(cmd), cmd);
  // The matcher sees every Bash command: a hostile 50 KB one must not make it backtrack for long.
  for (const [k, unit, end] of [['cat ', 'a', ''], ['cat ', 'a.rs ', '|'], ['cat ', '.min.rs', '|'], ['cat ', "'a.rs'", '|'], ['sed -n 1,5p ', 'a.rs ', '|'], ['sed -n 1,5p ', '.min.rs', '|'], ['', 'sed -n 1,5p a.rs;', '|'], ['cat "', 'a.rs$', ''], ['cat ', '\\ ', '|'], ['', 'cat a.rs;', '|'], ['', 'cat a.rs; sed -n 1,5p b.rs; echo x\n', '|'], ['cat a.rs', ' \n', '|'], ['head -n', ' ', 'x'], ['tail -', '9', 'x']]) {
    const cmd = `${k}${unit.repeat(Math.ceil(50000 / unit.length))}${end}`;
    const t = performance.now();
    check(`Cb18-hostile-${JSON.stringify(k + unit)}`, !RANGE_CMD.test(cmd) && !SOURCE_CMD.test(cmd) && performance.now() - t < 200, `${performance.now() - t} ms`);
  }
  for (const cmd of ['cat src/http/page.html', 'cat docs/https-setup.html', 'cat ~/work/http-server/public/index.html']) {
    const x = call('Cb6-path-word', T, chEnv(T, 'bash', 'Bash', { command: cmd }, persistedPage));
    check(`Cb6-path-word-${cmd}`, x.record.engine !== 'html', `${x.decision} ${x.record.engine}`);
  }
  const fu = call('Cb5-file', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s file://$PWD/page.html' }, persistedPage));
  check('Cb5-file-hint-absolute', fu.record.engine === 'html' && ((fu.result || {}).stdout || '').includes(`lookup({ path: ${JSON.stringify(path.join(T, 'page.html'))}, question`), ((fu.result || {}).stdout || '').slice(-400));
  const fx2 = call('Cb5-file-x', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s file://$HOME/page.html' }, persistedPage));
  check('Cb5-file-unresolved-no-hint', fx2.record.engine === 'html' && !fx2.record.hint, JSON.stringify(fx2.record));

  const lg = hostFile(T, 'b2.txt', APPLOG);
  const l = call('Cb7', T, chEnv(T, 'bash', 'Bash', { command: 'cat app.log' }, BASH(APPLOG.slice(0, 2048), { persistedOutputPath: lg, persistedOutputSize: bytes(APPLOG) })));
  eq('Cb7-log', [l.decision, l.record.engine], ['compressed', 'log']);
  // A log with no line worth keeping passes whole, and a grep pipeline is a hit list, never a log.
  const DEBUGLOG = Array.from({ length: 150 }, (_, i) => `${String(i + 1).padStart(6)}\t2026-10-19 10:${String(Math.floor(i / 60)).padStart(2, '0')}:${String(i % 60).padStart(2, '0')}.123 [DEBUG] band.picker - refresh tick ${i} for session s-${i % 7} (model segment, account work)`).join('\n');
  check('Cb7-debuglog-over-log-gate', bytes(DEBUGLOG) > createRequire(import.meta.url)(path.join(SCRIPTS, 'delivery/channels.cjs')).LOG_GATE, String(bytes(DEBUGLOG)));
  const dg = call('Cb7-grep-debug', T, chEnv(T, 'bash', 'Bash', { command: 'grep -n -i "clear\\|band" engine.log | head -120' }, BASH(DEBUGLOG)));
  eq('Cb7-grep-debug-whole', [dg.decision, dg.reason, dg.record.engine], ['passthrough', 'plain-gate', null]);
  const dc = call('Cb7-cat-debug', T, chEnv(T, 'bash', 'Bash', { command: 'cat engine.log' }, BASH(DEBUGLOG)));
  eq('Cb7-cat-debug-no-signal', [dc.decision, dc.reason], ['passthrough', 'no-signal']);
  const ge = call('Cb7-grep-error', T, chEnv(T, 'bash', 'Bash', { command: 'grep ERROR app.log' }, BASH(APPLOG)), { SLIM_PLAIN_BYTES: '8192' });
  eq('Cb7-grep-error-text', [ge.decision, ge.record.engine], ['compressed', 'text']);
  const { admit } = createRequire(import.meta.url)(path.join(SCRIPTS, 'delivery/channels.cjs'));
  for (const cmd of ['find . -name "*.log" | xargs grep -h WARN', 'find logs -name "*.log" -exec grep -H WARN {} +', 'sudo grep -n WARN /var/log/app.log', 'LC_ALL=C grep WARN app.log', 'zgrep WARN app.log.1.gz', '/usr/bin/grep WARN app.log']) {
    eq(`Cb7-grep-anywhere-${cmd}`, admit('bash', 'log', cmd), 'text');
  }
  for (const cmd of ['cat app.log', 'git log --grep=fix > a.log; cat a.log', 'cat rg.log']) eq(`Cb7-not-grep-${cmd}`, admit('bash', 'log', cmd), 'log');

  const evil = path.join(T, 'evil.txt');
  writeFileSync(evil, GO_TEST);
  const f = call('Cb8', T, chEnv(T, 'bash', 'Bash', { command: 'go test ./...' }, BASH('x', { persistedOutputPath: evil, persistedOutputSize: bytes(GO_TEST) })));
  eq('Cb8-forged', [f.decision, f.reason], ['passthrough', 'expand-refused']);
  eq('Cb8-image', call('Cb8-img', T, chEnv(T, 'bash', 'Bash', { command: 'cat a.png' }, BASH(F1, { isImage: true }))).reason, 'not-text');

  mkdirSync(path.join(T, 'spill'), { recursive: true });
  const sp = path.join(T, 'spill', 'slim-mcp-0123456789abcdef.json');
  writeFileSync(sp, F1);
  eq('Cb9-spill-read', call('Cb9', T, chEnv(T, 'bash', 'Bash', { command: `cat ${sp}` }, BASH(F1))).reason, 'spill-read');
  eq('Cb9-host-read', call('Cb9h', T, chEnv(T, 'bash', 'Bash', { command: `head -c 99999 ${go}` }, BASH(GO_TEST))).reason, 'spill-read');
  eq('Cb10-own-cli', call('Cb10', T, chEnv(T, 'bash', 'Bash', { command: `node ${SLIM} --report` }, BASH(F1))).reason, 'own-cli');
  eq('Cb11-source-json', call('Cb11', T, chEnv(T, 'bash', 'Bash', { command: 'cat templates/product.json' }, BASH(F1))).reason, 'read-guard');
  // The fixture's node tree renders to ~30.5 KB: whole under a raised host limit; over the default one
  // its deepest level folds.
  const rn = call('Cb14', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-39542.nodes.json' }, BASH(REST), { bash_output_max_chars: 60000 }));
  check('Cb14-figma-nodes', rn.decision === 'compressed' && rn.record.engine === 'figma-nodes' && String((rn.result || {}).stdout).startsWith('# figma node 3326:39542') && !String(rn.result.stdout).includes('deeper folded'), `${rn.decision} ${rn.record.engine}`);
  const rd = call('Cb14-default', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-39542.nodes.json' }, BASH(REST)));
  const rds = String((rd.result || {}).stdout);
  check('Cb14-default-depth-fold', rd.decision === 'compressed' && rd.record.engine === 'figma-nodes' && rds.length < 30000 && /^ +… \d+ nodes deeper folded$/m.test(rds) && rds.includes(' below depth 2 folded to fit'), `${rd.decision} ${rd.record.engine} ${rds.length}`);
  const rb = call('Cb15', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-1.nodes.json' }, BASH(REST_BIG)));
  check('Cb15-big-nodes-fold', rb.decision === 'compressed' && rb.record.engine === 'figma-nodes' && String((rb.result || {}).stdout).includes('nodes deeper folded') && bytes(String((rb.result || {}).stdout)) < 30000, `${rb.decision} ${rb.reason} ${rb.record.engine} ${rb.record.bytes_out}`);
  // Not even the root and its children fit: the JSON route (fit, else stub), never raw passthrough.
  const rw = call('Cb15-wide', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-1.nodes.json' }, BASH(REST_WIDE)));
  check('Cb15-wide-json-route', ['compressed', 'stubbed'].includes(rw.decision) && rw.record.engine !== 'figma-nodes' && String((rw.result || {}).stdout).length < 30000, `${rw.decision} ${rw.reason} ${rw.record.engine} ${rw.record.bytes_out}`);

  const rows = [];
  for (let i = 0; rows.join(',').length < 300000; i++) rows.push({ id: `${i}-${'abcdef0123456789'.repeat(1 + (i % 5)).slice(i % 7)}`, body: `unique text ${i} ${'lorem ipsum '.repeat(8 + (i % 13))}${i * 7919}`, a: null, b: null, c: {}, d: [] });
  const fit = call('Cb12-fit', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://api.example/rows' }, BASH(JSON.stringify({ rows }))));
  eq('Cb12-fit', [fit.decision, fit.record.engine, (fit.record.stages || []).includes('fit')], ['compressed', 'json', true]);
  // No row array to fit: the compressed view stays over the egress cap and is stubbed.
  const big = JSON.stringify(Object.fromEntries(Array.from({ length: 400 }, (_, i) => [`k${i}`, { token: `${i}-`.repeat(400), gone: null }])));
  const st = call('Cb12', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://api.example/rows' }, BASH(big)));
  eq('Cb12-egress-stub', [st.decision, st.reason, st.record.engine], ['stubbed', 'egress-cap', 'stub']);
  const ss = (st.result || {}).stdout || '';
  check('Cb12-stub-text', ss.startsWith('<<slim stub>> Bash returned ') && /^slim: stub [\d,]+ B → [\d,]+ B/m.test(ss) && bytes(ss) <= 1300, ss.slice(0, 200));
  const sf = /^full=(\S+)$/m.exec(ss);
  check('Cb12-stub-spill', !!sf && readFileSync(sf[1], 'utf8') === big, sf && sf[1]);

  const slimmed = (a.result || {}).stdout || '';
  const back = call('Cb13', T, chEnv(T, 'bash', 'Bash', { command: 'cat out.txt' }, BASH(`${slimmed}`)), { SLIM_STUB_BYTES: '1200' });
  eq('Cb13-already-slim', [back.decision, back.reason], ['passthrough', 'already-slim']);

  // The host saves Bash output past its inline limit (characters of stdout + stderr) to a file and shows
  // the model a 2 KB preview: slim's answer, figure and handle included, stays under that limit.
  const rows3k = JSON.stringify(Array.from({ length: 3000 }, (_, i) => ({ id: i, name: `item ${i}`, email: `user${i}@example.com`, score: (i * 37) % 101, active: i % 2 === 0 })));
  const gen = { command: 'node -e "console.log(JSON.stringify(rows))"' };
  const shown = (x) => String((x.result || {}).stdout || '').length + String((x.result || {}).stderr || '').length;
  const fits = (x, limit) => ['compressed', 'stubbed'].includes(x.decision) && shown(x) < limit;
  const d30 = call('Cb16-default', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k)));
  check('Cb16-default-under-30000', fits(d30, 30000) && d30.record.bytes_in > 200000, `${d30.decision} ${shown(d30)}`);
  const up = call('Cb16-env-raise', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k)), { BASH_MAX_OUTPUT_LENGTH: '100000' });
  check('Cb16-env-cannot-raise', fits(up, 30000), `${up.decision} ${shown(up)}`);
  const low = call('Cb16-env-12000', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k)), { BASH_MAX_OUTPUT_LENGTH: '12000' });
  check('Cb16-env-12000', fits(low, 12000) && shown(d30) >= 12000, `${low.decision} ${shown(low)} (default ${shown(d30)})`);
  const set = call('Cb16-setting-12000', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k), { bash_output_max_chars: 12000 }));
  check('Cb16-setting-12000', fits(set, 12000), `${set.decision} ${shown(set)}`);
  // The last guard, whatever the engine fitted: stderr fills the rest of the limit.
  const loud = call('Cb16-stderr', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k, { stderr: 'w'.repeat(29000) })));
  eq('Cb16-stderr-json-stub', [loud.decision, loud.reason, loud.record.engine], ['stubbed', 'egress-cap', 'stub']);
  check('Cb16-stderr-stub-fits', shown(loud) < 30000, `${shown(loud)}`);
  // Not even the stub fits beside this stderr: the raw stdout is the host's to save, not a stub of it.
  const louder = call('Cb16-stderr-all', T, chEnv(T, 'bash', 'Bash', gen, BASH(rows3k, { stderr: 'w'.repeat(29900) })));
  eq('Cb16-stderr-all-pass', [louder.decision, louder.reason], ['passthrough', 'egress-cap']);
  // A node tree folds against the room the stderr leaves; when no fold fits, its stub does.
  const loudRest = call('Cb16-stderr-rest', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-39542.nodes.json' }, BASH(REST, { stderr: 'w'.repeat(25000) })));
  check('Cb16-stderr-rest-fits', ['compressed', 'stubbed'].includes(loudRest.decision) && shown(loudRest) < 30000, `${loudRest.decision} ${loudRest.reason} ${shown(loudRest)}`);
  const loudRest2 = call('Cb16-stderr-rest-29000', T, chEnv(T, 'bash', 'Bash', { command: 'cat AbC123-3326-39542.nodes.json' }, BASH(REST, { stderr: 'w'.repeat(29000) })));
  check('Cb16-stderr-rest-29000-fits', ['compressed', 'stubbed'].includes(loudRest2.decision) && shown(loudRest2) < 30000, `${loudRest2.decision} ${loudRest2.reason} ${shown(loudRest2)}`);
  const loudText = call('Cb16-stderr-text', T, chEnv(T, 'bash', 'Bash', { command: 'npx jest --ci' }, BASH(TESTOUT, { stderr: 'w'.repeat(29000) })), { SLIM_PLAIN_BYTES: '8192' });
  eq('Cb16-stderr-text-stub', [loudText.decision, loudText.reason, loudText.record.engine], ['stubbed', 'egress-cap', 'stub']);
  check('Cb16-stderr-text-fits', shown(loudText) < 30000, `${shown(loudText)}`);
  // Any engine's output over the egress cap is stubbed, never passed through raw: here a log.
  const capLog = call('Cb16-log-cap', T, chEnv(T, 'bash', 'Bash', { command: 'cat app.log' }, BASH(APPLOG), { bash_output_max_chars: 4000 }));
  eq('Cb16-log-cap-stub', [capLog.decision, capLog.reason, capLog.record.engine], ['stubbed', 'egress-cap', 'stub']);
  const capFull = /^full=(\S+)$/m.exec(String((capLog.result || {}).stdout || ''));
  check('Cb16-log-cap-spill', !!capFull && /\.txt$/.test(capFull[1]) && readFileSync(capFull[1], 'utf8') === APPLOG, capFull && capFull[1]);
  check('Cb16-log-cap-fits', shown(capLog) < 4000 && String(capLog.result.stdout).includes('(format=text)'), `${shown(capLog)}`);
  // A browser snapshot printed by a command is plain text to Bash: the a11y engine is MCP's only.
  const snapBash = readFileSync(path.join(FIX, 'a11y-plp.txt'), 'utf8').repeat(3);
  const sb = call('Cb17-a11y-is-text', T, chEnv(T, 'bash', 'Bash', { command: 'cat snapshot.txt' }, BASH(snapBash)));
  eq('Cb17-a11y-is-text', [sb.decision, sb.record.engine], ['compressed', 'text']);
  // A path listing: folded only under a listing command, from 8 KB; the spill is the listing as printed.
  const FIND = readFileSync(path.join(FIX, 'listing-theme-find.txt'), 'utf8');
  const fl = call('Cb17-listing', T, chEnv(T, 'bash', 'Bash', { command: 'find . -type f' }, BASH(FIND)));
  eq('Cb17-listing', [fl.decision, fl.record.engine, fl.record.stages], ['compressed', 'listing', ['listing']]);
  const flOut = String((fl.result || {}).stdout || '');
  check('Cb17-listing-body', flOut.startsWith('<<slim-listing>> flat · 2,300 paths') && !!handleOf(flOut) && /\.txt$/.test(handleOf(flOut)) && readFileSync(handleOf(flOut), 'utf8') === FIND, flOut.slice(0, 120));
  eq('Cb17-listing-cat-is-text', call('Cb17-cat', T, chEnv(T, 'bash', 'Bash', { command: 'cat paths.txt' }, BASH(FIND))).record.engine, 'text');
  eq('Cb17-listing-under-gate', call('Cb17-small', T, chEnv(T, 'bash', 'Bash', { command: 'find .' }, BASH(FIND.slice(0, 8000)))).reason, 'size-gate');
  const lsr = readFileSync(path.join(FIX, 'listing-node-modules-ls-R.txt'), 'utf8');
  const lsFit = call('Cb17-listing-fit', T, chEnv(T, 'bash', 'Bash', { command: 'ls -R node_modules' }, BASH(lsr), { bash_output_max_chars: 30000 }));
  eq('Cb17-listing-fit', [lsFit.decision, lsFit.record.engine, lsFit.record.stages], ['compressed', 'listing', ['listing', 'fold4', 'fold0']]);
  eq('Cb17-listing-mcp-as-text', (({ decision, reason }) => [decision, reason])(call('Cb17-mcp', T, envelope(T, [{ type: 'text', text: FIND }], { tool: 'mcp__x__files' }))), ['stubbed', 'non-json']);
}

// C-read
{
  const T = newT();
  const orders = ORDERS(380);
  check('Cr-orders-300k', bytes(orders) > 300000, String(bytes(orders)));
  mkdirSync(path.join(T, 'data'), { recursive: true });
  const fp = path.join(T, 'data', 'orders.json');
  writeFileSync(fp, orders);
  const page = orders.slice(0, 20000);
  const readRec = (filePath, content, x = {}) => ({ type: 'text', file: { filePath, content, numLines: content.split('\n').length, startLine: 1, totalLines: orders.split('\n').length, ...x } });
  const a = call('Cr1', T, chEnv(T, 'read', 'Read', { file_path: fp }, readRec(fp, page, { truncatedByTokenCap: true })));
  eq('Cr1-compressed', [a.decision, a.record.engine, a.record.channel, a.record.bytes_in], ['compressed', 'json', 'read', bytes(orders)]);
  eq('Cr1-bytes-seen-is-the-cut', a.record.bytes_seen, bytes(page));
  const f = (a.result || {}).file || {};
  eq('Cr1-shape', [a.result && a.result.type, f.filePath, f.startLine, f.numLines === String(f.content).split('\n').length, 'truncatedByTokenCap' in f, f.totalLines], ['text', fp, 1, true, false, orders.split('\n').length]);
  check('Cr1-note', String(f.content).includes('\n\nslim: compressed view — line numbers are not file lines; Read with offset/limit before an Edit\n\nslim: compressed '), String(f.content).slice(-400));
  const h = handleOf(String(f.content));
  check('Cr1-copy', !!h && /\/spill\/slim-mcp-[0-9a-f]{16}\.json$/.test(h) && readFileSync(h, 'utf8') === orders, h);
  check('Cr1-sentinel-dropped', !String(f.content).includes('SENTINEL-ORDER-0217'), 'sentinel kept');
  eq('Cr2-not-truncated', call('Cr2', T, chEnv(T, 'read', 'Read', { file_path: fp }, readRec(fp, orders))).reason, 'read-guard');
  const tpl = path.join(T, 'templates');
  mkdirSync(tpl, { recursive: true });
  writeFileSync(path.join(tpl, 'x.json'), orders);
  eq('Cr3-source-json', call('Cr3', T, chEnv(T, 'read', 'Read', { file_path: path.join(tpl, 'x.json') }, readRec(path.join(tpl, 'x.json'), page, { truncatedByTokenCap: true }))).reason, 'read-guard');
  const code = readFileSync(SLIM, 'utf8');
  eq('Cr3-code', call('Cr3c', T, chEnv(T, 'read', 'Read', { file_path: SLIM }, readRec(SLIM, code, { truncatedByTokenCap: true }))).reason, 'read-guard');
  // fe:stt-drafter Reads its rule files one by one: plugin reference markdown comes back whole.
  const rules = path.join(ROOT, 'plugins/base/references/steps-to-test/item-rules.md');
  eq('Cr3-reference-md', call('Cr3r', T, chEnv(T, 'read', 'Read', { file_path: rules }, readRec(rules, readFileSync(rules, 'utf8')))).reason, 'read-guard');
  eq('Cr4-offset', call('Cr4', T, chEnv(T, 'read', 'Read', { file_path: fp, offset: 10 }, readRec(fp, page, { truncatedByTokenCap: true }))).reason, 'windowed-read');
  eq('Cr5-spill-read', call('Cr5', T, chEnv(T, 'read', 'Read', { file_path: h }, readRec(h, page, { truncatedByTokenCap: true }))).reason, 'spill-read');
  const logp = path.join(T, 'data', 'app.log');
  const log60 = APPLOG.slice(0, 61440);
  writeFileSync(logp, log60);
  const l = call('Cr6', T, chEnv(T, 'read', 'Read', { file_path: logp }, readRec(logp, log60)));
  eq('Cr6-log', [l.decision, l.record.engine], ['compressed', 'log']);
  // Only slim's own names in the spill root are spill reads; a user's file there is a file.
  const own = path.join(T, 'spill', 'slim-export.log');
  writeFileSync(own, log60);
  eq('Cr6b-foreign-name-in-spill-root', call('Cr6b', T, chEnv(T, 'read', 'Read', { file_path: own }, readRec(own, log60))).decision, 'compressed');
  eq('Cr7-page', call('Cr7', T, chEnv(T, 'read', 'Read', { file_path: path.join(FIX, 'page.html') }, readRec(path.join(FIX, 'page.html'), PAGE))).reason, 'read-guard');
  eq('Cr8-image', call('Cr8', T, chEnv(T, 'read', 'Read', { file_path: '/x.png' }, { type: 'image', file: { base64: 'AAAA', type: 'image/png', originalSize: 4 } })).reason, 'not-text');
  // A Figma REST nodes response is JSON the read channel admits, compressed by its own engine.
  const np = path.join(T, 'data', 'AbC123-3326-39542.nodes.json');
  writeFileSync(np, REST);
  const n = call('Cr9', T, chEnv(T, 'read', 'Read', { file_path: np }, { type: 'text', file: { filePath: np, content: REST.slice(0, 20000), numLines: 1, startLine: 1, totalLines: 1, truncatedByTokenCap: true } }));
  eq('Cr9-figma-nodes', [n.decision, n.record.engine, n.record.bytes_in], ['compressed', 'figma-nodes', bytes(REST)]);
  const nc = String(((n.result || {}).file || {}).content);
  const nh = handleOf(nc);
  check('Cr9-tree', nc.startsWith('# figma node 3326:39542 — ') && nc.includes('\nnodes: 303 visible · 0 hidden dropped · 0 folded\n'), nc.slice(0, 300));
  check('Cr9-spill-json', !!nh && /\/spill\/slim-mcp-[0-9a-f]{16}\.json$/.test(nh) && readFileSync(nh, 'utf8') === REST, nh);
  // A node tree over the egress cap folds its deepest level, never raw passthrough.
  const bp = path.join(T, 'data', 'AbC123-3326-1.nodes.json');
  writeFileSync(bp, REST_BIG);
  const bn = call('Cr10', T, chEnv(T, 'read', 'Read', { file_path: bp }, { type: 'text', file: { filePath: bp, content: REST_BIG.slice(0, 20000), numLines: 1, startLine: 1, totalLines: 1, truncatedByTokenCap: true } }));
  const bc = String(((bn.result || {}).file || {}).content);
  check('Cr10-big-nodes-fold', bn.decision === 'compressed' && bn.record.engine === 'figma-nodes' && bc.includes('nodes deeper folded') && bytes(bc) <= 65536 + 1024, `${bn.decision} ${bn.reason} ${bn.record.engine} ${bn.record.bytes_out}`);
  const bh = handleOf(bc) || (/^full=(\S+)$/m.exec(bc) || [])[1];
  check('Cr10-spill-json', !!bh && /\.json$/.test(bh) && readFileSync(bh, 'utf8') === REST_BIG, bh);
}

// A block array's stub limit: a big block fills what a small note leaves, not half of it.
{
  const T = newT();
  const a = call('Sb1', T, envelope(T, [{ type: 'text', text: 'note: here are the orders' }, { type: 'text', text: ORDERS(380) }]));
  const big = Array.isArray(a.result) ? bytes(a.result[1].text) : 0;
  check('Sb1-share-by-size', a.decision === 'compressed' && big > 24576 && big <= 32768, `${a.decision} ${big}`);
}

// C-webfetch, C-websearch, C-grep, C-agent
{
  const T = newT();
  const wf = { bytes: bytes(PAGE), code: 200, codeText: 'OK', result: PAGE, durationMs: 120, url: 'https://shop.example/p' };
  const a = call('Cw1', T, chEnv(T, 'webfetch', 'WebFetch', { url: 'https://shop.example/p', prompt: 'list the scripts' }, wf));
  eq('Cw1-html', [a.decision, a.record.engine, a.record.channel], ['compressed', 'html', 'webfetch']);
  eq('Cw1-keys', Object.keys(a.result || {}), Object.keys(wf));
  check('Cw1-result', String((a.result || {}).result).startsWith('# Northwind Ceramics') && (a.result || {}).url === wf.url, String((a.result || {}).result).slice(0, 80));
  const wn = call('Cw2', T, chEnv(T, 'webfetch', 'WebFetch', { url: 'https://api.figma.example/v1/files/K/nodes', prompt: 'raw' }, { ...wf, bytes: bytes(REST), result: REST }));
  eq('Cw2-figma-nodes', [wn.decision, wn.record.engine, String((wn.result || {}).result).startsWith('# figma node 3326:39542')], ['compressed', 'figma-nodes', true]);
  const wb = call('Cw3', T, chEnv(T, 'webfetch', 'WebFetch', { url: 'https://api.figma.example/v1/files/K/nodes', prompt: 'raw' }, { ...wf, bytes: bytes(REST_BIG), result: REST_BIG }));
  check('Cw3-big-nodes-fold', wb.decision === 'compressed' && wb.record.engine === 'figma-nodes' && String((wb.result || {}).result).includes('nodes deeper folded') && bytes(String((wb.result || {}).result)) <= 32768 + 1024, `${wb.decision} ${wb.reason} ${wb.record.engine} ${wb.record.bytes_out}`);
  // A markdown page over SLIM_PLAIN_BYTES: the window keeps the section the fetch prompt asks about.
  const md = Array.from({ length: 80 }, (_, s) => [`## Section ${s}: ${s === 31 ? 'Webhook retries' : `Topic ${s}`}`,
    ...Array.from({ length: 22 }, (_, i) => (s === 31 ? `A failed webhook delivery is retried ${i + 1} times with backoff.` : `Paragraph ${s}.${i} of the guide, plain prose here.`))].join('\n')).join('\n');
  const wfMd = (prompt) => call('Cw4', T, chEnv(T, 'webfetch', 'WebFetch', { url: 'https://docs.example/guide', ...(prompt ? { prompt } : {}) }, { ...wf, bytes: bytes(md), result: md }));
  const fq = wfMd('How many times are webhook deliveries retried?');
  const fr = String((fq.result || {}).result);
  check('Cw4-focus-section', fq.decision === 'compressed' && fq.record.engine === 'text' && fr.includes('## Section 31: Webhook retries') && fr.includes('retried 22 times'), `${fq.decision} ${fr.slice(0, 80)}`);
  const fn = wfMd(null);
  const fz = wfMd('zebra giraffe');
  check('Cw4-no-prompt-head-tail', fn.decision === 'compressed' && !String(fn.result.result).includes('Webhook retries'), String(fn.result && fn.result.result).slice(0, 80));
  check('Cw4-no-match-same-window', bodyOf(fz.result.result) === bodyOf(fn.result.result), 'a prompt with no match moved the window');

  const huge = Array.from({ length: 2500 }, (_, i) => `Result ${i}: northwind ceramics review number ${i} — ${'text '.repeat(6)}`).join('\n');
  const ws = { query: 'northwind ceramics', results: [{ tool_use_id: 'srv_1', content: [{ title: 'x', url: 'https://a.example' }] }, huge, 'short summary'], durationSeconds: 2.1 };
  const b = call('Cs1', T, chEnv(T, 'websearch', 'WebSearch', { query: 'northwind ceramics' }, ws));
  eq('Cs1-window', [b.decision, b.record.engine, b.record.channel], ['compressed', 'text', 'websearch']);
  const br = b.result || {};
  check('Cs1-others-untouched', JSON.stringify(br.results[0]) === JSON.stringify(ws.results[0]) && br.results[2] === 'short summary' && /\[slim: [\d,]+ of 2,500 lines hidden/.test(br.results[1]) && br.query === ws.query, JSON.stringify(br).slice(0, 200));

  const content = Array.from({ length: 3000 }, (_, i) => `src/components/card-${i % 40}/index-${i}.ts:${10 + (i % 300)}:  const price = item.price * qty; // ${i}`).join('\n');
  const g = call('Cg1', T, chEnv(T, 'grep', 'Grep', { pattern: 'price', output_mode: 'content' }, { mode: 'content', numFiles: 40, filenames: [], content, numLines: 3000, numMatches: 3000 }));
  eq('Cg1-window', [g.decision, g.record.engine, (g.result || {}).numMatches, (g.result || {}).numLines, (g.result || {}).numFiles], ['compressed', 'text', 3000, 3000, 40]);
  check('Cg1-marker', /\[slim: [\d,]+ of 3,000 lines hidden/.test((g.result || {}).content) && bytes(bodyOf((g.result || {}).content)) <= 8192, '');
  const files = Array.from({ length: 3000 }, (_, i) => `/repo/src/components/card-${i % 40}/part-${i}.liquid`);
  const gf = call('Cg2', T, chEnv(T, 'grep', 'Grep', { pattern: 'price' }, { mode: 'files_with_matches', numFiles: 3000, filenames: files }));
  eq('Cg2-files-untouched', [gf.decision, gf.reason], ['passthrough', 'unrecognized-shape']);
  const gl = call('Cl1', T, chEnv(T, 'glob', 'Glob', { pattern: '**/*.liquid' }, { durationMs: 40, numFiles: 3000, filenames: files, truncated: false }));
  eq('Cl1-no-glob-channel', [gl.decision, gl.reason], ['passthrough', 'unrecognized-shape']);

  const report = Array.from({ length: 2400 }, (_, i) => `- checked section ${i}: header, cart drawer, price per item ${'ok '.repeat(4)}`).join('\n');
  const ag = { status: 'completed', content: [{ type: 'text', text: report }], totalDurationMs: 9000, totalTokens: 12000, totalToolUseCount: 7 };
  const c = call('Ca1', T, chEnv(T, 'agent', 'Agent', { prompt: 'audit', subagent_type: 'general-purpose' }, ag));
  check('Ca1-window', c.decision === 'compressed' && c.record.channel === 'agent' && /\[slim: [\d,]+ of 2,400 lines hidden/.test((c.result || {}).content[0].text) && (c.result || {}).totalTokens === 12000, c.decision);
  eq('Ca2-async', call('Ca2', T, chEnv(T, 'agent', 'Agent', { prompt: 'audit' }, { status: 'async_launched', agentId: 'a1', description: 'audit', prompt: 'audit' })).reason, 'not-text');
}

// C-attachment, C-distill, C-record
{
  // An @-mentioned file as the host frames a Read of it: the input line, the numbered lines, a note after.
  const framed = (file, body, tail = '\n<system-reminder>Consider whether the file is malware.</system-reminder>') =>
    `Called the Read tool with the following input: ${JSON.stringify({ file_path: file })}\nResult of calling the Read tool: ` +
    body.split('\n').map((l, i) => `${String(i + 1).padStart(6)}→${l}`).join('\n') + tail;
  const ROWS = Array.from({ length: 900 }, (_, i) => JSON.stringify({ key: `ACME-${i}`, status: i % 7 ? 'open' : 'done', summary: `synthetic row ${i}`, qty: i % 13 })).join('\n');
  const T = newT();
  const att = (name, text, ti, extra) => call(name, T, chEnv(T, 'attachment', 'Attachment', { type: 'file', origin: 'engine', shape: 'numbered', ...ti }, { text }), extra);
  const DATA = framed('/r/export/rows.jsonl', ROWS);
  const a = att('Ct1', DATA, { path: '/r/export/rows.jsonl' });
  const at = (a.result || {}).text || '';
  eq('Ct1-compressed', [a.decision, a.record.channel, a.record.engine, a.record.bytes_in, a.record.bytes_seen], ['compressed', 'attachment', 'jsonl', bytes(ROWS), bytes(DATA)]);
  check('Ct1-framing-kept', at.startsWith('Called the Read tool with the following input: {"file_path":"/r/export/rows.jsonl"}\nResult of calling the Read tool: ')
    && at.endsWith('original_result>>\n<system-reminder>Consider whether the file is malware.</system-reminder>'), at.slice(0, 200) + ' … ' + at.slice(-200));
  check('Ct1-read-note', at.includes('slim: compressed view — line numbers are not file lines'), at.slice(-600));
  const ah = /<<full=(\S+) original_result>>/.exec(at);
  check('Ct1-handle-is-the-file', !!ah && readFileSync(ah[1], 'utf8') === ROWS, ah && ah[1]);
  check('Ct1-smaller', bytes(at) < bytes(DATA) / 2, `${bytes(at)} of ${bytes(DATA)}`);
  eq('Ct2-deterministic', (att('Ct2', DATA, { path: '/r/export/rows.jsonl' }).result || {}).text, at);
  // Asked again after a compaction: the mod sends record:false, so the answer comes back with no second line.
  const linesBefore = logLines(`${T}/spill`).length;
  const again = call('Ct7', T, { ...chEnv(T, 'attachment', 'Attachment', { type: 'file', origin: 'engine', shape: 'numbered', path: '/r/export/rows.jsonl' }, { text: DATA }), record: false });
  eq('Ct7-asked-again-no-line', [(again.result || {}).text === at, logLines(`${T}/spill`).length - linesBefore], [true, 0]);
  const pretty = framed('/r/export/orders.json', JSON.stringify(JSON.parse(ORDERS(240)), null, 2));
  eq('Ct3-json', [att('Ct3', pretty, { path: '/r/export/orders.json' }).decision], ['compressed']);
  const src = framed('/r/src/big.ts', Array.from({ length: 3000 }, (_, i) => `const v${i} = ${i};`).join('\n'));
  const pkg = framed('/r/package.json', JSON.stringify(JSON.parse(ORDERS(240)), null, 2));
  eq('Ct4-passes', [att('Ct4a', src, { path: '/r/src/big.ts' }).reason, att('Ct4b', pkg, { path: '/r/package.json' }).reason, att('Ct4c', ROWS, { shape: 'raw' }).reason],
    ['read-guard', 'read-guard', 'read-guard']);
  eq('Ct5-no-framing-by-content', att('Ct5', DATA.slice(DATA.indexOf('\n') + 1), {}).decision, 'compressed');
  const T1 = newT();
  call('Ct6', T1, chEnv(T1, 'attachment', 'Attachment', { type: 'file', origin: 'engine', shape: 'raw' }, null, { pre: 'read-guard', bytes_in: 70000 }));
  eq('Ct6-pre-line-at-2', logLines(`${T1}/spill`).map((l) => [l.channel, l.reason, l.bytes_in]), [['attachment', 'read-guard', 70000]]);
  const T1b = newT();
  call('Ct6b', T1b, chEnv(T1b, 'attachment', 'Attachment', { type: 'file', origin: 'engine', shape: 'raw' }, null, { pre: 'read-guard', bytes_in: 70000 }), { SLIM_DEBUG: '1' });
  eq('Ct6-none-at-1', logLines(`${T1b}/spill`).length, 0);

  const T2 = newT();
  const d = spawn(T2, JSON.stringify({ v: 1, text: PAGE, hint: { source: 'https://shop.example/p' }, cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  let dj = null;
  try { dj = JSON.parse(d.stdout); } catch (_) {}
  check('Cd1-html', d.status === 0 && dj && dj.v === 1 && dj.engine === 'html' && dj.decision === 'compressed' && dj.text.startsWith('# Northwind') && dj.bytesOut <= 49152, d.stdout.slice(0, 200));
  check('Cd1-writes-nothing', !existsSync(path.join(T2, 'spill')), 'distill wrote into the spill dir');
  const big = APPLOG + APPLOG;
  const host = hostFile(T2, 'd1.txt', big);
  const d2 = spawn(T2, JSON.stringify({ v: 1, host_path: host, budgetBytes: 8192, cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  let d2j = null;
  try { d2j = JSON.parse(d2.stdout); } catch (_) {}
  check('Cd2-host', d2j && d2j.engine === 'log' && d2j.bytesIn === bytes(big) && d2j.bytesOut <= 8192, d2.stdout.slice(0, 200));
  const d3 = spawn(T2, JSON.stringify({ v: 1, host_path: path.join(T2, 'x.txt'), cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  check('Cd3-forged-host', JSON.parse(d3.stdout || '{}').decision === 'refused', d3.stdout);
  const d4 = spawn(T2, JSON.stringify({ v: 1, path: path.join(FIX, 'git-diff.txt'), budgetBytes: 8192, cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  check('Cd4-path', JSON.parse(d4.stdout || '{}').bytesOut <= 8192, d4.stdout.slice(0, 120));
  check('Cd5-no-log', !existsSync(path.join(T2, 'spill', LOG)), 'distill logged');
  // A diff whose file headers alone overflow the budget: the diff window fits, every marker counts original lines.
  const manyFiles = Array.from({ length: 400 }, (_, f) => [`diff --git a/sections/file-${f}.liquid b/sections/file-${f}.liquid`, 'index 1111111..2222222 100644',
    `--- a/sections/file-${f}.liquid`, `+++ b/sections/file-${f}.liquid`, '@@ -1 +1 @@', `-old ${f}`, `+new ${f}`].join('\n')).join('\n');
  const d7 = spawn(T2, JSON.stringify({ v: 1, text: manyFiles, budgetBytes: 8192, cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  let d7j = null;
  try { d7j = JSON.parse(d7.stdout); } catch (_) {}
  const d7l = d7j ? d7j.text.split('\n') : [];
  const d7Hidden = d7l.filter((l) => /^\[slim: [\d,]+ of 2,800 lines hidden \([\d,]+ B\)\]$/.test(l)).reduce((n, l) => n + Number(l.match(/^\[slim: ([\d,]+)/)[1].replace(/,/g, '')), 0);
  check('Cd7-diff-headers-over-budget', d7j && d7j.decision === 'compressed' && d7j.bytesOut <= 8192 && d7j.text.startsWith('diff --git a/sections/file-0.liquid')
    && d7l.every((l) => !/^\[slim: [\d,]+ B hidden\]$/.test(l)) && d7Hidden + d7l.filter((l) => !l.startsWith('[slim: ')).length === 2800, d7.stdout.slice(0, 200));
  // A crush would cite rows by a file distill never writes: the rows come back inline, windowed.
  const d6 = spawn(T2, JSON.stringify({ v: 1, text: ORDERS(240), cwd: T2, session_id: 's1' }), { args: ['--distill'] });
  let d6j = null;
  try { d6j = JSON.parse(d6.stdout); } catch (_) {}
  check('Cd6-rows-inline', d6j && d6j.decision === 'compressed' && d6j.reason === 'rows-inline' && d6j.bytesOut <= 49152
    && d6j.text.includes('ORD-0001') && d6j.text.includes('SENTINEL-ORDER-0217') && !d6j.text.includes('<<full='), d6.stdout.slice(0, 200));

  const T3 = newT();
  const r = spawn(T3, JSON.stringify({ tool_use_id: 'toolu_r', decision: 'failed', reason: 'timeout', rung: 'url', engine: 'html', model: 'haiku', tokens: null, bytes_in: 5, bytes_out: 0, ms: 30000, cwd: T3 }), { args: ['--record'], extra: { SLIM_DEBUG: undefined } });
  check('Cr-record-exit', r.status === 0 && r.stdout === '', `exit ${r.status}`);
  eq('Cr-record-line', logLines(`${T3}/spill`).map((l) => [l.src, l.channel, l.entry, l.tool, l.tool_use_id, l.decision, l.reason, l.rung, l.engine, l.model, l.tokens, l.lvl]),
    [['slim', 'lookup', 'mod', 'mcp__slim__lookup', 'toolu_r', 'failed', 'timeout', 'url', 'html', 'haiku', null, 0]]);
}

// Cp — the prompt channel (--prompt): data spans of a pasted prompt replaced in place, spilled to the
// project's durable .claude/slim/prompt/, prose kept byte for byte; Cx — the spill access lines.
{
  const { jsonBlobs } = createRequire(import.meta.url)(path.join(SCRIPTS, 'engines/index.cjs'));
  const prompt = (T, text, root = T, extra = {}) => {
    const r = spawn(T, JSON.stringify({ v: 1, text, root, cwd: root, session_id: 's1' }), { args: ['--prompt'], extra });
    check(`Cp-exit-${T.slice(-6)}`, r.status === 0, `exit ${r.status} ${r.stderr}`);
    try { return JSON.parse(r.stdout); } catch (_) { return {}; }
  };
  const dirOf = (root) => path.join(root, '.claude/slim/prompt');
  const files = (root) => (existsSync(dirOf(root)) ? readdirSync(dirOf(root)).sort() : []);
  const ISSUES = JSON.stringify({ total: 400, issues: Array.from({ length: 400 }, (_, i) => ({ key: `ACME-${i}`, fields: { summary: `synthetic issue ${i}`, status: { name: i % 3 ? 'Open' : 'Done' } } })) }, null, 2);
  const HEAD = 'Hi — the search below returns the wrong total. Can you see why?\n\n';
  const TAIL = '\n\nWhich field is off? Thanks!';

  const T = newT();
  const p1 = prompt(T, HEAD + ISSUES + TAIL);
  eq('Cp1-rewritten', [p1.decision, p1.spans && p1.spans.map((x) => [x.kind, x.engine, x.form])], ['rewritten', [['json', 'json', 'inline']]]);
  check('Cp1-prose-byte-equal', typeof p1.text === 'string' && p1.text.startsWith(HEAD) && p1.text.endsWith(TAIL), String(p1.text).slice(0, 120));
  const h1 = /<<full=(\S+) original_result>>/.exec(p1.text || '');
  check('Cp1-spill-durable', !!h1 && path.dirname(h1[1]) === dirOf(T) && readFileSync(h1[1], 'utf8') === ISSUES && (statSync(h1[1]).mode & 0o777) === 0o600, h1 && h1[1]);
  check('Cp1-stats', /\n\nslim: compressed [\d,]+ B → [\d,]+ B \(−\d+\.\d%\)\n\n<<full=/.test(p1.text || ''), String(p1.text).slice(-400));
  check('Cp1-bound', jsonBlobs(p1.text || '', 8192).blobs.length === 0 && p1.bytesOut < p1.bytesIn / 2, `${p1.bytesOut} of ${p1.bytesIn}`);
  const line = logLines(`${T}/spill`).filter((l) => l.channel === 'prompt');
  eq('Cp1-report', line.map((l) => [l.src, l.channel, l.entry, l.tool, l.decision, l.engine, l.spans, l.spill]), [['slim', 'prompt', 'mod', 'prompt', 'compressed', 'json', 1, h1 && h1[1]]]);
  const p1b = prompt(T, HEAD + ISSUES + TAIL);
  eq('Cp1-same-paste-same-spill', [p1b.text === p1.text, files(T).filter((f) => /^slim-prompt-[0-9a-f]{16}\.json$/.test(f)).length], [true, 1]);
  eq('Cp1-created', [(p1.created || []).map((f) => path.basename(f).replace(/[0-9a-f]{16}/, 'H')), p1.created && p1.created[0] === (h1 && h1[1]), p1b.created],
    [['slim-prompt-H.json', 'slim-prompt-rows-H.json'], true, []]);
  eq('Cp1-no-journal-left', files(T).filter((f) => f.startsWith('.pending-')), []);
  // slim's own folder ignores itself, so `git add -A` never stages a paste; an existing .gitignore is kept.
  const ign = path.join(T, '.claude/slim/.gitignore');
  spawnSync('git', ['init', '-q', T], { encoding: 'utf8' });
  const ci = spawnSync('git', ['-C', T, 'check-ignore', '-q', h1 ? h1[1] : ''], { encoding: 'utf8' });
  eq('Cp1-gitignored', [existsSync(ign) && readFileSync(ign, 'utf8'), ci.status], ['*\n', 0]);
  writeFileSync(ign, '# mine\n');
  prompt(T, HEAD + ISSUES + TAIL);
  eq('Cp1-gitignore-kept', readFileSync(ign, 'utf8'), '# mine\n');

  // A JSON object the engine cannot bring under 8 KB: its head (cut, not parseable) and the handle.
  const WIDE = JSON.stringify(Object.fromEntries(Array.from({ length: 700 }, (_, i) => [`field_${i}_${(i * 7919).toString(36)}`, (i * 104729).toString(16).padStart(24, 'f')])), null, 1);
  const T2 = newT();
  const p2 = prompt(T2, `${HEAD}${WIDE}${TAIL}`);
  eq('Cp2-head', [p2.decision, p2.spans && p2.spans[0].form, p2.spans && p2.spans[0].engine], ['rewritten', 'head', 'stub']);
  check('Cp2-head-text', /\[slim: the rest of this pasted json is in the file below — [\d,]+ B in all; Read it windowed \(offset\/limit\) or call mcp__slim__view\(\{ path, jq \}\)\]\n\nslim: stub /.test(p2.text || ''), String(p2.text).slice(0, 300));
  check('Cp2-bound', jsonBlobs(p2.text || '', 8192).blobs.length === 0 && p2.text.startsWith(HEAD) && p2.text.endsWith(TAIL), 'a parseable span survived');
  eq('Cp2-report-stubbed', logLines(`${T2}/spill`).filter((l) => l.channel === 'prompt').map((l) => l.decision), ['stubbed']);

  // A log and a page between prose, each in place; the order of the spans holds.
  const LOGTXT = Array.from({ length: 500 }, (_, i) => `2026-10-08T10:${String(i % 60).padStart(2, '0')}:${String(i % 59).padStart(2, '0')}Z ${i % 9 ? 'INFO' : 'ERROR'} worker-${i % 4} job ${i % 17} ${i % 9 ? 'done' : 'failed: timeout'}`).join('\n');
  const T3 = newT();
  const p3 = prompt(T3, `Log:\n${LOGTXT}\n\nPage:\n${PAGE}\nWhat broke?`);
  eq('Cp3-log-and-html', [p3.decision, p3.spans && p3.spans.map((x) => [x.kind, x.form])], ['rewritten', [['log', 'inline'], ['html', 'inline']]]);
  check('Cp3-prose', p3.text.startsWith('Log:\n') && p3.text.includes('original_result>>\n\nPage:\n') && /original_result>>\n+What broke\?$/.test(p3.text), p3.text.slice(-300));
  eq('Cp3-spills', files(T3).filter((f) => /^slim-prompt-[0-9a-f]{16}\.txt$/.test(f)).length, 2);

  // A log, then a question typed indented on the next line: the question stays outside the span.
  const ASK = '    why does worker-3 keep timing out here? please check';
  const T8 = newT();
  const p8 = prompt(T8, `${LOGTXT}\n${ASK}`);
  check('Cp8-indented-question-kept', p8.decision === 'rewritten' && p8.text.endsWith(`original_result>>\n${ASK}`) && p8.spans.length === 1 && p8.spans[0].kind === 'log', String(p8.text).slice(-300));

  // A run killed at its timeout leaves a journal; once it is stale the next run removes what it lists,
  // except a file a later prompt reused (re-dated) and anything outside the prompt dir.
  const T9 = newT();
  prompt(T9, HEAD + ISSUES + TAIL);
  const d9 = dirOf(T9);
  const orphan = path.join(d9, 'slim-prompt-aaaaaaaaaaaaaaaa.json');
  const reused = path.join(d9, 'slim-prompt-bbbbbbbbbbbbbbbb.json');
  const fresh = path.join(d9, 'slim-prompt-cccccccccccccccc.txt');
  const outside = path.join(T9, 'slim-prompt-dddddddddddddddd.json');
  for (const f of [orphan, reused, fresh, outside]) writeFileSync(f, 'synthetic');
  writeFileSync(path.join(d9, '.pending-1-stale'), `${orphan}\n${reused}\n${outside}\n`);
  writeFileSync(path.join(d9, '.pending-2-fresh'), `${fresh}\n`);
  const hourAgo = new Date(Date.now() - 3600 * 1000);
  const twoHoursAgo = new Date(Date.now() - 2 * 3600 * 1000);
  utimesSync(orphan, twoHoursAgo, twoHoursAgo);
  utimesSync(path.join(d9, '.pending-1-stale'), hourAgo, hourAgo);
  prompt(T9, `${HEAD}${WIDE}${TAIL}`);
  eq('Cp9-stale-journal-swept', [existsSync(orphan), existsSync(reused), existsSync(fresh), existsSync(outside), files(T9).filter((f) => f.startsWith('.pending-'))],
    [false, true, true, true, ['.pending-2-fresh']]);

  // --prompt-drop: a rewrite the session never took; only that root's prompt spills go.
  const T10 = newT();
  const p10 = prompt(T10, HEAD + ISSUES + TAIL);
  const keep10 = path.join(T10, 'slim-prompt-eeeeeeeeeeeeeeee.json');
  writeFileSync(keep10, 'synthetic');
  const dr = spawn(T10, JSON.stringify({ v: 1, root: T10, files: [...(p10.created || []), keep10, '../x'] }), { args: ['--prompt-drop'] });
  check('Cp10-drop', dr.status === 0 && dr.stdout === '' && (p10.created || []).length === 2 && !(p10.created || []).some((f) => existsSync(f)) && existsSync(keep10),
    `exit ${dr.status} ${JSON.stringify(p10.created)}`);

  // Worktree: the spill lands in the main checkout, which outlives the linked tree.
  const T4 = newT();
  const main = path.join(T4, 'main');
  const wt = path.join(T4, 'wt');
  mkdirSync(path.join(main, '.git/worktrees/x'), { recursive: true });
  mkdirSync(wt, { recursive: true });
  writeFileSync(path.join(wt, '.git'), `gitdir: ${path.join(main, '.git/worktrees/x')}\n`);
  const p4 = prompt(T4, HEAD + ISSUES + TAIL, wt);
  check('Cp4-worktree', p4.decision === 'rewritten' && files(main).length > 0 && !existsSync(dirOf(wt)), JSON.stringify(files(main)));

  // Left as typed: a small prompt, prose only, an already-slim span, a linked folder in the dir path.
  const T5 = newT();
  eq('Cp5-small', [prompt(T5, 'short').reason, existsSync(dirOf(T5))], ['size-gate', false]);
  eq('Cp5-prose', prompt(T5, 'plain words and nothing else. '.repeat(600)).reason, 'no-span');
  const slimmed = `${LOGTXT}\n\nslim: compressed 40,000 B → 900 B (−97.8%)\n\n<<full=/x/.claude/slim/prompt/slim-prompt-0123456789abcdef.txt original_result>>\nok?`;
  eq('Cp5-already-slim', [prompt(T5, slimmed).reason, existsSync(dirOf(T5))], ['no-span', false]);
  const T6 = newT();
  mkdirSync(path.join(T6, '.claude'), { recursive: true });
  mkdirSync(path.join(T6, 'elsewhere'), { recursive: true });
  symlinkSync(path.join(T6, 'elsewhere'), path.join(T6, '.claude/slim'));
  eq('Cp6-link-refused', [prompt(T6, HEAD + ISSUES + TAIL).reason, readdirSync(path.join(T6, 'elsewhere')).length], ['spill-dir-refused', 0]);

  // The spill root's sweep never reaches the prompt dir.
  const old48 = new Date(Date.now() - 48 * 3600 * 1000);
  utimesSync(h1[1], old48, old48);
  call('Cp7-sweep', T, envelope(T, F1), { SLIM_DIR: dirOf(T), SLIM_TTL: '1' });
  check('Cp7-prompt-spill-kept', existsSync(h1[1]), h1[1]);

  // Cx — --access: one line per spill file that exists, levels 1 and 2 only; --report pairs it.
  const T7 = newT();
  const spillDir = path.join(T7, 'spill');
  mkdirSync(spillDir, { recursive: true });
  const sp = path.join(spillDir, 'slim-mcp-0123456789abcdef.json');
  writeFileSync(sp, F1);
  const access = (payload, extra) => spawn(T7, JSON.stringify({ v: 1, cwd: T7, ...payload }), { args: ['--access'], extra });
  const ax = access({ tool: 'Bash', via: 'jq', spills: [sp, sp, path.join(spillDir, 'slim-mcp-ffffffffffffffff.json')] });
  check('Cx1-exit', ax.status === 0 && ax.stdout === '', `exit ${ax.status}`);
  access({ tool: 'Read', via: 'Read', spills: [sp] }, { SLIM_DEBUG: '1' });
  access({ tool: 'Grep', via: 'Grep', spills: [sp] }, { SLIM_DEBUG: undefined });
  access({ tool: 'Edit', via: 'x', spills: [sp] });
  eq('Cx1-lines', logLines(spillDir).map((l) => [l.src, l.channel, l.entry, l.tool, l.via, l.spill, l.lvl]),
    [['slim', 'bash', 'access', 'Bash', 'jq', sp, 2], ['slim', 'read', 'access', 'Read', 'Read', sp, 1]]);
  const rlog = path.join(T7, 'pair.log');
  const ts = (s) => `2026-10-08T10:00:0${s}.000Z`;
  writeFileSync(rlog, [
    { ts: ts(0), lvl: 1, src: 'slim', channel: 'mcp', entry: 'hook', tool: 'mcp__x__y', decision: 'passthrough', reason: 'platform-overflow', bytes_in: 300, bytes_out: 300, spill: sp },
    { ts: ts(1), lvl: 1, src: 'slim', channel: 'bash', entry: 'access', tool: 'Bash', via: 'jq', spill: sp },
  ].map((l) => JSON.stringify(l)).join('\n') + '\n');
  const rp = spawn(T7, '', { args: ['--report', rlog] });
  check('Cx2-report-pairs', /missed whales \(platform-overflow never read by any tool\): 0 of 1/.test(rp.stdout) && /spill reads \(access hook\): 1 {2}\(via: jq 1\)/.test(rp.stdout), rp.stdout);

  // A read the guard denied: marked, counted on its own, never a recovery.
  const T8x = newT();
  const spill8 = path.join(T8x, 'spill');
  mkdirSync(spill8, { recursive: true });
  const sp8 = path.join(spill8, 'slim-mcp-0123456789abcdef.json');
  writeFileSync(sp8, F1);
  spawn(T8x, JSON.stringify({ v: 1, cwd: T8x, tool: 'Read', via: 'Read', spills: [sp8], denied: true }), { args: ['--access'] });
  eq('Cx3-denied-line', logLines(spill8).map((l) => [l.entry, l.tool, l.denied]), [['access', 'Read', true]]);
  writeFileSync(rlog, [
    { ts: ts(0), lvl: 1, src: 'slim', channel: 'mcp', entry: 'hook', tool: 'mcp__x__y', decision: 'passthrough', reason: 'platform-overflow', bytes_in: 300, bytes_out: 300, spill: sp },
    { ts: ts(1), lvl: 1, src: 'slim', channel: 'read', entry: 'access', tool: 'Read', via: 'Read', spill: sp, denied: true },
  ].map((l) => JSON.stringify(l)).join('\n') + '\n');
  const rd = spawn(T7, '', { args: ['--report', rlog] });
  check('Cx3-denied-not-a-recovery', /missed whales \(platform-overflow never read by any tool\): 1 of 1/.test(rd.stdout)
    && /spill reads \(access hook\): 0 {2}\(via: none\) · denied by the spill-read guard: 1/.test(rd.stdout), rd.stdout);

}

// --report groups the channels written above.
{
  const T = newT();
  call('Rp-mcp', T, envelope(T, F1));
  call('Rp-bash', T, chEnv(T, 'bash', 'Bash', { command: 'curl -s https://x.example/a' }, BASH(F1)));
  call('Rp-web', T, chEnv(T, 'webfetch', 'WebFetch', { url: 'https://shop.example/p' }, { bytes: 1, code: 200, codeText: 'OK', result: PAGE, durationMs: 1, url: 'https://shop.example/p' }));
  const r = spawn(T, '', { args: ['--report'] });
  check('Rp-by-channel', /^ {2}by channel: bash \d+ → \d+ B \([\d.]+% saved\) · mcp \d+ → \d+ B \([\d.]+% saved\) · webfetch \d+ → \d+ B \([\d.]+% saved\)$/m.test(r.stdout), r.stdout);
  check('Rp-by-src', /^ {2}by src: slim \d+ → \d+ B/m.test(r.stdout), r.stdout);
}
// A summary of a persisted Bash output outgrows the host's preview: worded as a grown view, never as a negative saving.
{
  const T = newT();
  const log = path.join(T, 'r.log');
  const line = (o) => JSON.stringify({ ts: '2026-10-07T10:00:00.000Z', lvl: 2, src: 'slim', entry: 'hook', ...o });
  writeFileSync(log, `${[
    line({ channel: 'bash', decision: 'compressed', bytes_in: 300000, bytes_seen: 2300, bytes_out: 7000 }),
    line({ channel: 'bash', decision: 'compressed', bytes_in: 260779, bytes_seen: 2346, bytes_out: 7935 }),
    line({ channel: 'mcp', decision: 'compressed', bytes_in: 10000, bytes_out: 2500 }),
    line({ channel: 'read', decision: 'compressed', bytes_in: 90000, bytes_seen: 90000, bytes_out: 30000 }),
    line({ src: 'other', channel: 'mcp', decision: 'passthrough', reason: 'size-gate', bytes_in: 800, bytes_out: 800 }),
  ].join('\n')}\n`);
  const r = spawn(T, '', { args: ['--report', log] });
  const byChannel = (/^ {2}by channel: (.*)$/m.exec(r.stdout) || [])[1];
  eq('Rg-by-channel', byChannel, 'bash: 2 results, 560,779 B of output summarised into 14,935 B (host preview would have shown 4,646 B; the view grew ×3.2)'
    + ' · mcp 10800 → 3300 B (69.4% saved) · read 90000 → 30000 B (66.7% saved)');
  const bySrc = (/^ {2}by src: (.*)$/m.exec(r.stdout) || [])[1];
  eq('Rg-by-src', bySrc, 'other 800 → 800 B (0.0% saved) · slim 104646 → 47435 B (54.7% saved)');
  check('Rg-no-negative', !/-\d[\d.]*% saved/.test(r.stdout), r.stdout);
  writeFileSync(log, `${line({ channel: 'bash', decision: 'compressed', bytes_in: 300000, bytes_seen: 2300, bytes_out: 7000 })}\n`);
  const one = spawn(T, '', { args: ['--report', log] });
  check('Rg-one-result', /^ {2}by src: slim: 1 result, 300,000 B of output summarised into 7,000 B \(host preview would have shown 2,300 B; the view grew ×3\.0\)$/m.test(one.stdout), one.stdout);
  // Under ×1.1 the growth is given in bytes; a passthrough is counted apart, never as summarised output.
  writeFileSync(log, `${[
    line({ channel: 'bash', decision: 'compressed', bytes_in: 300000, bytes_seen: 2048, bytes_out: 2100 }),
    line({ channel: 'bash', decision: 'passthrough', reason: 'size-gate', bytes_in: 500, bytes_out: 500 }),
  ].join('\n')}\n`);
  const small = spawn(T, '', { args: ['--report', log] });
  eq('Rg-small-growth', (/^ {2}by channel: (.*)$/m.exec(small.stdout) || [])[1],
    'bash: 1 result, 300,000 B of output summarised into 2,100 B (host preview would have shown 2,048 B; the view grew by 52 B) + 1 passed through (500 B)');
  // --by-tool: per tool, passthrough and stubbed bytes by reason (with the format), the biggest first.
  writeFileSync(log, `${[
    line({ channel: 'mcp', tool: 'mcp__p__browser_snapshot', decision: 'passthrough', reason: 'non-json', format: 'text', bytes_in: 20000, bytes_out: 20000 }),
    line({ channel: 'mcp', tool: 'mcp__p__browser_snapshot', decision: 'stubbed', reason: 'non-json', bytes_in: 40000, bytes_out: 1100 }),
    line({ channel: 'mcp', tool: 'mcp__p__browser_snapshot', decision: 'passthrough', reason: 'size-gate', bytes_in: 3000, bytes_out: 3000 }),
    line({ channel: 'bash', tool: 'Bash', decision: 'compressed', bytes_in: 50000, bytes_out: 9000 }),
    line({ channel: 'bash', tool: 'Bash', decision: 'stubbed', reason: 'egress-cap', bytes_in: 70000, bytes_seen: 2300, bytes_out: 1000 }),
  ].join('\n')}\n`);
  const plain = spawn(T, '', { args: ['--report', log] });
  check('Rg-by-tool-off', !plain.stdout.includes('by tool'), plain.stdout);
  const bt = spawn(T, '', { args: ['--report', log, '--by-tool'] });
  eq('Rg-by-tool', bt.stdout.slice(bt.stdout.indexOf('  by tool')).trimEnd().split('\n'), [
    '  by tool (passthrough and stubbed bytes by reason):',
    '    mcp__p__browser_snapshot [mcp] — 3 calls',
    '      passthrough 23,000 B: non-json/text 1 × 20,000 B · size-gate 1 × 3,000 B',
    '      stubbed 40,000 B → 1,100 B: non-json 1 × 40,000 B',
    '    Bash [bash] — 2 calls',
    '      stubbed 2,300 B → 1,000 B: egress-cap 1 × 2,300 B',
    '      compressed 50,000 B → 9,000 B',
  ]);
}

// Cm — the media backend (engines/media-backend.cjs, through delivery/media.cjs) with fake ffprobe /
// ffmpeg / sips: each row's PATH is one fake bin dir only, so a real ffmpeg or macOS sips never runs.
// The fakes use shell builtins only.
{
  const require = createRequire(import.meta.url);
  const dm = require(path.join(SCRIPTS, 'delivery/media.cjs'));
  const T = newT();
  const bin = (dir, files) => {
    mkdirSync(dir, { recursive: true });
    for (const [n, body] of Object.entries(files)) writeFileSync(path.join(dir, n), `#!/bin/sh\n${body}`, { mode: 0o755 });
    return dir;
  };
  const FFPROBE = `for a; do f=$a; done
printf '%s\\n' "$*" > "$FAKE_LOG.probe"
case "$f" in
  *broken*) exit 1 ;;
  *hang*) while :; do :; done ;;
  *portrait*.mp4) printf '{"frames":[{"side_data_list":[{"rotation":-90},{}]}],"streams":[{"width":1920,"height":1080,"duration":"7.0"}],"format":{"duration":"7.000000"}}\\n' ;;
  *turned*.mp4) printf '{"streams":[{"width":1920,"height":1080,"side_data_list":[{"rotation":90}]}],"format":{"duration":"7.000000"}}\\n' ;;
  *.mp4) printf '{"streams":[{"width":1920,"height":1080,"duration":"7.0"}],"format":{"duration":"7.000000"}}\\n' ;;
  *portrait*) printf '{"frames":[{"side_data_list":[{"rotation":-90}]}],"streams":[{"width":4000,"height":3000}],"format":{}}\\n' ;;
  *tilt*) printf '{"frames":[{"side_data_list":[{"rotation":180}]}],"streams":[{"width":1000,"height":800}],"format":{}}\\n' ;;
  *reuse*.1568.*) printf '{"streams":[{"width":1568,"height":1176}],"format":{}}\\n' ;;
  *small*) printf '{"streams":[{"width":1000,"height":800}],"format":{}}\\n' ;;
  *) printf '{"streams":[{"width":4000,"height":3000}],"format":{}}\\n' ;;
esac
`;
  const FFMPEG = `n=1; prev=; for a; do [ "$prev" = "-frames:v" ] && n=$a; prev=$a; out=$a; done
printf '%s\\n' "$*" >> "$FAKE_LOG"
[ -n "$FAKE_FAIL" ] && { printf 'fake failure\\n' >&2; exit 1; }
case "$out" in
  *%03d*) i=1; while [ $i -le $n ]; do printf 'FRAME' > "$(printf "$out" $i)"; [ -n "$FAKE_HANG" ] && while :; do :; done; i=$((i+1)); done ;;
  *) case "$FAKE_BIG:$*" in :*|*"$FAKE_FIT"*) printf 'IMG' > "$out" ;; *) printf "%0\${FAKE_BIG}d" 0 > "$out" ;; esac ;;
esac
`;
  const SIPS = `for a; do last=$a; done
[ "$1" = "-g" ] && { printf '%s\\n  pixelWidth: 3000\\n  pixelHeight: 2000\\n' "$last"; exit 0; }
printf '%s\\n' "$*" >> "$FAKE_LOG"
printf 'SIPSIMG' > "$last"
`;
  const FF = bin(path.join(T, 'ff'), { ffprobe: FFPROBE, ffmpeg: FFMPEG });
  const SB = bin(path.join(T, 'sb'), { sips: SIPS });
  const LOGF = path.join(T, 'argv.log');
  const argv = () => (existsSync(LOGF) ? readFileSync(LOGF, 'utf8') : '');
  const at = (rel) => path.join(T, rel);
  const media = (name, bytes) => { const p = at(name); writeFileSync(p, bytes); return p; };
  const PNG_IN = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(4992, 1)]);
  const JPG_IN = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe1]), Buffer.alloc(996, 3)]);
  const WEBP_IN = Buffer.concat([Buffer.from('RIFF', 'latin1'), Buffer.alloc(4, 1), Buffer.from('WEBPVP8 ', 'latin1'), Buffer.alloc(988, 4)]);
  const MP4_IN = Buffer.concat([Buffer.from([0, 0, 0, 0x20]), Buffer.from('ftypisom', 'latin1'), Buffer.alloc(19988, 2)]);
  const run = (file, PATH, out, extra = {}) => {
    rmSync(LOGF, { force: true });
    return dm.normalize(file, { allowedOut: out && at(out), env: { PATH, FAKE_LOG: LOGF, ...extra.env }, ...extra.opts });
  };
  const ls = (rel) => readdirSync(at(rel)).sort();

  const png = media('photo.png', PNG_IN);
  const r1 = run(png, FF, 'photo.1568.jpg');
  eq('Cm-image-ffmpeg', [r1.decision, r1.figure, r1.frames, r1.backend, r1.outputs.map((o) => path.basename(o.path)), readFileSync(at('photo.1568.jpg'), 'utf8')],
    ['compressed', 'view photo.png: 5 KB → 3 B (-100%) · 1568 px · jpeg · ffmpeg', 1, 'ffmpeg', ['photo.1568.jpg'], 'IMG']);
  check('Cm-image-ffmpeg-argv', /-map_metadata -1 -vf split\[a\]\[b\];\[a\]drawbox=c=white@1:t=fill\[w\];\[w\]\[b\]overlay,scale=1568:1568:force_original_aspect_ratio=decrease -frames:v 1 -q:v 4 .*photo\.1568\.jpg$/m.test(argv()) && argv().split('\n').length === 2 && r1.text.startsWith('image png 4000×3000 → 1568×1176 jpeg q60, metadata stripped (ffmpeg)\n'), argv() + r1.text);
  check('Cm-probe-argv', readFileSync(`${LOGF}.probe`, 'utf8').startsWith('-v error -select_streams v:0 -read_intervals %+#1 -show_entries stream=width,height,duration:stream_side_data=rotation:frame_side_data=rotation:format=duration -of json '),
    readFileSync(`${LOGF}.probe`, 'utf8'));

  const mp4 = media('clip.mp4', MP4_IN);
  mkdirSync(at('clip.frames'));
  writeFileSync(at('clip.frames/.slim-frames'), '');
  writeFileSync(at('clip.frames/009.jpg'), 'STALE');
  writeFileSync(at('clip.frames/keep.txt'), 'NOT OURS');
  const r2 = run(mp4, FF, 'clip.frames/001.jpg');
  eq('Cm-video-frames', [r2.decision, r2.figure, ls('clip.frames'), r2.outputs.map((o) => o.t)],
    ['compressed', 'media: 20000 B → 20 B (-100%) frames=4', ['.slim-frames', '001.jpg', '002.jpg', '003.jpg', '004.jpg', 'keep.txt'], [0, 2, 4, 6]]);
  check('Cm-video-argv', /-vf fps=1\/2,scale=1568:1568:force_original_aspect_ratio=decrease -frames:v 4 -q:v 4 .*clip\.frames\/%03d\.jpg$/m.test(argv()) && r2.text.includes(`${at('clip.frames/004.jpg')}  t=6s`), argv() + r2.text);
  const r2s = run(mp4, FF, 'clip.frames/001.jpg', { opts: { scene: true } });
  check('Cm-video-scene', r2s.frames === 24 && /-vf select='eq\(n,0\)\+gt\(scene,0\.3\)',scale=1568:1568:force_original_aspect_ratio=decrease -fps_mode vfr -frames:v 24/.test(argv()) && !r2s.text.includes('t='), argv());
  const r2n = run(media('fresh.mp4', MP4_IN), FF, 'fresh.frames/001.jpg');
  eq('Cm-video-fresh-dir-marked', [r2n.frames, ls('fresh.frames')], [4, ['.slim-frames', '001.jpg', '002.jpg', '003.jpg', '004.jpg']]);

  mkdirSync(at('user.frames'));
  writeFileSync(at('user.frames/001.jpg'), 'MINE');
  const r2u = run(media('user.mp4', MP4_IN), FF, 'user.frames/001.jpg');
  eq('Cm-video-foreign-dir', [r2u.decision, r2u.reason, r2u.figure, ls('user.frames'), readFileSync(at('user.frames/001.jpg'), 'utf8'), argv()],
    ['refused', 'out-taken', `media: ${at('user.frames')} holds files slim did not write`, ['001.jpg'], 'MINE', '']);
  mkdirSync(at('elsewhere'));
  writeFileSync(at('elsewhere/001.jpg'), 'MINE');
  writeFileSync(at('elsewhere/.slim-frames'), '');
  symlinkSync(at('elsewhere'), at('linked.frames'));
  const r2l = run(media('linked.mp4', MP4_IN), FF, 'linked.frames/001.jpg');
  eq('Cm-video-linked-dir', [r2l.reason, ls('elsewhere'), readFileSync(at('elsewhere/001.jpg'), 'utf8'), argv()], ['out-taken', ['.slim-frames', '001.jpg'], 'MINE', '']);
  mkdirSync(at('empty.frames'));
  eq('Cm-video-empty-dir', [run(media('empty.mp4', MP4_IN), FF, 'empty.frames/001.jpg').frames, ls('empty.frames').length], [4, 5]);

  const r2p = run(media('portrait.mp4', MP4_IN), FF, 'portrait.frames/001.jpg');
  check('Cm-video-rotated-frame-side-data', r2p.text.startsWith('video mp4 7s 1080×1920 → frames every 2s at 882×1568 (ffmpeg)\n') && argv().includes('scale=1568:1568:force_original_aspect_ratio=decrease') && !argv().includes('1568:882'), argv() + r2p.text);
  const r2t = run(media('turned.mp4', MP4_IN), FF, 'turned.frames/001.jpg');
  check('Cm-video-rotated-stream-side-data', r2t.text.startsWith('video mp4 7s 1080×1920 → frames every 2s at 882×1568 (ffmpeg)\n'), r2t.text);
  const r1p = run(media('portrait.jpg', JPG_IN), FF, 'portrait.1568.jpg');
  check('Cm-image-exif-rotated', r1p.text.startsWith('image jpeg 3000×4000 → 1176×1568 jpeg q60, metadata stripped (ffmpeg)\n') && /-vf \S*overlay,scale=1568:1568:force_original_aspect_ratio=decrease -frames:v 1 -q:v 4 /.test(argv()), argv() + r1p.text);

  const r3 = run(media('fail.mp4', MP4_IN), FF, 'fail.frames/001.jpg', { env: { FAKE_FAIL: '1' } });
  eq('Cm-backend-failed', [r3.decision, r3.reason, r3.figure, existsSync(at('fail.frames'))],
    ['refused', 'backend-failed', 'media: ffmpeg failed on fail.mp4: fake failure', false]);
  const r3b = run(media('broken.png', PNG_IN), FF, 'broken.1568.jpg');
  eq('Cm-probe-failed', [r3b.reason, existsSync(at('broken.1568.jpg')), argv()], ['no-probe', false, '']);

  let t0 = Date.now();
  const r3h = run(media('hang.mp4', MP4_IN), FF, 'hang.frames/001.jpg', { opts: { timeoutMs: 400 } });
  const probeMs = Date.now() - t0;
  eq('Cm-deadline-bounds-probe', [r3h.reason, probeMs < 5000, existsSync(at('hang.frames')), argv()], ['no-probe', true, false, '']);
  t0 = Date.now();
  const r3r = run(media('slow.mp4', MP4_IN), FF, 'slow.frames/001.jpg', { env: { FAKE_HANG: '1' }, opts: { timeoutMs: 600 } });
  const runMs = Date.now() - t0;
  eq('Cm-deadline-bounds-run', [r3r.decision, r3r.reason, runMs < 5000, existsSync(at('slow.frames'))], ['refused', 'backend-failed', true, false]);

  const r4 = run(media('shot.png', PNG_IN), SB, 'shot.1568.jpg');
  eq('Cm-sips-image', [r4.decision, r4.backend, readFileSync(at('shot.1568.jpg'), 'utf8'), argv().trim()],
    ['compressed', 'sips', 'SIPSIMG', `-s format jpeg -s formatOptions 60 -Z 1568 ${at('shot.png')} --out ${at('shot.1568.jpg')}`]);
  check('Cm-sips-metadata-honest', r4.text.includes('metadata kept (sips cannot strip it) (sips)'), r4.text);
  const r5 = run(media('sipsclip.mp4', MP4_IN), SB, 'sipsclip.frames/001.jpg');
  eq('Cm-sips-video', [r5.decision, r5.reason, r5.figure, existsSync(at('sipsclip.frames'))], ['refused', 'no-backend', 'media: no backend (install ffmpeg)', false]);
  const webp = media('anim.webp', WEBP_IN);
  eq('Cm-no-backend', [run(webp, '', 'anim.1568.jpg').figure, run(webp, at('nowhere'), 'anim.1568.jpg').reason, run(media('anim.gif', Buffer.concat([Buffer.from('GIF89a', 'latin1'), Buffer.alloc(200, 1)])), '', 'anim.1568.jpg').reason,
    run(png, FF, 'photo.1568.jpg', { env: { SLIM_MEDIA_BACKEND: 'magick' } }).reason, run(media('jsclip.mp4', MP4_IN), '', 'jsclip.frames/001.jpg').reason],
  ['media: no backend (install ffmpeg)', 'no-backend', 'no-backend', 'no-backend', 'no-backend']);

  const r7 = run(media('web.jpg', WEBP_IN), FF, 'web.1568.jpg');
  eq('Cm-name-from-ext-webp-as-jpg', [r7.decision, r7.format, r7.outputs.map((o) => path.basename(o.path)), existsSync(at('web.1568.png'))], ['compressed', 'webp', ['web.1568.jpg'], false]);
  const r7b = run(media('pic.jpg', WEBP_IN), FF, 'pic.1568.png');
  eq('Cm-name-mismatch-denied', [r7b.reason, r7b.figure, existsSync(at('pic.1568.png')), existsSync(at('pic.1568.jpg')), argv()],
    ['write-denied', `media: writing ${at('pic.1568.jpg')} is not permitted`, false, false, '']);
  const r7c = run(media('screenshot', PNG_IN), FF, 'screenshot.1568.jpg');
  eq('Cm-name-no-ext', [r7c.decision, r7c.outputs.map((o) => path.basename(o.path))], ['compressed', ['screenshot.1568.jpg']]);
  const r7d = run(media('clip.png', MP4_IN), FF, 'clip.1568.jpg');
  eq('Cm-name-kind-mismatch', [r7d.kind, r7d.reason, existsSync(at('clip.1568.jpg')), argv()], ['video', 'write-denied', false, '']);
  const r8 = run(media('small.png', PNG_IN), FF, 'small.1568.jpg');
  eq('Cm-image-fits-is-itself', [r8.decision, r8.figure, r8.text, r8.outputs, r8.bytesOut, existsSync(at('small.1568.jpg')), argv()],
    ['passthrough', 'view small.png: 5 KB · 1000 px — fits, no copy', `image png 1000×800, not re-encoded (ffmpeg)\nRead ${at('small.png')}`, [{ path: at('small.png'), bytes: 5000 }], 5000, false, '']);
  const r8c = run(media('small.1568.jpg', JPG_IN), FF, 'small.1568.jpg');
  eq('Cm-image-copy-is-itself', [r8c.decision, r8c.text.split('\n').pop(), r8c.outputs.map((o) => o.path), existsSync(at('small.1568.1568.jpg')), argv()],
    ['passthrough', `Read ${at('small.1568.jpg')}`, [at('small.1568.jpg')], false, '']);
  const r8u = run(media('big.1568.jpg', PNG_IN), FF, 'big.1568.jpg');
  eq('Cm-image-copy-unfit', [r8u.decision, r8u.reason, r8u.figure, readFileSync(at('big.1568.jpg')).equals(PNG_IN), argv()],
    ['refused', 'copy-unfit', "media: big.1568.jpg is named like slim's copy but needs one — rename it; not overwritten", true, '']);
  const r8w = run(media('smallweb.jpg', WEBP_IN), FF, 'smallweb.1568.jpg');
  eq('Cm-image-fits-wrong-ext', [r8w.decision, r8w.text, readFileSync(at('smallweb.1568.jpg'), 'utf8')],
    ['compressed', `image webp 1000×800 → 1000×800 (no resize) jpeg q60, metadata stripped (ffmpeg)\nRead ${at('smallweb.1568.jpg')} once to see it`, 'IMG']);
  const r8t = run(media('tilt.jpg', JPG_IN), FF, 'tilt.1568.jpg');
  eq('Cm-image-fits-turned', [r8t.decision, r8t.outputs.map((o) => path.basename(o.path))], ['compressed', ['tilt.1568.jpg']]);
  const big = { env: { FAKE_BIG: '200000', FAKE_FIT: 'scale=1024:' } };
  const r9 = run(media('steps.png', PNG_IN), FF, 'steps.1568.jpg', big);
  eq('Cm-image-step-down', [r9.decision, r9.figure, r9.outputs.map((o) => [path.basename(o.path), o.bytes]), argv().trim().split('\n').map((l) => /scale=(\d+):/.exec(l)[1]), r9.text.split('\n')[0]],
    ['compressed', 'view steps.png: 5 KB → 3 B (-100%) · 1024 px · jpeg · ffmpeg', [['steps.1568.jpg', 3]], ['1568', '1280', '1024'], 'image png 4000×3000 → 1024×768 jpeg q60, metadata stripped (ffmpeg)']);
  const r9k = run(media('stuck.png', PNG_IN), FF, 'stuck.1568.jpg', { env: { FAKE_BIG: '200000', FAKE_FIT: 'never' } });
  eq('Cm-image-step-down-kept-over-cap', [r9k.decision, r9k.figure, r9k.outputs.map((o) => [path.basename(o.path), o.bytes]), argv().trim().split('\n').length],
    ['compressed', 'view stuck.png: 5 KB → 195 KB (+3900%) · 640 px · jpeg · ffmpeg', [['stuck.1568.jpg', 200000]], 5]);
  const r9f = run(media('smallfat.png', Buffer.concat([PNG_IN, Buffer.alloc(200000, 7)])), FF, 'smallfat.1568.jpg');
  eq('Cm-image-fits-over-cap-copied', [r9f.decision, r9f.figure, r9f.outputs.map((o) => path.basename(o.path)), argv().includes('scale='), argv().includes('-q:v 4')],
    ['compressed', 'view smallfat.png: 200 KB → 3 B (-100%) · 1000 px · jpeg · ffmpeg', ['smallfat.1568.jpg'], false, true]);
  check('Cm-image-on-white', / -vf split\[a\]\[b\];\[a\]drawbox=c=white@1:t=fill\[w\];\[w\]\[b\]overlay -frames:v 1 /.test(argv()), argv());
  check('Cm-image-read-once-line', r1.text.endsWith(`\nRead ${at('photo.1568.jpg')} once to see it`) && r1.text.split('\n').length === 2, r1.text);
  rmSync(at('photo.1568.jpg'));
  const r7e = run(png, FF, 'photo.1568.jpg', { opts: { longEdge: 800 } });
  eq('Cm-long-edge-mismatch', [r7e.reason, existsSync(at('photo.800.png')), existsSync(at('photo.1568.jpg'))], ['write-denied', false, false]);
  symlinkSync(at('elsewhere/001.jpg'), at('linked.1568.jpg'));
  const r7f = run(media('linked.png', PNG_IN), FF, 'linked.1568.jpg');
  writeFileSync(at('dir.png'), PNG_IN);
  mkdirSync(at('dir.1568.jpg'));
  eq('Cm-image-out-taken', [r7f.reason, readFileSync(at('elsewhere/001.jpg'), 'utf8'), run(at('dir.png'), FF, 'dir.1568.jpg').reason, argv()], ['out-taken', 'MINE', 'out-taken', '']);

  // reuse: an earlier run's outputs come back `cached` while newer than the input; nothing is ever written.
  const PNG_OUT = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(92, 5)]);
  const JPG_OUT = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(6, 6)]);
  const aged = (rel, from, secs) => { const t = statSync(from).mtimeMs / 1000 + secs; utimesSync(at(rel), t, t); };
  const reuse = (file, out, extra = {}) => run(file, FF, out, { ...extra, opts: { reuse: true, ...extra.opts } });
  const rin = media('reuse.png', PNG_IN);
  writeFileSync(at('reuse.1568.jpg'), PNG_OUT);
  aged('reuse.1568.jpg', rin, 60);
  const ru1 = reuse(rin, 'reuse.1568.jpg');
  eq('Cm-reuse-image', [ru1.decision, ru1.figure, ru1.text, ru1.outputs, readFileSync(at('reuse.1568.jpg')).equals(PNG_OUT), argv()],
    ['cached', 'view reuse.png: 5 KB → 100 B (-98%) · 1568 px · jpeg',
      `image png 4000×3000 → the copy an earlier view made, newer than the input\nRead ${at('reuse.1568.jpg')} once to see it`, [{ path: at('reuse.1568.jpg'), bytes: 100 }], true, '']);
  const rfat = media('reusefat.png', PNG_IN);
  writeFileSync(at('reusefat.1568.jpg'), Buffer.concat([PNG_OUT, Buffer.alloc(200000, 5)]));
  aged('reusefat.1568.jpg', rfat, 60);
  eq('Cm-reuse-over-cap', [reuse(rfat, 'reusefat.1568.jpg').reason, argv()], ['not-reused', '']);
  aged('reuse.1568.jpg', rin, -60);
  const ru2 = reuse(rin, 'reuse.1568.jpg');
  eq('Cm-reuse-stale', [ru2.decision, ru2.reason, ru2.figure, readFileSync(at('reuse.1568.jpg')).equals(PNG_OUT), argv()],
    ['refused', 'not-reused', `media: no output of an earlier view newer than reuse.png at ${at('reuse.1568.jpg')}`, true, '']);
  const rwide = media('wide.png', PNG_IN);
  writeFileSync(at('wide.1568.jpg'), PNG_OUT);
  aged('wide.1568.jpg', rwide, 60);
  const rtext = media('reusetext.png', PNG_IN);
  writeFileSync(at('reusetext.1568.jpg'), 'IMG');
  aged('reusetext.1568.jpg', rtext, 60);
  const rgone = media('reusegone.png', PNG_IN);
  eq('Cm-reuse-unfit', [reuse(rwide, 'wide.1568.jpg').reason, reuse(rtext, 'reusetext.1568.jpg').reason, reuse(rgone, 'reusegone.1568.jpg').reason,
    readFileSync(at('wide.1568.jpg')).equals(PNG_OUT), readFileSync(at('reusetext.1568.jpg'), 'utf8'), existsSync(at('reusegone.1568.jpg')), argv()],
    ['not-reused', 'not-reused', 'not-reused', true, 'IMG', false, '']);
  const ru3 = reuse(media('small-reuse.png', PNG_IN), 'small-reuse.1568.jpg');
  eq('Cm-reuse-same', [ru3.decision, ru3.outputs.map((o) => o.path), existsSync(at('small-reuse.1568.jpg')), argv()], ['passthrough', [at('small-reuse.png')], false, '']);
  const rclip = media('rclip.mp4', MP4_IN);
  mkdirSync(at('rclip.frames'));
  writeFileSync(at('rclip.frames/.slim-frames'), '');
  for (const n of ['001', '002', '003', '004']) { writeFileSync(at(`rclip.frames/${n}.jpg`), JPG_OUT); aged(`rclip.frames/${n}.jpg`, rclip, 60); }
  const ru4 = reuse(rclip, 'rclip.frames/001.jpg');
  eq('Cm-reuse-frames', [ru4.decision, ru4.frames, ru4.outputs.map((o) => [path.basename(o.path), o.bytes, o.t]), ru4.text.split('\n')[0], ls('rclip.frames'), argv()],
    ['cached', 4, [['001.jpg', 10, 0], ['002.jpg', 10, 2], ['003.jpg', 10, 4], ['004.jpg', 10, 6]],
      'video mp4 7s 1920×1080 → the frames an earlier view made, newer than the input', ['.slim-frames', '001.jpg', '002.jpg', '003.jpg', '004.jpg'], '']);
  aged('rclip.frames/003.jpg', rclip, -60);
  const ru5 = reuse(rclip, 'rclip.frames/001.jpg');
  const uclip = media('uclip.mp4', MP4_IN);
  mkdirSync(at('uclip.frames'));
  writeFileSync(at('uclip.frames/001.jpg'), JPG_OUT);
  aged('uclip.frames/001.jpg', uclip, 60);
  eq('Cm-reuse-frames-refused', [ru5.reason, reuse(uclip, 'uclip.frames/001.jpg').reason, ls('rclip.frames').length, ls('uclip.frames'), argv()],
    ['not-reused', 'not-reused', 5, ['001.jpg'], '']);
  eq('Cm-reuse-still-checks-path', [reuse(rin, 'other.1568.jpg').reason, argv()], ['write-denied', '']);

  const r6 = dm.normalize(png, { env: { PATH: FF, FAKE_LOG: LOGF } });
  eq('Cm-write-not-ok', [r6.decision, r6.reason, existsSync(at('photo.1568.jpg')), r6.outputs], ['refused', 'write-denied', false, []]);
  eq('Cm-not-media', [run(media('notes.txt', 'plain text'), FF, 'x').reason, run(media('pic.heic', Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from('ftypheic', 'latin1'), Buffer.alloc(64)])), FF, 'x').reason,
    run(media('empty.png', ''), FF, 'x').reason, run(at('missing.png'), FF, 'x').reason], ['not-media', 'not-media', 'unreadable', 'unreadable']);

  // The JS backend (no sips, ffmpeg, magick or convert on PATH) on real PNGs built here; ImageMagick through a fake `magick`.
  const zlib = require('node:zlib');
  const CRC = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc32 = (b) => { let c = 0xffffffff; for (const x of b) c = CRC[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => {
    const td = Buffer.concat([Buffer.from(type, 'latin1'), data]);
    const n = Buffer.alloc(4); n.writeUInt32BE(data.length);
    const c = Buffer.alloc(4); c.writeUInt32BE(crc32(td));
    return Buffer.concat([n, td, c]);
  };
  // An 8-bit RGB PNG, filter 0, pixel (x, y) = rgbAt(x, y).
  const makePng = (w, h, rgbAt, interlace = 0) => {
    const ih = Buffer.alloc(13);
    ih.writeUInt32BE(w, 0); ih.writeUInt32BE(h, 4); ih[8] = 8; ih[9] = 2; ih[12] = interlace;
    const raw = Buffer.alloc(h * (w * 3 + 1));
    for (let y = 0, o = 0; y < h; y++) { raw[o++] = 0; for (let x = 0; x < w; x++) { const [r, g, b] = rgbAt(x, y); raw[o++] = r; raw[o++] = g; raw[o++] = b; } }
    return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ih), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
  };
  let seed = 11;
  const rnd = () => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return seed >>> 24; };
  const NOISE = makePng(1000, 625, () => [rnd(), rnd(), rnd()]);
  const sofOf = (file) => { const b = readFileSync(file); const i = b.indexOf(Buffer.from([0xff, 0xc0])); return [b.subarray(0, 2).toString('hex'), b.readUInt16BE(i + 7), b.readUInt16BE(i + 5)]; };
  const rj = run(media('grad.png', makePng(2400, 1600, (x, y) => [(x * 255 / 2400) | 0, (y * 255 / 1600) | 0, 128])), '', 'grad.1568.jpg');
  eq('Cm-js-image', [rj.decision, rj.backend, rj.outputs.map((o) => path.basename(o.path)), rj.bytesOut <= 150 * 1024, sofOf(at('grad.1568.jpg')), rj.scale, / · 1568 px · jpeg · js$/.test(rj.figure),
    rj.text.split('\n')[0]], ['compressed', 'js', ['grad.1568.jpg'], true, ['ffd8', 1568, 1045], { w: 1568, h: 1045 }, true, 'image png 2400×1600 → 1568×1045 jpeg q60, metadata stripped (js)']);
  const rjn = run(media('noise.png', NOISE), at('nowhere'), 'noise.1568.jpg', { opts: { maxBytes: 30000 } });
  eq('Cm-js-step-down-kept-over-cap', [rjn.decision, rjn.backend, / · 640 px · jpeg · js$/.test(rjn.figure), rjn.bytesOut > 30000, sofOf(at('noise.1568.jpg')), rjn.scale], ['compressed', 'js', true, true, ['ffd8', 640, 400], { w: 640, h: 400 }]);
  const rjd = run(media('late.png', NOISE), '', 'late.1568.jpg', { opts: { maxBytes: 1000, timeoutMs: 1 } });
  eq('Cm-js-deadline-step-named', [rjd.decision, rjd.figure.split(' · ')[1], sofOf(at(path.basename(rjd.outputs[0].path)))[1], rjd.scale.w], ['compressed', '1000 px', 1000, 1000]);
  const rjf = run(media('forced.png', makePng(1700, 10, (x) => [x & 255, 0, 0])), FF, 'forced.1568.jpg', { env: { SLIM_MEDIA_BACKEND: 'js' } });
  eq('Cm-js-forced', [rjf.decision, rjf.backend, argv()], ['compressed', 'js', '']);
  const lace = Buffer.from(makePng(2000, 2, () => [0, 0, 0], 1));
  const tiny = run(media('tiny.png', makePng(20, 10, () => [9, 9, 9])), '', 'tiny.1568.jpg');
  eq('Cm-js-limits', [run(media('lace.png', lace), '', 'lace.1568.jpg').reason, existsSync(at('lace.1568.jpg')), [tiny.decision, tiny.backend]],
    ['png-interlaced', false, ['passthrough', 'js']]);
  const JW = require(path.join(SCRIPTS, 'engines/codec/jpeg-encode.cjs')).encode({ w: 2000, h: 8, rgb: Buffer.alloc(2000 * 8 * 3, 90) }, 60);
  const jpg = run(media('jwide.jpeg', JW), '', 'jwide.1568.jpg');
  eq('Cm-js-jpeg', [jpg.decision, jpg.backend, sofOf(at('jwide.1568.jpg')), jpg.scale, / · 1568 px · jpeg · js$/.test(jpg.figure)], ['compressed', 'js', ['ffd8', 1568, 6], { w: 1568, h: 6 }, true]);
  const exif6 = Buffer.from('ffe10022457869660000' + '4d4d002a00000008' + '0001' + '011200030000000100060000' + '00000000', 'hex');
  const jt = run(media('jturn.jpeg', Buffer.concat([JW.subarray(0, 2), exif6, JW.subarray(2)])), '', 'jturn.1568.jpg');
  eq('Cm-js-jpeg-exif-turned', [jt.decision, sofOf(at('jturn.1568.jpg')), jt.scale, jt.source], ['compressed', ['ffd8', 6, 1568], { w: 6, h: 1568 }, { w: 8, h: 2000 }]);
  const jhuge = Buffer.from(JW);
  const sof = jhuge.indexOf(Buffer.from([0xff, 0xc0]));
  jhuge.writeUInt16BE(8000, sof + 5); jhuge.writeUInt16BE(8000, sof + 7);
  const jb = run(media('jbig.jpeg', jhuge), '', 'jbig.1568.jpg');
  eq('Cm-js-jpeg-refused', [jb.reason, jb.figure, existsSync(at('jbig.1568.jpg'))], ['jpeg-too-large', 'media: js cannot decode jbig.jpeg (jpeg-too-large)', false]);

  const MAGICK = `printf '%s\\n' "$*" >> "$FAKE_LOG"
for a; do last=$a; done
[ "$last" = info: ] && { case "$1" in *turn*) printf '4000 3000 RightTop' ;; *) printf '4000 3000 TopLeft' ;; esac; exit 0; }
o=; r=$last; while :; do case $r in *%%*) o="$o\${r%%\\%\\%*}%"; r=\${r#*\\%\\%} ;; *) break ;; esac; done
printf 'MAGICKIMG' > "$o$r"
`;
  const MG = bin(path.join(T, 'mg'), { magick: MAGICK });
  const CV = bin(path.join(T, 'cv'), { convert: MAGICK });
  const rm1 = run(media('mshot.png', PNG_IN), MG, 'mshot.1568.jpg');
  eq('Cm-magick-image', [rm1.decision, rm1.backend, rm1.figure, readFileSync(at('mshot.1568.jpg'), 'utf8'), argv().trim().split('\n'), rm1.text.split('\n')[0]],
    ['compressed', 'magick', 'view mshot.png: 5 KB → 9 B (-100%) · 1568 px · jpeg · magick', 'MAGICKIMG',
      [`${at('mshot.png')}[0] -format %w %h %[orientation] info:`, `${at('mshot.png')}[0] -background white -alpha remove -alpha off -auto-orient -resize 1568x1568> -strip -quality 60 ${at('mshot.1568.jpg')}`],
      'image png 4000×3000 → 1568×1176 jpeg q60, metadata stripped (magick)']);
  const rmp = run(media('report%d.png', PNG_IN), MG, 'report%d.1568.jpg');
  eq('Cm-magick-percent-name', [rmp.decision, argv().trim().split('\n')[1].split(' ').pop(), existsSync(at('report%d.1568.jpg')), existsSync(at('report0.1568.jpg'))],
    ['compressed', at('report%%d.1568.jpg'), true, false]);
  const rm2 = run(media('cturn.png', PNG_IN), CV, 'cturn.1568.jpg');
  eq('Cm-magick-convert-turned', [rm2.decision, rm2.backend, rm2.text.split('\n')[0]], ['compressed', 'magick', 'image png 3000×4000 → 1176×1568 jpeg q60, metadata stripped (magick)']);

  // Ci — an MCP image block over the cap through the core: saved, the backend's JPEG in its place, a line naming the file.
  const NODE = bin(path.join(T, 'node-only'), {});
  symlinkSync(process.execPath, path.join(NODE, 'node'));
  const BIG_PNG = Buffer.concat([PNG_IN, Buffer.alloc(200000, 5)]);
  const shot = [{ type: 'text', text: 'Took a screenshot.' }, { type: 'image', source: { type: 'base64', media_type: 'image/png', data: BIG_PNG.toString('base64') } }];
  const TI = newT();
  const ci = call('Ci', TI, envelope(TI, shot, { tool: 'mcp__chrome__take_screenshot' }), { PATH: `${FF}:${NODE}`, FAKE_LOG: LOGF });
  const ciLine = ci.result && ci.result[2] && ci.result[2].text;
  const ciSaved = /saved at (\S+)$/.exec(ciLine || '');
  eq('Ci-image-shrunk', [ci.decision, ci.record.engine, ci.result && ci.result.length, ci.result && ci.result[0], ci.result && ci.result[1]],
    ['compressed', 'media', 3, shot[0], { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: Buffer.from('IMG').toString('base64') } }]);
  check('Ci-image-line', /^slim: image 267 KB → 4 B \(-100%\) · 1568 px · jpeg · ffmpeg — shown at 1568×1176; ×2\.55 maps a coordinate to the 4000×3000 image the tool returned, saved at \S+\/slim-mcp-[0-9a-f]{16}\.png$/.test(ciLine || ''), ciLine);
  check('Ci-image-saved', !!ciSaved && readFileSync(ciSaved[1]).equals(BIG_PNG) && ci.record.spill === ciSaved[1] && ci.record.bytes_in > 266000 && ci.record.bytes_out < 1000, JSON.stringify(ci.record));
  const mcpShape = { content: [{ type: 'image', data: BIG_PNG.toString('base64'), mimeType: 'image/png' }], isError: false };
  const cs = call('Ci-mcp-shape', TI, envelope(TI, mcpShape), { PATH: `${FF}:${NODE}`, FAKE_LOG: LOGF });
  eq('Ci-mcp-shape', [cs.decision, cs.result && cs.result.content[0].mimeType, cs.result && cs.result.content[0].data, cs.result && cs.result.isError], ['compressed', 'image/jpeg', 'SU1H', false]);
  const cn = call('Ci-no-backend', TI, envelope(TI, shot), { PATH: NODE, SLIM_MEDIA_BACKEND: 'magick' });
  eq('Ci-no-backend', [cn.decision, cn.reason, cn.record.bytes_in, 'result' in cn], ['passthrough', 'image-no-backend', bytes(JSON.stringify(shot)), false]);
  const JS_PNG = makePng(300, 200, () => [rnd(), rnd(), rnd()]);
  const cj = call('Ci-js', TI, envelope(TI, [{ type: 'image', source: { type: 'base64', media_type: 'image/png', data: JS_PNG.toString('base64') } }]), { PATH: NODE });
  const cjLine = cj.result && cj.result[1] && cj.result[1].text;
  eq('Ci-js', [cj.decision, cj.result && cj.result[0].source.media_type, Buffer.from((cj.result && cj.result[0].source.data) || '', 'base64').subarray(0, 2).toString('hex'),
    / · 300 px · jpeg · js — shown at 300×200; ×1 maps a coordinate to the 300×200 image/.test(cjLine || '')], ['compressed', 'image/jpeg', 'ffd8', true]);
  const under = [shot[0], { type: 'image', source: { type: 'base64', media_type: 'image/png', data: PNG_IN.toString('base64') } }, { type: 'text', text: 'x'.repeat(5000) }];
  const cu = call('Ci-under-cap', TI, envelope(TI, under), { PATH: `${FF}:${NODE}`, FAKE_LOG: LOGF });
  eq('Ci-under-cap', [cu.decision, cu.reason], ['passthrough', 'non-json']);
  const words = ['alpha', 'river', 'stone', 'quiet', 'ember', 'north', 'lantern', 'meadow', 'copper', 'violet'];
  const prose = Array.from({ length: 40000 }, (_, i) => words[(i * 7 + (i >> 3)) % words.length]).join(' ');
  const cw = call('Ci-whale-text', TI, envelope(TI, [{ type: 'text', text: prose }, shot[1]]), { PATH: `${FF}:${NODE}`, FAKE_LOG: LOGF });
  eq('Ci-image-with-whale-text-stubbed', [cw.decision, cw.record.engine, cw.result && cw.result.some((x) => x.type === 'image' && x.source.media_type === 'image/jpeg'), !!cw.result && JSON.stringify(cw.result).length < 20000],
    ['stubbed', 'stub', true, true]);
}

// Cv — the view tool's core (--view): a file, a command's output or its host file → compact text, jq
// narrowing first, `out` written by the core under its cache marker, media through the backend.
{
  const T = newT();
  const proj = path.join(T, 'proj');
  const tasks = path.join(proj, '.claude/tasks/T1');
  mkdirSync(tasks, { recursive: true });
  const ISSUES = JSON.stringify({ total: 400, issues: Array.from({ length: 400 }, (_, i) => ({ key: `ACME-${i}`, id: String(10000 + i), fields: { summary: `Summary number ${i} ${'x'.repeat(40)}`, status: { name: i % 3 ? 'Open' : 'Done' }, labels: ['a', 'b'] } })) });
  const src = path.join(proj, 'issues.json');
  writeFileSync(src, ISSUES);
  old(src);
  const view = (name, req, extra) => {
    const r = spawn(T, JSON.stringify({ v: 1, root: proj, cwd: proj, session_id: 's1', ...req }), { args: ['--view'], extra });
    check(`${name}-exit`, r.status === 0 && r.stderr === '', `exit ${r.status} ${r.stderr}`);
    try { return JSON.parse(r.stdout); } catch (_) { return { decision: 'unparsed', text: r.stdout }; }
  };
  const spillDir = path.join(T, 'spill');

  const v1 = view('Cv1', { path: src });
  eq('Cv1-json', [v1.v, v1.decision, v1.engine, v1.bytesIn, v1.pointer], [1, 'compressed', 'json', bytes(ISSUES), undefined]);
  check('Cv1-figure', /^slim: compressed 63,\d{3} B → [\d,]+ B \(−\d+\.\d%\)$/.test(v1.figure) && v1.bytesOut === bytes(v1.text) && v1.bytesOut <= 16384, v1.figure);
  const part = (/<<full=(\S+) \d+_rows_offloaded>>/.exec(v1.text) || [])[1];
  check('Cv1-part-written', !!part && part.startsWith(`${spillDir}/slim-crush-`) && existsSync(part), String(part));
  // A saved browser snapshot is plain text to view (its refs are dead); engine 'a11y' folds it on request.
  const snap = path.join(proj, 'snapshot.txt');
  copyFileSync(path.join(FIX, 'a11y-plp.txt'), snap);
  const vsnap = view('Cv1b', { path: snap });
  check('Cv1b-snapshot-is-text', vsnap.engine === 'text' && !vsnap.text.startsWith('<<slim-a11y>>'), JSON.stringify({ ...vsnap, text: vsnap.text.slice(0, 80) }));
  const va = view('Cv1c', { path: snap, engine: 'a11y' });
  eq('Cv1c-snapshot-asked', [va.decision, va.engine, va.text.startsWith('<<slim-a11y>> playwright')], ['compressed', 'a11y', true]);

  const nodes = path.join(proj, 'K1-1-2.nodes.json');
  writeFileSync(nodes, REST);
  const v2a = view('Cv2a', { path: nodes });
  copyFileSync(path.join(FIX, 'figma-variables-local.json'), path.join(proj, 'K1.variables.json'));
  const v2 = view('Cv2', { path: nodes });
  eq('Cv2-figma-nodes', [v2.decision, v2.engine], ['compressed', 'figma-nodes']);
  check('Cv2-figure', /^figma-nodes: 192234 B → \d+ B \(-\d+\.\d%\) nodes=\d+ hidden=\d+ folded=\d+$/.test(v2.figure), v2.figure);
  check('Cv2-variables-beside', v2.text.includes('tokens: variables') && !v2a.text.includes('tokens: variables'), 'K1.variables.json not read');
  check('Cv2-pointer', !v2.text.includes('deeper folded') && typeof v2.pointer === 'string' && v2.pointer.startsWith(`${spillDir}/slim-crush-`) && readFileSync(v2.pointer, 'utf8') === v2.text, String(v2.pointer));

  const v3 = view('Cv3', { path: src, jq: '.issues[].key' });
  eq('Cv3-narrowed', [v3.decision, v3.narrowed, v3.engine, JSON.parse(v3.text).length, JSON.parse(v3.text)[399]], ['narrowed', true, 'json', 400, 'ACME-399']);
  check('Cv3-figure', v3.figure === `slim view: narrowed by jq to ${bytes(v3.text).toLocaleString('en-US')} B of a ${bytes(ISSUES).toLocaleString('en-US')} B source (no saving figure: jq changed the measured object)`, v3.figure);
  const v3b = view('Cv3b', { path: src, jq: '.issues' });
  check('Cv3b-big-narrowed-compressed', v3b.decision === 'narrowed' && v3b.figure.includes(', compressed to ') && v3b.bytesOut <= 16384, v3b.figure);
  eq('Cv3c-refusals', [view('Cv3c', { path: src, jq: '.issues[] | select(.id)' }).reason, view('Cv3d', { path: src, jq: '.nope' }).reason, view('Cv3e', { path: path.join(FIX, 'app.log'), jq: '.a' }).reason],
    ['jq-unsupported', 'jq-miss', 'jq-not-json']);
  eq('Cv3f-whole-is-no-narrowing', view('Cv3f', { path: src, jq: '.' }).decision, 'compressed');
  // A big narrowed value the engine cannot shrink is kept in the spill root, never pointed at the source.
  writeFileSync(path.join(proj, 'blob.json'), JSON.stringify({ blob: 'word '.repeat(8000), n: 1 }));
  const v3g = view('Cv3g', { path: 'blob.json', jq: '.blob' });
  check('Cv3g-relative-path-and-pointer', v3g.decision === 'narrowed' && typeof v3g.pointer === 'string' && v3g.pointer.startsWith(`${spillDir}/slim-crush-`)
    && readFileSync(v3g.pointer, 'utf8') === v3g.text && JSON.parse(v3g.text).length === 40000, JSON.stringify({ ...v3g, text: undefined }));

  const out = path.join(tasks, 'issues.view.json');
  const v4 = view('Cv4', { path: src, out });
  const marker = /^<<slim view k=[0-9a-f]{12} engine=json v=[\w.+-]+>>$/;
  // Uniform rows give the json engine nothing to crush, and with out the fit target is 64 KB: a 63 KB source stays whole.
  const content4 = existsSync(out) ? readFileSync(out, 'utf8') : '';
  eq('Cv4-written', [v4.decision, v4.out, v4.pointer, v4.write, v4.outFailed, content4.slice(content4.indexOf('\n') + 1) === v4.text], ['passthrough', out, out, undefined, undefined, true]);
  check('Cv4-content', marker.test(content4.split('\n')[0]) && v4.lines === content4.split('\n').length, content4.split('\n')[0]);
  check('Cv4-out-not-fitted', v4.bytesOut > 16384, `${v4.bytesOut}`);
  // A worktree's .claude/tasks links to the main checkout's: the out lands, and is named, there.
  const wt = path.join(T, 'wt-out');
  mkdirSync(path.join(wt, '.claude'), { recursive: true });
  symlinkSync(path.join(proj, '.claude/tasks'), path.join(wt, '.claude/tasks'));
  const vwt = view('Cv4b', { path: src, out: '.claude/tasks/T1/new/wt.view.json', root: wt, cwd: wt });
  eq('Cv4b-worktree-link', [vwt.out, existsSync(path.join(tasks, 'new/wt.view.json'))], [path.join(realpathSync(tasks), 'new/wt.view.json'), true]);
  // A write that fails keeps the compact text: the reply is the one without out, plus why.
  const ro = path.join(tasks, 'ro');
  mkdirSync(ro);
  chmodSync(ro, 0o500);
  const vro = view('Cv4c', { path: src, out: path.join(ro, 'x.json') });
  chmodSync(ro, 0o700);
  check('Cv4c-write-failed-keeps-text', vro.decision === 'passthrough' && vro.out === undefined && /^writing \S+\/ro\/x\.json failed \(EACCES\)$/.test(String(vro.outFailed))
    && vro.text === v4.text && typeof vro.pointer === 'string' && readFileSync(vro.pointer, 'utf8') === vro.text && !existsSync(path.join(ro, 'x.json')), JSON.stringify({ ...vro, text: undefined }));
  const v5 = view('Cv5', { path: src, out });
  eq('Cv5-cached', [v5.decision, v5.figure, v5.engine, v5.text === v4.text, v5.out, v5.write, v5.lines], ['cached', 'cached', 'json', true, out, undefined, v4.lines]);
  eq('Cv5-other-jq-recomputes', view('Cv5b', { path: src, out, jq: '.total' }).decision, 'narrowed');
  const later = new Date(Date.now() + 60_000);
  utimesSync(src, later, later);
  const v6 = view('Cv6', { path: src, out });
  eq('Cv6-input-newer-recomputes', [v6.decision, v6.out], ['passthrough', out]);
  old(src);
  writeFileSync(out, `<<slim view k=000000000000 engine=json v=0.0.0>>\n{}`);
  eq('Cv6b-foreign-marker-recomputes', view('Cv6b', { path: src, out }).decision, 'passthrough');

  mkdirSync(path.join(tasks, 'adir'));
  eq('Cv7-out-refusals', [
    view('Cv7a', { path: src, out: path.join(T, 'elsewhere.json') }).reason,
    view('Cv7b', { path: src, out: path.join(proj, '.claude/tasks/top.json') }).reason,
    view('Cv7c', { path: src, out: path.join(tasks, 'adir') }).reason,
    view('Cv7d', { path: src, out: path.join(tasks, '..', '..', '..', 'issues.view.json') }).reason,
  ], ['out-outside-roots', 'out-outside-roots', 'out-taken', 'out-outside-roots']);
  const vs = view('Cv7e', { path: src, out: path.join(spillDir, 'mine.json') });
  eq('Cv7e-spill-root-ok', [vs.decision, vs.out, existsSync(path.join(spillDir, 'mine.json'))], ['passthrough', path.join(spillDir, 'mine.json'), true]);
  const vr = view('Cv7f', { path: src, out: 'issues.rel.json', cwd: tasks });
  eq('Cv7f-relative-to-cwd', vr.out, path.join(tasks, 'issues.rel.json'));
  // A repo below the session root (the claude.ai sandbox): its own .claude/tasks/<id>/ takes an out too.
  const session = path.join(T, 'session');
  const repo = path.join(session, 'repo');
  mkdirSync(repo, { recursive: true });
  const sub = view('Cv7s', { path: src, out: '.claude/tasks/t/tmp/a.txt', root: session, cwd: repo });
  eq('Cv7s-cwd-tasks-ok', [sub.out, existsSync(path.join(repo, '.claude/tasks/t/tmp/a.txt'))], [path.join(repo, '.claude/tasks/t/tmp/a.txt'), true]);
  const sib = view('Cv7s2', { path: src, out: '../other/.claude/tasks/t/a.txt', root: session, cwd: repo });
  eq('Cv7s2-sibling-refused', [sib.reason, sib.text], ['out-outside-roots', `view: out must be under .claude/tasks/<id>/ or .claude/tmp/ of the session root or the working directory, or slim's spill root (${spillDir})`]);
  eq('Cv7s3-cwd-tasks-top-refused', view('Cv7s3', { path: src, out: '.claude/tasks/top.txt', root: session, cwd: repo }).reason, 'out-outside-roots');
  // base's scratch folder (.claude/tmp/<work-id>/ in a git worktree) takes an out too; a sibling .claude/tmpX does not.
  const vt = view('Cv7t', { path: src, out: '.claude/tmp/ELC-1/a.txt', root: session, cwd: repo });
  eq('Cv7t-tmp-ok', [vt.out, existsSync(path.join(repo, '.claude/tmp/ELC-1/a.txt'))], [path.join(repo, '.claude/tmp/ELC-1/a.txt'), true]);
  eq('Cv7t2-tmpX-refused', view('Cv7t2', { path: src, out: '.claude/tmpX/a.txt', root: session, cwd: repo }).reason, 'out-outside-roots');
  // The OUTPUT_CAP (4 MiB less headroom) measures the text once, out or not.
  const words = (n) => JSON.stringify({ ids: Array.from({ length: n }, (_, i) => `w${i.toString(36).padStart(4, '0')}${'z'.repeat(i % 50)}`).join(' ') });
  writeFileSync(path.join(proj, 'wide.json'), words(80_000));
  const vw = view('Cv7g', { path: path.join(proj, 'wide.json'), out: path.join(tasks, 'wide.view.json') });
  check('Cv7g-out-2-to-4-MiB-fits', vw.decision === 'passthrough' && vw.bytesOut > 2_200_000 && vw.bytesOut < 4_000_000 && !!vw.out, JSON.stringify({ ...vw, text: undefined }));
  writeFileSync(path.join(proj, 'huge.json'), words(140_000));
  const vh = view('Cv7h', { path: path.join(proj, 'huge.json'), out: path.join(tasks, 'huge.view.json') });
  eq('Cv7h-out-over-cap', [vh.decision, vh.reason, vh.text, existsSync(path.join(tasks, 'huge.view.json'))], ['refused', 'output-cap', 'view: the compact text is over 4 MiB even for out — narrow with jq, or Read the source windowed', false]);

  // A whale of unique rows is still fitted with out: the task file gets the compact text, never the source.
  const whale = JSON.stringify({ total: 8000, issues: Array.from({ length: 8000 }, (_, i) => ({ key: `ACME-${i}`, id: String(10000 + i), fields: { summary: `Summary number ${i} ${'x'.repeat(40)}`, status: { name: i % 3 ? 'Open' : 'Done' }, labels: ['a', 'b'] } })) });
  writeFileSync(path.join(proj, 'whale.json'), whale);
  const wo = path.join(tasks, 'whale.view.md');
  const vwh = view('Cv7w', { path: path.join(proj, 'whale.json'), out: wo });
  check('Cv7w-out-whale-fitted', bytes(whale) > 1_000_000 && vwh.decision === 'compressed' && vwh.out === wo && existsSync(wo)
    && vwh.bytesOut <= 65536 && vwh.bytesOut === bytes(vwh.text) && /<<full=\S+ \d+_rows_offloaded>>/.test(vwh.text), JSON.stringify({ ...vwh, text: undefined }));

  const big = JSON.stringify(Array.from({ length: 600 }, (_, i) => ({ sku: `SKU-${i}`, qty: i % 7, note: 'y'.repeat(60) })));
  // An out cites its offloaded rows in the spill root: once the sweep took them, the cache recomputes.
  const exp = path.join(proj, 'export.json');
  writeFileSync(exp, big);
  old(exp);
  const xo = path.join(tasks, 'export.view.json');
  const x1 = view('Cv7i', { path: exp, out: xo });
  const xpart = (/<<full=(\S+) \d+_rows_offloaded>>/.exec(x1.text) || [])[1];
  check('Cv7i-out-cites-part', x1.decision === 'compressed' && !!xpart && existsSync(xpart) && x1.out === xo, JSON.stringify({ ...x1, text: undefined }));
  eq('Cv7i-cached', view('Cv7j', { path: exp, out: xo }).decision, 'cached');
  rmSync(xpart);
  const x3 = view('Cv7k', { path: exp, out: xo });
  eq('Cv7k-part-gone-recomputes', [x3.decision, x3.out, existsSync(xpart)], ['compressed', xo, true]);
  const v8 = view('Cv8', { text: big, command: 'cat export.json' });
  check('Cv8-command-original', v8.decision === 'compressed' && typeof v8.original === 'string' && readFileSync(v8.original, 'utf8') === big, JSON.stringify({ ...v8, text: undefined }));
  const host = hostFile(T, 'v1.txt', big);
  const v9 = view('Cv9', { host_path: host, command: 'cat export.json' }, { CLAUDE_CONFIG_DIR: `${T}/cfg` });
  eq('Cv9-host', [v9.decision, v9.original, v9.bytesIn], ['compressed', host, bytes(big)]);
  writeFileSync(path.join(T, 'x.txt'), big);
  eq('Cv9-forged-host', view('Cv9b', { host_path: path.join(T, 'x.txt') }).reason, 'expand-refused');

  const pdf = path.join(proj, 'doc.pdf');
  writeFileSync(pdf, `%PDF-1.7\n${'x'.repeat(100)}`);
  eq('Cv10-misc', [view('Cv10a', { path: pdf }).reason, view('Cv10b', { path: src, engine: 'zip' }).reason, view('Cv10c', { path: src, engine: 'media' }).reason,
    view('Cv10d', { path: path.join(proj, 'missing.json') }).reason, view('Cv10e', {}).reason], ['binary', 'bad-engine', 'not-media', 'expand-missing', 'bad-input']);
  const small = path.join(proj, 'small.json');
  writeFileSync(small, '{"a":1}');
  const v11 = view('Cv11', { path: small });
  eq('Cv11-small-as-is', [v11.decision, v11.text, v11.figure], ['passthrough', '{"a":1}', 'slim view: 7 B, not compressed (no-gain)']);

  // A view of a spill file is a recovery: one access line, as the old spill-access hook wrote.
  view('Cv12', { path: part });
  const access = logLines(spillDir).filter((l) => l.entry === 'access');
  eq('Cv12-access', access.map((l) => [l.src, l.channel, l.via, l.tool, l.spill]), [['slim', 'view', 'view', 'mcp__slim__view', part]]);

  const rec = spawn(T, JSON.stringify({ channel: 'view', tool_use_id: 'toolu_v', decision: 'narrowed', reason: null, rung: 'path', engine: 'json', bytes_in: 63004, bytes_out: 40, stages: [], spill: out, narrowed: true, ms: 12, cwd: proj }), { args: ['--record'], extra: { SLIM_DEBUG: undefined } });
  check('Cv13-record-exit', rec.status === 0 && rec.stdout === '', `exit ${rec.status}`);
  const row = logLines(spillDir).filter((l) => l.channel === 'view' && l.entry === 'mod');
  eq('Cv13-record-line', row.map((l) => [l.src, l.channel, l.tool, l.tool_use_id, l.decision, l.rung, l.engine, l.bytes_in, l.bytes_out, l.pct, l.spill, l.narrowed, l.lvl]),
    [['slim', 'view', 'mcp__slim__view', 'toolu_v', 'narrowed', 'path', 'json', 63004, 40, 0, out, true, 0]]);
  const rp = spawn(T, '', { args: ['--report'] });
  check('Cv13-report', /^ {2}by channel: view 63004 → 63004 B \(0\.0% saved\)$/m.test(rp.stdout) && /^ {2}passthrough reasons: jq-narrowed 1$/m.test(rp.stdout), rp.stdout);
  // A video's bytes never head for the context: its row keeps them apart from the savings totals.
  spawn(T, JSON.stringify({ channel: 'view', tool_use_id: 'toolu_m', decision: 'compressed', reason: null, rung: 'path', engine: 'media', bytes_in: 200_000_000, bytes_out: 3_000_000, stages: [], spill: null, frames: 24, ms: 900, cwd: proj }), { args: ['--record'], extra: { SLIM_DEBUG: undefined } });
  const mrow = logLines(spillDir).filter((l) => l.tool_use_id === 'toolu_m');
  eq('Cv13-media-row', mrow.map((l) => [l.engine, l.bytes_in, l.bytes_out, l.media_in, l.media_out, l.frames]), [['media', 0, 0, 200_000_000, 3_000_000, 24]]);
  const rp2 = spawn(T, '', { args: ['--report'] });
  const totals = (t) => (/^ {2}totals: .*$/m.exec(t) || [''])[0];
  check('Cv13-media-not-in-totals', totals(rp2.stdout) === totals(rp.stdout) && !rp2.stdout.includes('200000000') && /^ {2}by channel: view 63004 → 63004 B/m.test(rp2.stdout), rp2.stdout);

  // Media: the backend is a fake ffprobe/ffmpeg on a one-dir PATH; node is spawned by its own path.
  const fake = path.join(T, 'fakebin');
  mkdirSync(fake);
  writeFileSync(path.join(fake, 'ffprobe'), '#!/bin/sh\nprintf \'{"streams":[{"width":4000,"height":3000}],"format":{}}\\n\'\n', { mode: 0o755 });
  writeFileSync(path.join(fake, 'ffmpeg'), '#!/bin/sh\nfor a; do out=$a; done\nprintf IMG > "$out"\n', { mode: 0o755 });
  const media = path.join(T, 'media');
  mkdirSync(media);
  symlinkSync(media, path.join(T, 'linked'));
  writeFileSync(path.join(media, 'shot.png'), Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(992, 1)]));
  const viewMedia = (req, PATH) => {
    const r = spawnSync(process.execPath, [SLIM, '--view'], { cwd: T, env: envFor(T, { PATH }), input: JSON.stringify({ v: 1, root: proj, cwd: T, session_id: 's1', ...req }), encoding: 'utf8' });
    try { return JSON.parse(r.stdout); } catch (_) { return { decision: 'unparsed', text: r.stdout + r.stderr }; }
  };
  const viaLink = path.join(T, 'linked', 'shot.png');
  const m1 = viewMedia({ path: viaLink, allowed_out: path.join(T, 'linked', 'shot.1568.jpg') }, fake);
  eq('Cv14-image', [m1.decision, m1.engine, m1.figure, m1.frames, readFileSync(path.join(media, 'shot.1568.jpg'), 'utf8')], ['compressed', 'media', 'view shot.png: 1000 B → 3 B (-100%) · 1568 px · jpeg · ffmpeg', 1, 'IMG']);
  check('Cv14-text-lists-output', m1.text.endsWith(`\nRead ${path.join(T, 'linked', 'shot.1568.jpg')} once to see it`), m1.text);
  // A linked folder on the way: every path as given, the physical folder once in a note.
  eq('Cv14-symlink-note', [m1.text.split('\n')[0], m1.text.includes(`${media}/`), m1.outputs.map((o) => o.path)],
    [`note=out_symlink out=${path.join(T, 'linked')} physical=${media}`, false, [path.join(T, 'linked', 'shot.1568.jpg')]]);
  writeFileSync(path.join(media, 'big.1568.jpg'), Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(996, 1)]));
  const m2 = viewMedia({ path: path.join(media, 'big.1568.jpg'), allowed_out: path.join(media, 'big.1568.jpg') }, fake);
  const fits = path.join(T, 'fitsbin');
  mkdirSync(fits);
  writeFileSync(path.join(fits, 'ffprobe'), '#!/bin/sh\nprintf \'{"streams":[{"width":1000,"height":800}],"format":{}}\\n\'\n', { mode: 0o755 });
  writeFileSync(path.join(fits, 'ffmpeg'), '#!/bin/sh\nexit 1\n', { mode: 0o755 });
  const m3 = viewMedia({ path: path.join(media, 'big.1568.jpg'), allowed_out: path.join(media, 'big.1568.jpg') }, fits);
  eq('Cv14-copy-passthrough', [m3.decision, m3.engine, m3.figure, m3.text.split('\n').pop(), (m3.outputs || []).map((o) => o.path)],
    ['passthrough', 'media', 'view big.1568.jpg: 1000 B · 1000 px — fits, no copy', `Read ${path.join(media, 'big.1568.jpg')}`, [path.join(media, 'big.1568.jpg')]]);
  check('Cv14-no-symlink-no-note', !m3.text.includes('note=out_symlink'), m3.text);
  eq('Cv14-copy-unfit-not-overwritten', [m2.decision, m2.reason, m2.engine, readFileSync(path.join(media, 'big.1568.jpg')).length], ['refused', 'copy-unfit', 'media', 1000]);
  eq('Cv14-refusals', [
    viewMedia({ path: viaLink }, fake).reason,
    viewMedia({ path: viaLink, allowed_out: path.join(media, 'other.png') }, fake).reason,
    viewMedia({ path: viaLink, allowed_out: path.join(media, 'shot.1568.jpg') }, path.join(T, 'nobin')).figure,
    viewMedia({ path: viaLink, jq: '.a' }, fake).reason,
    viewMedia({ path: viaLink, out: path.join(tasks, 'x.md') }, fake).reason,
  ], ['write-denied', 'write-denied', 'media: js could not measure shot.png', 'media-args', 'media-args']);
  // A media request whose bytes are text is refused, never read as text: no Read probe ruled on it.
  writeFileSync(path.join(T, 'creds'), 'SECRET=synthetic-value\n');
  writeFileSync(path.join(proj, 'notes.mp4'), 'SECRET=synthetic-value\n');
  symlinkSync(path.join(T, 'creds'), path.join(proj, 'demo.mp4'));
  const textAsMedia = [
    viewMedia({ path: path.join(proj, 'notes.mp4'), allowed_out: path.join(proj, 'notes.frames', '001.jpg') }, fake),
    viewMedia({ path: path.join(proj, 'demo.mp4'), allowed_out: path.join(proj, 'demo.frames', '001.jpg') }, fake),
    viewMedia({ path: path.join(proj, 'notes.mp4'), media: true }, fake),
  ];
  eq('Cv15-text-as-media-refused', textAsMedia.map((r) => [r.decision, r.reason, String(r.text).includes('SECRET')]),
    [['refused', 'not-media', false], ['refused', 'not-media', false], ['refused', 'not-media', false]]);

  // The hooks module's host Write leaves the placeholder at allowed_out; whatever the reply, it never survives
  // and is never an output. The folder that Write made for a video's first frame goes with it.
  const PH = createRequire(import.meta.url)(path.join(SCRIPTS, 'delivery/media.cjs')).PLACEHOLDER;
  eq('Cv16-placeholder-same-text', (/export const PLACEHOLDER = '([^']*)'/.exec(readFileSync(path.join(MODS, 'view.ts'), 'utf8')) || [])[1], PH);
  const phBin = path.join(T, 'phbin');
  const phFail = path.join(T, 'phfail');
  for (const d of [phBin, phFail]) mkdirSync(d);
  const PROBE = 'for a; do f=$a; done\ncase "$f" in\n  *.mp4) printf \'{"streams":[{"width":1920,"height":1080,"duration":"4.0"}],"format":{"duration":"4.0"}}\\n\' ;;\n  *small*) printf \'{"streams":[{"width":1000,"height":800}],"format":{}}\\n\' ;;\n  *) printf \'{"streams":[{"width":4000,"height":3000}],"format":{}}\\n\' ;;\nesac\n';
  writeFileSync(path.join(phBin, 'ffprobe'), `#!/bin/sh\n${PROBE}`, { mode: 0o755 });
  writeFileSync(path.join(phFail, 'ffprobe'), `#!/bin/sh\n${PROBE}`, { mode: 0o755 });
  writeFileSync(path.join(phBin, 'ffmpeg'), '#!/bin/sh\nn=1; prev=; for a; do [ "$prev" = "-frames:v" ] && n=$a; prev=$a; out=$a; done\ncase "$out" in\n  *%03d*) i=1; while [ $i -le $n ]; do printf FRAME > "$(printf "$out" $i)"; i=$((i+1)); done ;;\n  *) printf IMG > "$out" ;;\nesac\n', { mode: 0o755 });
  writeFileSync(path.join(phFail, 'ffmpeg'), '#!/bin/sh\nprintf \'fake failure\\n\' >&2; exit 1\n', { mode: 0o755 });
  const ph = path.join(T, 'ph');
  mkdirSync(ph);
  const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(992, 1)]);
  const MP4 = Buffer.concat([Buffer.from([0, 0, 0, 0x20]), Buffer.from('ftypisom', 'latin1'), Buffer.alloc(988, 2)]);
  const at = (rel) => path.join(ph, rel);
  const input = (rel, bytes) => { writeFileSync(at(rel), bytes); return at(rel); };
  const placed = (rel, body = PH) => { mkdirSync(path.dirname(at(rel)), { recursive: true }); writeFileSync(at(rel), body); return at(rel); };
  const phView = (file, out, PATH, extra = {}) => viewMedia({ path: file, allowed_out: placed(out, extra.body), ...extra.req }, PATH);

  const p1 = phView(input('shot.png', PNG), 'shot.1568.jpg', phBin);
  eq('Cv16-placeholder-replaced', [p1.decision, readFileSync(at('shot.1568.jpg'), 'utf8')], ['compressed', 'IMG']);
  const p2 = phView(input('small.png', PNG), 'small.1568.jpg', phBin, { body: `${PH}\r\n` });
  eq('Cv16-placeholder-same', [p2.decision, (p2.outputs || []).map((o) => o.path), existsSync(at('small.1568.jpg'))], ['passthrough', [at('small.png')], false]);
  const p3 = phView(input('fail.png', PNG), 'fail.1568.jpg', phFail);
  eq('Cv16-placeholder-failed', [p3.reason, existsSync(at('fail.1568.jpg'))], ['backend-failed', false]);
  eq('Cv16-placeholder-refused', [
    [phView(input('nob.png', PNG), 'nob.1568.jpg', path.join(T, 'nobin')).reason, existsSync(at('nob.1568.jpg'))],
    [phView(input('args.png', PNG), 'args.1568.jpg', phBin, { req: { jq: '.a' } }).reason, existsSync(at('args.1568.jpg'))],
    [phView(input('kind.png', MP4), 'kind.1568.jpg', phBin).reason, existsSync(at('kind.1568.jpg'))],
    [phView(at('gone.mp4'), 'gone.frames/001.jpg', phBin).reason, existsSync(at('gone.frames'))],
  ], [['no-probe', false], ['media-args', false], ['write-denied', false], ['expand-missing', false]]);
  const p4 = phView(input('clip.mp4', MP4), 'clip.frames/001.jpg', phBin);
  eq('Cv16-placeholder-frames', [p4.decision, p4.frames > 0, readFileSync(at('clip.frames/001.jpg'), 'utf8'), readdirSync(at('clip.frames')).includes('.slim-frames')], ['compressed', true, 'FRAME', true]);
  const p5 = phView(input('fclip.mp4', MP4), 'fclip.frames/001.jpg', phFail);
  eq('Cv16-placeholder-frames-failed', [p5.reason, existsSync(at('fclip.frames'))], ['backend-failed', false]);
  const p6 = phView(input('user.mp4', MP4), 'user.frames/001.jpg', phBin, { body: 'MINE' });
  eq('Cv16-not-a-placeholder-kept', [p6.reason, readFileSync(at('user.frames/001.jpg'), 'utf8')], ['out-taken', 'MINE']);

  // reuse: the request reaches the backend, which writes nothing; a fresh copy is `cached`, anything else `not-reused`.
  const ruBin = path.join(T, 'rubin');
  mkdirSync(ruBin);
  writeFileSync(path.join(ruBin, 'ffprobe'), '#!/bin/sh\nfor a; do f=$a; done\ncase "$f" in\n  *.1568.*) printf \'{"streams":[{"width":1568,"height":1176}],"format":{}}\\n\' ;;\n  *) printf \'{"streams":[{"width":4000,"height":3000}],"format":{}}\\n\' ;;\nesac\n', { mode: 0o755 });
  writeFileSync(path.join(ruBin, 'ffmpeg'), '#!/bin/sh\nfor a; do out=$a; done\nprintf IMG > "$out"\n', { mode: 0o755 });
  const COPY = Buffer.concat([PNG.subarray(0, 8), Buffer.alloc(40, 7)]);
  const again = input('again.png', PNG);
  const age = (rel, secs) => { const t = statSync(again).mtimeMs / 1000 + secs; utimesSync(at(rel), t, t); };
  writeFileSync(at('again.1568.jpg'), COPY);
  age('again.1568.jpg', 60);
  const u1 = viewMedia({ path: again, allowed_out: at('again.1568.jpg'), reuse: true }, ruBin);
  eq('Cv17-reuse-cached', [u1.decision, u1.engine, u1.text.split('\n').pop(), readFileSync(at('again.1568.jpg')).equals(COPY)],
    ['cached', 'media', `Read ${at('again.1568.jpg')} once to see it`, true]);
  age('again.1568.jpg', -60);
  const u2 = viewMedia({ path: again, allowed_out: at('again.1568.jpg'), reuse: true }, ruBin);
  eq('Cv17-reuse-stale', [u2.decision, u2.reason, readFileSync(at('again.1568.jpg')).equals(COPY)], ['refused', 'not-reused', true]);
  const u3 = viewMedia({ path: input('fresh.png', PNG), allowed_out: placed('fresh.1568.jpg'), reuse: true }, ruBin);
  eq('Cv17-reuse-placeholder-cleared', [u3.reason, existsSync(at('fresh.1568.jpg'))], ['not-reused', false]);

  // drop_stale: an image copy older than its input is removed; a fresh one stays.
  age('again.1568.jpg', 60);
  const d1 = viewMedia({ path: again, allowed_out: at('again.1568.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-fresh-kept', [d1.reason, readFileSync(at('again.1568.jpg')).equals(COPY)], ['not-dropped', true]);
  age('again.1568.jpg', -60);
  const d2 = viewMedia({ path: again, allowed_out: at('again.1568.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-stale-removed', [d2.decision, d2.reason, existsSync(at('again.1568.jpg'))], ['refused', 'dropped', false]);

  // fallback: an image copy in the spill root, named by the input's path, written once and then reused; the sweep takes it.
  const spillAt = path.join(T, 'spill');
  const fbA = input('fb.png', PNG);
  mkdirSync(at('other'));
  const fbB = path.join(ph, 'other', 'fb.png');
  writeFileSync(fbB, PNG);
  for (const f of [fbA, fbB]) { const t = statSync(f).mtimeMs / 1000 - 60; utimesSync(f, t, t); }
  const f1 = viewMedia({ path: fbA, media: true, fallback: true }, ruBin);
  const copyA = (f1.outputs || []).map((o) => o.path)[0] || '';
  const imgA = existsSync(copyA) && readFileSync(copyA, 'utf8');
  if (imgA) writeFileSync(copyA, COPY);
  const f2 = viewMedia({ path: fbA, media: true, fallback: true }, ruBin);
  const f3 = viewMedia({ path: fbB, media: true, fallback: true }, ruBin);
  const copyB = (f3.outputs || []).map((o) => o.path)[0] || '';
  eq('Cv18-fallback-copy', [f1.decision, path.dirname(copyA), /^slim-media-[0-9a-f]{16}-fb\.1568\.jpg$/.test(path.basename(copyA)), imgA, f1.text.split('\n').pop(), existsSync(at('fb.1568.jpg'))],
    ['compressed', spillAt, true, 'IMG', `Read ${copyA} once to see it`, false]);
  eq('Cv18-fallback-reused', [f2.decision, (f2.outputs || []).map((o) => o.path)], ['cached', [copyA]]);
  eq('Cv18-fallback-same-name-other-dir', [f3.decision, path.dirname(copyB), copyB !== copyA], ['compressed', spillAt, true]);
  const modeOf = (p) => existsSync(p) && (statSync(p).mode & 0o777).toString(8);
  eq('Cv18-fallback-owner-only', [modeOf(copyA), modeOf(copyB)], ['600', '600']);
  // A copy someone else left in a shared temp root: never reused, written afresh as this user's.
  const asOther = path.join(T, 'as-other.cjs');
  writeFileSync(asOther, 'const u = process.getuid(); process.getuid = () => u + 1;\n');
  const f5 = JSON.parse(spawnSync(process.execPath, [SLIM, '--view'], { cwd: T, env: envFor(T, { PATH: ruBin, NODE_OPTIONS: `--require ${asOther}` }), input: JSON.stringify({ v: 1, root: proj, cwd: T, session_id: 's1', path: fbA, media: true, fallback: true }), encoding: 'utf8' }).stdout);
  eq('Cv18-fallback-foreign-not-reused', [f5.decision, readFileSync(copyA, 'utf8')], ['compressed', 'IMG']);
  const blocked = path.join(T, 'blocked');
  writeFileSync(blocked, '');
  const f4 = JSON.parse(spawnSync(process.execPath, [SLIM, '--view'], { cwd: T, env: envFor(T, { PATH: ruBin, SLIM_DIR: path.join(blocked, 'spill') }), input: JSON.stringify({ v: 1, root: proj, cwd: T, session_id: 's1', path: fbA, media: true, fallback: true }), encoding: 'utf8' }).stdout);
  eq('Cv18-fallback-unwritable', [f4.decision, f4.reason, f4.text], ['refused', 'fallback-unwritable', `slim's own folder ${path.join(blocked, 'spill')} cannot be written either`]);
  old(copyA);
  rmSync(path.join(spillAt, '.slim-sweep'), { force: true });
  viewMedia({ path: viaLink, jq: '.a' }, fake);
  eq('Cv18-fallback-swept', [existsSync(copyA), existsSync(copyB)], [false, true]);
  const d3 = viewMedia({ path: again, allowed_out: at('again.1568.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-absent', [d3.reason], ['not-dropped']);
  writeFileSync(at('other.jpg'), COPY);
  age('other.jpg', -60);
  const d4 = viewMedia({ path: again, allowed_out: at('other.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-not-its-copy-kept', [d4.reason, existsSync(at('other.jpg'))], ['not-dropped', true]);
  // A video's frames from an earlier view, the video changed since: only 001.jpg goes, in a folder slim
  // marked; the marker, the other frames and the folder stay for the backend's own clearing.
  const vid = input('redo.mp4', MP4);
  const v0 = phView(vid, 'redo.frames/001.jpg', phBin);
  const frames = readdirSync(at('redo.frames')).filter((n) => /^\d{3}\.jpg$/.test(n));
  const vage = (secs) => { const t = statSync(vid).mtimeMs / 1000 + secs; for (const n of frames) utimesSync(at(`redo.frames/${n}`), t, t); };
  vage(60);
  const vd1 = viewMedia({ path: vid, allowed_out: at('redo.frames/001.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-video-fresh-kept', [v0.decision, frames.length > 1, vd1.reason, existsSync(at('redo.frames/001.jpg'))], ['compressed', true, 'not-dropped', true]);
  vage(-60);
  const vd2 = viewMedia({ path: vid, allowed_out: at('redo.frames/001.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-video-stale-first-frame', [vd2.reason, existsSync(at('redo.frames/001.jpg')), existsSync(at('redo.frames/.slim-frames')), frames.slice(1).every((n) => existsSync(at(`redo.frames/${n}`)))],
    ['dropped', false, true, true]);
  // The Write's placeholder on the empty path, then the backend: new frames in the same folder.
  const vRedo = phView(vid, 'redo.frames/001.jpg', phBin);
  eq('Cv17-drop-video-rewritten', [vRedo.decision, readFileSync(at('redo.frames/001.jpg'), 'utf8')], ['compressed', 'FRAME']);
  mkdirSync(at('mine.frames'));
  writeFileSync(at('mine.frames/001.jpg'), 'MINE');
  const mine = input('mine.mp4', MP4);
  utimesSync(at('mine.frames/001.jpg'), statSync(mine).mtimeMs / 1000 - 60, statSync(mine).mtimeMs / 1000 - 60);
  const vd3 = viewMedia({ path: mine, allowed_out: at('mine.frames/001.jpg'), drop_stale: true }, ruBin);
  eq('Cv17-drop-video-unmarked-kept', [vd3.reason, readFileSync(at('mine.frames/001.jpg'), 'utf8')], ['not-dropped', 'MINE']);
  const vd4 = viewMedia({ path: mine, drop_stale: true }, ruBin);
  eq('Cv17-drop-video-no-allowed-out', [vd4.decision, vd4.reason], ['refused', 'not-dropped']);

  // scratch: no host Write ruled on the copy, so the core writes it only inside .claude/tasks/<id>/ of the root or cwd.
  const att = path.join(tasks, 'tmp', 'attachments');
  mkdirSync(att, { recursive: true });
  writeFileSync(path.join(att, 'scr.png'), PNG);
  const s1 = viewMedia({ path: path.join(att, 'scr.png'), allowed_out: path.join(att, 'scr.1568.jpg'), scratch: true }, phBin);
  eq('Cv18-scratch-inside-tasks', [s1.decision, readFileSync(path.join(att, 'scr.1568.jpg'), 'utf8')], ['compressed', 'IMG']);
  const s2 = phView(input('out.png', PNG), 'out.1568.jpg', phBin, { req: { scratch: true } });
  eq('Cv18-scratch-outside-refused', [s2.reason, existsSync(at('out.1568.jpg'))], ['not-scratch', false]);
  const esc = path.join(T, 'escape');
  mkdirSync(esc);
  symlinkSync(esc, path.join(proj, '.claude/tasks/LINK'));
  writeFileSync(path.join(esc, 'lnk.png'), PNG);
  writeFileSync(path.join(esc, 'lnk.1568.jpg'), PH);
  const s3 = viewMedia({ path: path.join(proj, '.claude/tasks/LINK/lnk.png'), allowed_out: path.join(proj, '.claude/tasks/LINK/lnk.1568.jpg'), scratch: true }, phBin);
  eq('Cv18-scratch-symlink-escape', [s3.reason, existsSync(path.join(esc, 'lnk.1568.jpg'))], ['not-scratch', false]);
  // A worktree whose .claude/tasks links to the main checkout's: the resolved main-checkout path is scratch.
  const mainAtt = path.join(T, 'main', '.claude', 'tasks', 'T9', 'tmp', 'attachments');
  mkdirSync(mainAtt, { recursive: true });
  mkdirSync(path.join(T, 'wt', '.claude'), { recursive: true });
  symlinkSync(path.join(T, 'main', '.claude', 'tasks'), path.join(T, 'wt', '.claude', 'tasks'));
  writeFileSync(path.join(mainAtt, 'wt.png'), PNG);
  const s4 = viewMedia({ path: path.join(mainAtt, 'wt.png'), allowed_out: path.join(mainAtt, 'wt.1568.jpg'), scratch: true, root: path.join(T, 'wt'), cwd: path.join(T, 'wt') }, phBin);
  eq('Cv18-scratch-worktree-linked-tasks', [s4.decision, readFileSync(path.join(mainAtt, 'wt.1568.jpg'), 'utf8')], ['compressed', 'IMG']);
  // A worktree screenshot under base's .claude/tmp/<work-id>/: scratch, written with no host Write.
  const wtTmp = path.join(T, 'wt', '.claude', 'tmp', 'ELC-1754');
  mkdirSync(wtTmp, { recursive: true });
  writeFileSync(path.join(wtTmp, 'pdp.png'), PNG);
  const s5 = viewMedia({ path: path.join(wtTmp, 'pdp.png'), allowed_out: path.join(wtTmp, 'pdp.1568.jpg'), scratch: true, root: path.join(T, 'wt'), cwd: path.join(T, 'wt') }, phBin);
  eq('Cv18-scratch-worktree-claude-tmp', [s5.decision, readFileSync(path.join(wtTmp, 'pdp.1568.jpg'), 'utf8')], ['compressed', 'IMG']);
  const tmpEsc = path.join(T, 'wt', '.claude', 'tmp', 'OUT');
  symlinkSync(esc, tmpEsc);
  writeFileSync(path.join(esc, 'lnk.1568.jpg'), PH);
  const s6 = viewMedia({ path: path.join(tmpEsc, 'lnk.png'), allowed_out: path.join(tmpEsc, 'lnk.1568.jpg'), scratch: true, root: path.join(T, 'wt'), cwd: path.join(T, 'wt') }, phBin);
  eq('Cv18-scratch-tmp-symlink-escape', [s6.reason, existsSync(path.join(esc, 'lnk.1568.jpg'))], ['not-scratch', false]);
}

// C-csv — a delimited table on every channel the csv engine serves; its re-run is already slim.
{
  const T = newT();
  const csv = spawnSync('node', [path.join(ROOT, 'plugins/slim/evals/_shared/make-products-csv.cjs')], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).stdout;
  const tsv = readFileSync(path.join(FIX, 'inventory.tsv'), 'utf8');
  const b = call('Ccsv1', T, chEnv(T, 'bash', 'Bash', { command: 'cat exports/products.csv' }, BASH(csv)));
  const out = String((b.result || {}).stdout);
  eq('Ccsv1-bash', [b.decision, b.record.engine, out.startsWith('<<slim-csv>> 12,480 rows × 14 cols · delimiter , ·')], ['compressed', 'csv', true]);
  check('Ccsv1-spill', !!handleOf(out) && handleOf(out).endsWith('.txt') && readFileSync(handleOf(out), 'utf8') === csv, handleOf(out));
  eq('Ccsv1-figure', figureOf(out), bytes(out));
  eq('Ccsv2-rerun', call('Ccsv2', T, chEnv(T, 'bash', 'Bash', { command: 'cat exports/products.csv' }, BASH(out))).reason, 'already-slim');
  const fp = path.join(T, 'stock.tsv');
  writeFileSync(fp, tsv);
  const readRec = (content) => ({ type: 'text', file: { filePath: fp, content, numLines: content.split('\n').length, startLine: 1, totalLines: content.split('\n').length } });
  const r = call('Ccsv3', T, chEnv(T, 'read', 'Read', { file_path: fp }, readRec(tsv)));
  eq('Ccsv3-read', [r.decision, r.record.engine, String(((r.result || {}).file || {}).content).startsWith('<<slim-csv>> 640 rows × 8 cols · delimiter tab')], ['compressed', 'csv', true]);
  eq('Ccsv4-read-prose-csv', call('Ccsv4', T, chEnv(T, 'read', 'Read', { file_path: fp }, readRec('a line of prose\n'.repeat(3000)))).reason, 'read-guard');
  const m = call('Ccsv5', T, envelope(T, [{ type: 'text', text: tsv }]));
  eq('Ccsv5-mcp', [m.decision, m.record.engine, String(((m.result || [])[0] || {}).text).startsWith('<<slim-csv>> 640 rows')], ['compressed', 'csv', true]);
  const wf = { bytes: bytes(tsv), code: 200, codeText: 'OK', result: tsv, durationMs: 9, url: 'https://shop.example/stock.tsv' };
  const w = call('Ccsv6', T, chEnv(T, 'webfetch', 'WebFetch', { url: wf.url, prompt: 'raw' }, wf));
  eq('Ccsv6-webfetch', [w.decision, w.record.engine], ['compressed', 'csv']);
  const framed = `Called the Read tool with the following input: ${JSON.stringify({ file_path: fp })}\nResult of calling the Read tool: ` +
    tsv.split('\n').map((l, i) => `${String(i + 1).padStart(6)}→${l}`).join('\n');
  const a = call('Ccsv7', T, chEnv(T, 'attachment', 'Attachment', { type: 'file', origin: 'engine', shape: 'numbered', path: fp }, { text: framed }));
  eq('Ccsv7-attachment', [a.decision, a.record.engine], ['compressed', 'csv']);
  // The view reply has no full= handle: the footer names the file the model viewed or the original: line.
  old(fp);
  const view = (req) => JSON.parse(spawn(T, JSON.stringify({ v: 1, root: T, cwd: T, session_id: 's1', ...req }), { args: ['--view'] }).stdout);
  const footer = 'lookup({ path: <the original: its full= or original: path, or the file you viewed>, question })';
  const vp = view({ path: fp });
  eq('Ccsv8-view-path', [vp.decision, vp.engine, vp.text.includes('<<full='), vp.text.trimEnd().endsWith(footer)], ['compressed', 'csv', false, true]);
  const vc = view({ text: tsv, command: 'cat stock.tsv' });
  check('Ccsv9-view-command-original', vc.engine === 'csv' && vc.text.trimEnd().endsWith(footer) && !!vc.original && readFileSync(vc.original, 'utf8') === tsv, String(vc.original));
}

// S13 last: every line any row above wrote.
{
  const seen = new Set();
  let n = 0;
  const bad = [];
  for (const dir of LOG_DIRS) {
    if (seen.has(dir)) continue;
    seen.add(dir);
    for (const l of logLines(dir)) {
      if (l.tool === 't' || l.tool === 'Glob') continue; // S14's line without src; Cl1's retired channel
      n++;
      const keys = Object.keys(l).filter((k) => !['ts', 'project', 'lvl'].includes(k));
      if (keys[0] !== 'src' || keys[1] !== 'channel' || l.src !== 'slim' || !CHANNELS.includes(l.channel)) bad.push(JSON.stringify(l).slice(0, 160));
    }
  }
  check('S13-provenance', n > 20 && bad.length === 0, `${n} lines, bad: ${bad.slice(0, 3).join(' | ')}`);
}

for (const T of TEMPS) rmSync(T, { recursive: true, force: true });
console.log(`slim fixtures: ${pass} passed, ${fail} failed`);
if (fail) { console.log(failures.join('\n')); process.exitCode = 1; }
