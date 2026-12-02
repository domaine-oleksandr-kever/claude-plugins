#!/usr/bin/env node
/*
 * doctor.cjs — base's static install checks: what a node process can see without a session.
 *
 * No model, no network: files, exec bits, JSON. `/base-doctor` (hooks/mods/doctor.ts) runs it with
 * --json and adds the rows only a session can answer (slim's view tool registered, each MCP server
 * connected). It also runs standalone.
 *
 * Usage:
 *   node doctor.cjs [--project <dir>] [--root <plugin root>] [--home <dir>] [--log-dir <dir>] [--json]
 *     --project  the project whose installs and `.claude/base-tmp` are checked (default: cwd)
 *     --root     the plugin root (default: this script's parent)
 *     --home     the home holding `.claude/` (tests; it also overrides CLAUDE_CONFIG_DIR)
 *     --log-dir  the session's event-log directory (`/base-doctor` passes its own); default: the newest
 *                session directory under DOMAINE_LOG_DIR, else under <home>/.claude/domaine/log
 *     --json     `{ root, rows: [{ status, name, detail }] }` instead of the table
 *
 * Rows: node, platform (Windows only), manifest, hooks, scripts, slim, base-tmp, event-log,
 * copy:<name> (per Domaine plugin with both an install record and a claude.ai-synced copy: which one this
 * session loaded (the held cache dir, else the start line) and whether it is not the install or the synced one is older: WARN; base run from
 * the claude.ai account copy the desktop app loads: its version against the install, older: WARN), cache (only when the plugin cache holds a Domaine version no install record names: WARN), delegate (the
 * edit-delegation model and why; SKIP when BASE_EDIT_MODEL=0), switches (only when a BASE_* switch holds a value outside its README domain: WARN),
 * zsh-glob (only when the login shell is zsh: WARN when no .zshenv/.zshrc under ZDOTDIR or home turns nomatch off). Every row is one
 * PASS / FAIL / SKIP / WARN line; the exit code is 1 if and only if a row FAILed. It reads
 * BASE_TMP_TTL (the age the session sweep removes base-tmp files at), DOMAINE_LOG_DIR and every BASE_*
 * switch. It only reports, never repairs.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');
const { baseTmpStats, parseTtl, SCRATCH_ROOT_REL, DEFAULT_TTL_HOURS } = require('./scratch-hygiene.cjs');
const { parseTimeout, DEFAULT_TIMEOUT_S } = require('./shopify-validate.cjs');
const { editDelegation, whyText, parseOverride } = require('./edit-delegation.cjs');
const { accountCopy, sessionPids, heldVersions, loadedVersion, startVersion } = require('../hooks/conventions.cjs');

const MIN_NODE_MAJOR = 18;
// Plugin names the engine refuses to load a hooks module for (validate still passes).
const ENGINE_RESERVED = ['core', 'engine'];
const SLIM_INSTALL = 'claude plugin install slim@domaine';

const rows = [];
const report = (status, name, detail) => rows.push({ status, name, detail });
const pass = (n, d) => report('PASS', n, d);
const fail = (n, d) => report('FAIL', n, d);
const skip = (n, d) => report('SKIP', n, d);
const warn = (n, d) => report('WARN', n, d);

function out(line) {
  try {
    process.stdout.write(line + '\n');
  } catch (_) {}
}

const USAGE = 'usage: doctor.cjs [--project <dir>] [--root <plugin root>] [--home <dir>] [--log-dir <dir>] [--json]\n';

function usage(msg) {
  if (!msg) {
    process.stdout.write(USAGE);
    process.exit(0);
  }
  process.stderr.write('doctor: ' + msg + '\n' + USAGE);
  process.exit(2);
}

function parseArgs(argv) {
  const opts = { root: null, home: null, project: null, 'log-dir': null, json: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--help' || a === '-h') usage('');
    else if (a === '--json') opts.json = true;
    else if (a === '--root' || a === '--home' || a === '--project' || a === '--log-dir') {
      const v = argv[++i];
      if (!v || v.startsWith('--')) usage(a + ' needs a value');
      opts[a.slice(2)] = v;
    } else usage('unknown argument ' + a);
  }
  return opts;
}

function readJson(file) {
  try {
    const v = JSON.parse(fs.readFileSync(file, 'utf8'));
    return v && typeof v === 'object' && !Array.isArray(v) ? v : null;
  } catch (_) {
    return null;
  }
}

function checkNode() {
  const major = Number(process.versions.node.split('.')[0]);
  const detail = 'node ' + process.versions.node + ' (>= ' + MIN_NODE_MAJOR + ' required)';
  if (Number.isFinite(major) && major >= MIN_NODE_MAJOR) pass('node', detail);
  else fail('node', detail);
}

// Windows has no POSIX shell for the fetchers and the git-hooks guard: one verdict, not one per script.
function checkPlatform() {
  if (process.platform !== 'win32') return;
  fail('platform', 'native Windows is unsupported — the scripts and the git-hooks guard need bash, git and curl: run Claude Code inside WSL');
}

function checkManifest(pluginRoot) {
  const rel = '.claude-plugin/plugin.json';
  let raw;
  try {
    raw = fs.readFileSync(path.join(pluginRoot, rel), 'utf8');
  } catch (e) {
    fail('manifest', rel + (e.code === 'ENOENT' ? ' missing — this is not a plugin root' : ' unreadable: ' + e.message));
    return;
  }
  let data;
  try {
    data = JSON.parse(raw);
  } catch (e) {
    fail('manifest', rel + ' invalid JSON: ' + e.message);
    return;
  }
  if (!data || typeof data !== 'object' || typeof data.version !== 'string' || !data.version) {
    fail('manifest', rel + ' has no "version" string');
    return;
  }
  if (ENGINE_RESERVED.includes(data.name)) {
    fail('manifest', rel + ' name "' + data.name + '" is the engine\'s own chain member: the hooks module never loads, so no guard, convention or command runs — rename the plugin');
    return;
  }
  const deps = Array.isArray(data.dependencies) ? data.dependencies : [];
  if (!deps.includes('slim')) {
    fail('manifest', rel + ' version ' + data.version + ' does not declare slim in "dependencies"');
    return;
  }
  pass('manifest', (data.name || 'plugin') + ' ' + data.version + ', depends on slim');
}

// The hooks module the engine loads (hooks/hooks.json's `modules`, each a file under hooks/) and its classic command hooks.
function checkHooks(pluginRoot) {
  const file = path.join(pluginRoot, 'hooks', 'hooks.json');
  const data = readJson(file);
  if (!data) {
    fail('hooks', 'hooks/hooks.json missing or not a JSON object');
    return;
  }
  const mods = Array.isArray(data.modules) ? data.modules : [];
  if (!mods.length) {
    fail('hooks', 'hooks/hooks.json lists no modules');
    return;
  }
  const missing = mods.filter((m) => typeof m !== 'string' || !fs.existsSync(path.join(pluginRoot, 'hooks', m)));
  if (missing.length) {
    fail('hooks', 'module(s) missing: ' + missing.map(String).join(', '));
    return;
  }
  // Each ${CLAUDE_PLUGIN_ROOT} path of a command hook must exist under the root.
  const events = [];
  const scripts = new Set();
  for (const [event, groups] of Object.entries(data.hooks && typeof data.hooks === 'object' ? data.hooks : {})) {
    let n = 0;
    for (const g of Array.isArray(groups) ? groups : []) {
      for (const h of g && Array.isArray(g.hooks) ? g.hooks : []) {
        if (!h || typeof h.command !== 'string') continue;
        n++;
        for (const m of h.command.matchAll(/\$\{CLAUDE_PLUGIN_ROOT\}\/([^"'\s]+)/g)) scripts.add(m[1]);
      }
    }
    if (n) events.push(n > 1 ? event + ' ×' + n : event);
  }
  const absent = [...scripts].filter((rel) => !fs.existsSync(path.join(pluginRoot, rel)));
  if (absent.length) {
    fail('hooks', 'command hook script missing: ' + absent.join(', '));
    return;
  }
  pass('hooks', mods.length + ' module(s): ' + mods.join(', ') + (events.length ? '; command hooks: ' + events.join(', ') : ''));
}

// The agents and skills run the fetchers by path, so each needs its exec bit; `_common.sh` is sourced.
function checkScripts(pluginRoot) {
  const dir = path.join(pluginRoot, 'scripts');
  let names;
  try {
    names = fs.readdirSync(dir).filter((n) => n.endsWith('.sh') && !n.startsWith('_')).sort();
  } catch (e) {
    fail('scripts', 'scripts/ unreadable: ' + e.message);
    return;
  }
  if (process.platform === 'win32') {
    skip('scripts', 'no exec bits on Windows — see the platform row');
    return;
  }
  const offenders = names.filter((n) => {
    try {
      return !(fs.statSync(path.join(dir, n)).mode & 0o111);
    } catch (_) {
      return true;
    }
  });
  if (offenders.length) fail('scripts', offenders.join(', ') + ' not executable — chmod +x');
  else pass('scripts', names.length + ' shell script(s) executable');
}

/** User settings, then the project's shared and local settings: the later file wins per key. */
function enabledPlugins(claudeDir, projectDir) {
  const merged = {};
  for (const f of [
    path.join(claudeDir, 'settings.json'),
    path.join(projectDir, '.claude', 'settings.json'),
    path.join(projectDir, '.claude', 'settings.local.json'),
  ]) {
    const s = readJson(f);
    if (s && s.enabledPlugins && typeof s.enabledPlugins === 'object') Object.assign(merged, s.enabledPlugins);
  }
  return merged;
}

/**
 * The install record of `<name>@<marketplace>` this project would load (user scope or this project), or null.
 * Enabled means its settings key is `true`: Claude Code never loads a plugin whose key is absent.
 */
function recordedPlugin(name, claudeDir, projectDir, enabled) {
  const record = readJson(path.join(claudeDir, 'plugins', 'installed_plugins.json'));
  const plugins = record && record.plugins && typeof record.plugins === 'object' ? record.plugins : {};
  let disabled = null;
  for (const [key, entries] of Object.entries(plugins)) {
    if (key.split('@')[0] !== name || !Array.isArray(entries)) continue;
    const entry = entries.find((e) => e && (e.scope === 'user' || (e.projectPath && path.resolve(e.projectPath) === projectDir)));
    if (!entry) continue;
    const found = { key, version: String(entry.version || '?'), installPath: typeof entry.installPath === 'string' ? entry.installPath : null };
    if (enabled[key] !== true) {
      disabled = found;
      continue;
    }
    return { ...found, disabled: false };
  }
  return disabled ? { ...disabled, disabled: true } : null;
}

/** The install this project would load, else the synced copy, or null. */
function installedPlugin(name, claudeDir, projectDir, enabled) {
  return recordedPlugin(name, claudeDir, projectDir, enabled) || syncedPlugin(name, claudeDir, enabled);
}

/**
 * The claude.ai-account copy of `<name>` (`<name>@synced`): `plugins/synced/<account>/<name>[~g<N>]/` (the highest
 * generation; the account a `.bucket-<account>` marker names first), with no install record; it loads unless its
 * settings key is `false`.
 */
function syncedPlugin(name, claudeDir, enabled) {
  const root = path.join(claudeDir, 'plugins', 'synced');
  let entries = [];
  try { entries = fs.readdirSync(root); } catch { return null; }
  const accounts = entries.filter((a) => !a.startsWith('.'));
  const marked = accounts.filter((a) => entries.includes('.bucket-' + a));
  for (const account of [...marked, ...accounts.filter((a) => !marked.includes(a))]) {
    let dirs = [];
    try { dirs = fs.readdirSync(path.join(root, account)); } catch { continue; }
    let best = null;
    for (const d of dirs) {
      const gen = d === name ? 0 : d.startsWith(name + '~g') && /^\d+$/.test(d.slice(name.length + 2)) ? Number(d.slice(name.length + 2)) : -1;
      if (gen < 0 || (best && best.gen >= gen)) continue;
      const dir = path.resolve(root, account, d);
      const manifest = readJson(path.join(dir, '.claude-plugin', 'plugin.json'));
      if (manifest) best = { gen, dir, version: String(manifest.version || '?') };
    }
    if (best) {
      const key = name + '@synced';
      return { key, version: best.version, installPath: best.dir, disabled: enabled[key] === false };
    }
  }
  return null;
}

function checkSlim(claudeDir, projectDir, enabled) {
  const slim = installedPlugin('slim', claudeDir, projectDir, enabled);
  if (!slim) fail('slim', 'not installed — base reads large results through it and refuses its readers without it: ' + SLIM_INSTALL);
  else if (slim.disabled) fail('slim', slim.key + ' ' + slim.version + ' is installed but disabled — enable it in /plugin');
  else pass('slim', slim.key + ' ' + slim.version + ' installed and enabled');
}

function kb(bytes) {
  return bytes < 1024 ? bytes + ' B' : bytes < 1048576 ? (bytes / 1024).toFixed(1) + ' KB' : (bytes / 1048576).toFixed(1) + ' MB';
}

function checkCoreTmp(projectDir) {
  const ttl = parseTtl(process.env.BASE_TMP_TTL);
  const st = baseTmpStats(projectDir, ttl);
  if (!st.present) {
    pass('base-tmp', SCRATCH_ROOT_REL + ' absent — nothing written there yet');
    return;
  }
  let detail = SCRATCH_ROOT_REL + ': ' + st.files + ' file(s), ' + kb(st.bytes);
  if (ttl > 0 && st.stale) detail += '; ' + st.stale + ' older than ' + ttl + ' h (the next session sweeps them)';
  if (ttl === 0) detail += '; the sweep is off (BASE_TMP_TTL=0)';
  const ci = spawnSync('git', ['check-ignore', '-q', SCRATCH_ROOT_REL], { cwd: projectDir, stdio: 'ignore', timeout: 2000 });
  if (ci.status === 1) {
    warn('base-tmp', detail + '; not ignored by git — the next guarded write or session sweep adds it to .git/info/exclude');
    return;
  }
  pass('base-tmp', detail + (ci.status === 0 ? '; ignored by git' : ''));
}

/** The session directory under `root` whose newest file is the newest, or null; a link is never followed. */
function newestSessionDir(root) {
  let best = null;
  let bestMs = -1;
  let names;
  try {
    names = fs.readdirSync(root);
  } catch (_) {
    return null;
  }
  for (const n of names) {
    const dir = path.join(root, n);
    try {
      const st = fs.lstatSync(dir);
      if (!st.isDirectory()) continue;
      let ms = st.mtimeMs;
      for (const f of fs.readdirSync(dir)) ms = Math.max(ms, fs.lstatSync(path.join(dir, f)).mtimeMs);
      if (ms > bestMs) {
        best = dir;
        bestMs = ms;
      }
    } catch (_) {}
  }
  return best;
}

/** `<name> <n> line(s), newest <ts>` for one `<plugin>.jsonl`: the last line is the newest. */
function jsonlSummary(file) {
  const lines = fs.readFileSync(file, 'utf8').split('\n').filter((l) => l.trim());
  let ts = 'none';
  if (lines.length) {
    try {
      ts = String(JSON.parse(lines[lines.length - 1]).ts || '?');
    } catch (_) {
      ts = 'unreadable';
    }
  }
  return path.basename(file) + ' ' + lines.length + ' line(s), newest ' + ts;
}

// Each plugin (base, band, slim) writes `<dir>/<plugin>.jsonl` for the session; base sweeps directories past 7 days.
/** `--log-dir`, else the newest session directory under DOMAINE_LOG_DIR or <home>/.claude/domaine/log (`dir` null when none). */
function sessionLogDir(logDir, homeDir) {
  if (logDir) return { dir: path.resolve(logDir), root: null };
  const override = (process.env.DOMAINE_LOG_DIR || '').trim();
  const root = path.isAbsolute(override) ? override : path.join(homeDir, '.claude', 'domaine', 'log');
  return { dir: newestSessionDir(root), root };
}

function checkEventLog({ dir, root }) {
  if (!dir) {
    pass('event-log', root + ': no session directory yet');
    return;
  }
  const off = process.env.BASE_EVENT_LOG === '0' ? "; base's is off (BASE_EVENT_LOG=0)" : '';
  let names;
  try {
    names = fs.readdirSync(dir).filter((n) => n.endsWith('.jsonl')).sort();
  } catch (e) {
    // A /clear's new session has no directory until its first line: nothing failed yet.
    if (e.code === 'ENOENT') {
      pass('event-log', dir + ': no line yet this session' + off);
      return;
    }
    names = [];
  }
  if (!names.length) {
    (off ? pass : warn)('event-log', dir + ': no event log written' + (off || ' — every write failed (base toasts the reason)'));
    return;
  }
  const parts = [];
  for (const n of names) {
    try {
      parts.push(jsonlSummary(path.join(dir, n)));
    } catch (e) {
      parts.push(n + ' unreadable: ' + e.message);
    }
  }
  pass('event-log', dir + ': ' + parts.join('; '));
}

const versionKey = (v) => v.split(/[.+-]/).map((p) => (/^\d+$/.test(p) ? p.padStart(6, '0') : p)).join('.');

const inUse = (dir) => {
  try {
    return fs.readdirSync(path.join(dir, '.in_use')).some((p) => {
      if (!/^\d+$/.test(p)) return false;
      try {
        process.kill(Number(p), 0);
        return true;
      } catch (_) {
        return false;
      }
    });
  } catch (_) {
    return false;
  }
};

// Every version Claude Code installed stays under cache/domaine/<name>/: a search over the cache finds a stale script there.
function checkCache(claudeDir) {
  const record = readJson(path.join(claudeDir, 'plugins', 'installed_plugins.json'));
  const cache = path.join(claudeDir, 'plugins', 'cache', 'domaine');
  const keep = new Map();
  for (const [key, entries] of Object.entries((record && record.plugins) || {})) {
    const at = key.lastIndexOf('@');
    if (at < 1 || key.slice(at + 1) !== 'domaine' || !Array.isArray(entries)) continue;
    const set = keep.get(key.slice(0, at)) || new Set();
    for (const e of entries) {
      if (e && typeof e.installPath === 'string' && e.installPath) set.add(path.basename(e.installPath));
      else if (e && typeof e.version === 'string') set.add(e.version);
    }
    keep.set(key.slice(0, at), set);
  }
  const parts = [];
  for (const [name, set] of [...keep].sort()) {
    let dirs = [];
    try {
      dirs = fs.readdirSync(path.join(cache, name), { withFileTypes: true }).filter((d) => d.isDirectory() && !d.name.startsWith('.')).map((d) => d.name);
    } catch (_) {}
    // install.sh --prune-cache's own rules: a plugin with no recorded version on disk is left alone,
    // and so is a version a running session holds (.in_use/<live pid>).
    if (!dirs.some((v) => set.has(v))) continue;
    const stale = dirs.filter((v) => !set.has(v) && !inUse(path.join(cache, name, v)));
    if (stale.length) parts.push(name + ' ' + stale.sort((a, b) => (versionKey(a) < versionKey(b) ? -1 : 1)).join(', '));
  }
  if (parts.length) warn('cache', 'stale versions in ' + cache + ': ' + parts.join('; ') + ' — scripts/install.sh --prune-cache in the plugins checkout removes them');
}

const DOMAINE = ['slim', 'band', 'base', 'fe', 'be', 'qa', 'pm'];

/**
 * One `copy:<name>` row per Domaine plugin with both an install record and a claude.ai-synced copy: which one this
 * session loaded (base: its own root; the others: the cache version dir this session's Claude Code holds, else their
 * start line in the session log, the hook's versions-line rule) and how the versions compare. A held copy other than the
 * install WARNs (the session started before the update: restart it); a synced copy older than the install WARNs, as a
 * session that loads it (the desktop app, a cloud session) runs the older build; any other pair PASSes. base run from the
 * claude.ai account copy the desktop app loads (`accountCopy` rpm) gets its copy:base row from that root and the install
 * alone: WARN when the copy is older, else PASS.
 */
function checkCopies(pluginRoot, claudeDir, projectDir, enabled, logDir) {
  const kind = accountCopy(pluginRoot);
  const ownRoot = kind === 'synced';
  const own = (readJson(path.join(pluginRoot, '.claude-plugin', 'plugin.json')) || {}).version;
  const pids = sessionPids(pluginRoot);
  for (const name of DOMAINE) {
    const inst = recordedPlugin(name, claudeDir, projectDir, enabled);
    if (name === 'base' && kind === 'rpm') {
      if (!inst || typeof own !== 'string' || !own) continue;
      const head = 'this session loaded the claude.ai account copy ' + own + ' that the Claude desktop app loads (' + pluginRoot + '); install ' +
        inst.key + ' ' + inst.version + (inst.installPath ? ' (' + inst.installPath + ')' : '');
      if (versionKey(own) < versionKey(inst.version)) {
        warn('copy:base', head + ': the account copy is older and does not follow marketplace updates — re-upload base ' + inst.version + ' in claude.ai or remove the plugin there');
      } else pass('copy:base', head + (own === inst.version ? ': the same version' : ': the account copy is newer'));
      continue;
    }
    const sync = syncedPlugin(name, claudeDir, enabled);
    if (!inst || !sync) continue;
    const at = (p) => (p ? ' (' + p + ')' : '');
    const both = 'install ' + inst.key + ' ' + inst.version + at(inst.installPath) + ', synced ' + sync.key + ' ' + sync.version + at(sync.installPath);
    if (sync.disabled) {
      pass('copy:' + name, both + '; the synced copy is off ("' + sync.key + '": false)');
      continue;
    }
    const held = name === 'base' && ownRoot ? [] : heldVersions(inst.installPath, pids);
    const v = name === 'base' ? (typeof own === 'string' ? own : null) : loadedVersion(held, logDir ? startVersion(logDir, name) : null);
    const marker = held.includes(v) ? ' (its .in_use marker)' : '';
    if (marker && v !== inst.version) {
      warn('copy:' + name, 'this session runs ' + name + ' ' + v + marker + ', ' + (versionKey(v) < versionKey(inst.version) ? 'older than' : 'not') +
        ' the install ' + inst.version + '; ' + both + ' — restart the session to load ' + inst.version);
      continue;
    }
    const loaded = name === 'base' && ownRoot ? 'synced'
      : v === null ? null
      : inst.version === sync.version ? (v === inst.version ? 'both' : 'other')
      : name !== 'base' && v === sync.version ? 'synced' : v === inst.version ? 'install' : 'other';
    const head = loaded === 'synced' ? 'this session loaded the synced copy ' + sync.version
      : loaded === 'install' ? 'this session loaded the install ' + inst.version + marker
      : loaded === 'both' ? 'this session loaded ' + name + ' ' + v + marker
      : loaded === 'other' ? 'this session loaded ' + name + ' ' + v + ', neither copy (a --plugin-dir load?)'
      : 'no start line from ' + name + ' in ' + (logDir || 'a session log') + ': the loaded copy is unknown';
    if (inst.version === sync.version) {
      pass('copy:' + name, head + '; ' + both + ': the same version');
      continue;
    }
    const older = versionKey(sync.version) < versionKey(inst.version);
    if (!older) {
      pass('copy:' + name, head + '; ' + both + ': the synced copy is newer');
      continue;
    }
    const who = loaded === 'synced' ? 'this session runs it' : 'a session that loads it (the desktop app, a claude.ai cloud session) runs it';
    warn('copy:' + name, head + '; ' + both + ': the synced copy is older and ' + who + ' — re-sync ' + name +
      ' from claude.ai (upload the ' + inst.version + ' build) or turn it off with "' + sync.key + '": false in settings.json enabledPlugins');
  }
}

// The edit-delegation model the SessionStart hook announces (hooks/conventions.cjs asks the same function).
function checkDelegation(homeDir, configDir, pluginRoot) {
  const d = editDelegation({ env: process.env, home: homeDir, configDir, root: pluginRoot });
  if (!d.model) skip('delegate', 'edit delegation: off (BASE_EDIT_MODEL=0)');
  else pass('delegate', 'edit delegation: ' + d.model + ' (' + whyText(d) + ')');
}

// Read as `=== '0'`, untrimmed: any other value is on.
const ON_OFF = ['BASE_AUTOSAVE', 'BASE_CLIPBOARD', 'BASE_EVENT_LOG', 'BASE_GUARD', 'BASE_LEAN', 'BASE_SCRATCH_GUARD', 'BASE_SHOPIFY_VALIDATE', 'BASE_STE'];

// Every reader degrades a value outside its domain to the default without a word; this row is the word.
function checkSwitches(env) {
  const shown = (k) => k + '=' + JSON.stringify(String(env[k]).slice(0, 40));
  const bad = [];
  for (const k of ON_OFF) {
    if (env[k] !== undefined && !['', '0', '1'].includes(env[k])) bad.push(shown(k) + ' is read as on — only 0 turns it off');
  }
  const src = (env.BASE_FIGMA_SOURCE || '').trim();
  if (!['', 'auto', 'mcp', 'rest'].includes(src)) bad.push(shown('BASE_FIGMA_SOURCE') + ' is read as auto — auto, mcp or rest');
  const ttl = (env.BASE_TMP_TTL || '').trim();
  if (ttl && parseTtl(ttl) !== Number(ttl)) bad.push(shown('BASE_TMP_TTL') + ' is read as ' + DEFAULT_TTL_HOURS + ' — hours, 0 or more');
  const svt = env.BASE_SHOPIFY_VALIDATE_TIMEOUT;
  if (svt && parseTimeout(svt) === null) bad.push(shown('BASE_SHOPIFY_VALIDATE_TIMEOUT') + ' is read as ' + DEFAULT_TIMEOUT_S + ' — seconds, 1-600');
  for (const k of ['BASE_BROWSER_HEADED', 'BASE_DOGFOOD', 'BASE_SESSION_TITLE']) {
    if (env[k] !== undefined && !['', '0', '1'].includes(env[k])) bad.push(shown(k) + ' is read as off — only 1 turns it on');
  }
  const repo = (env.BASE_DOGFOOD_REPO || '').trim();
  if (repo && !/^[\w.-]+\/[\w.-]+$/.test(repo)) bad.push(shown('BASE_DOGFOOD_REPO') + ' is not <owner>/<repo> — plugin_defect files no GitHub issue');
  if (parseOverride(env.BASE_EDIT_MODEL).invalid) bad.push(shown('BASE_EDIT_MODEL') + ' is read as unset — opus, sonnet, haiku or 0');
  if (bad.length) warn('switches', bad.join('; '));
}

/**
 * zsh's nomatch fails a whole Bash tool command on one unmatched glob (`no matches found: --include=*.liquid`); the
 * tool's shell reads .zshenv and .zshrc (ZDOTDIR, exported or set in ~/.zshenv, else home). Never a FAIL: the fix is the user's startup file.
 */
function checkZshGlob(homeDir, env) {
  if (path.basename(env.SHELL || '') !== 'zsh') return;
  let zdot = (env.ZDOTDIR || '').trim();
  try {
    // A ZDOTDIR that ~/.zshenv sets without exporting still moves .zshrc, though the doctor's env never sees it.
    const m = zdot ? null : fs.readFileSync(path.join(homeDir, '.zshenv'), 'utf8').match(/^[ \t]*(?:export[ \t]+)?ZDOTDIR=["']?([^"'\s;#]+)/m);
    if (m) zdot = m[1].replace(/^(?:~|\$HOME|\$\{HOME\})(?=\/|$)/, homeDir);
  } catch (_) {}
  const dirs = [...new Set([zdot, homeDir].filter((d) => d && path.isAbsolute(d)))];
  const files = dirs.flatMap((d) => [path.join(d, '.zshenv'), path.join(d, '.zshrc')]);
  const off = (text) => text.split('\n').some((line) => {
    for (const m of line.replace(/(^|\s)#.*$/, '').matchAll(/(?:^|[;&|\s])(setopt|unsetopt)\s+([^;&|]*)/g)) {
      const opts = m[2].trim().split(/\s+/).map((o) => o.toLowerCase().replace(/_/g, ''));
      if (opts.includes(m[1] === 'setopt' ? 'nonomatch' : 'nomatch')) return true;
    }
    return false;
  });
  const hit = files.find((f) => {
    try {
      return off(fs.readFileSync(f, 'utf8'));
    } catch (_) {
      return false;
    }
  });
  if (hit) pass('zsh-glob', 'nomatch is off in ' + hit);
  else warn('zsh-glob', 'login shell is zsh and no ' + files.join(' / ') + ' turns nomatch off: one unmatched glob (--include=*.liquid) fails the whole Bash tool command — add `setopt nonomatch` to ' + path.join(dirs[0], '.zshrc'));
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const pluginRoot = path.resolve(opts.root || path.join(__dirname, '..'));
  const projectDir = path.resolve(opts.project || process.cwd());
  const homeDir = opts.home ? path.resolve(opts.home) : os.homedir();
  const claudeDir = !opts.home && process.env.CLAUDE_CONFIG_DIR ? path.resolve(process.env.CLAUDE_CONFIG_DIR) : path.join(homeDir, '.claude');
  const enabled = enabledPlugins(claudeDir, projectDir);

  checkNode();
  checkPlatform();
  checkManifest(pluginRoot);
  checkHooks(pluginRoot);
  checkScripts(pluginRoot);
  checkSlim(claudeDir, projectDir, enabled);
  checkCoreTmp(projectDir);
  const log = sessionLogDir(opts['log-dir'], homeDir);
  checkEventLog(log);
  checkCopies(pluginRoot, claudeDir, projectDir, enabled, log.dir);
  checkCache(claudeDir);
  checkDelegation(homeDir, opts.home ? undefined : process.env.CLAUDE_CONFIG_DIR, pluginRoot);
  checkSwitches(process.env);
  checkZshGlob(homeDir, process.env);

  const failed = rows.some((r) => r.status === 'FAIL');
  if (opts.json) {
    out(JSON.stringify({ root: pluginRoot, rows }));
  } else {
    const width = rows.reduce((w, r) => Math.max(w, r.name.length), 0);
    out('base doctor — plugin root: ' + pluginRoot);
    for (const r of rows) out(r.status + '  ' + r.name.padEnd(width) + '  ' + r.detail);
    const counts = { PASS: 0, FAIL: 0, SKIP: 0, WARN: 0 };
    for (const r of rows) counts[r.status]++;
    out('doctor: ' + counts.PASS + ' passed, ' + counts.FAIL + ' failed, ' + counts.SKIP + ' skipped' +
      (counts.WARN ? ', ' + counts.WARN + ' warned' : ''));
  }
  // exitCode, not exit(): a piped stdout write can still be in flight when exit() tears the process down
  process.exitCode = failed ? 1 : 0;
}

module.exports = { recordedPlugin, versionKey };

if (require.main === module) main();
