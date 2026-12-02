#!/usr/bin/env bash
# Reference lint for plugins/base: the checks the one-off fnd → base rewrite ran, kept as a test.
#   a. no fnd / host / old-compressor name survives (exact-line allow-list below);
#   b. every mcp__plugin_<x>_ carries the plugin's own name (read from its plugin.json, so a rename
#      that misses one entry fails), and every mcp__plugin_<name>_<server> names a server in its
#      mcpServers;
#   c. every ${CLAUDE_PLUGIN_ROOT}/…, <plugin root>/… and <base root>/… path exists in plugins/base;
#   d. every <name>:<x> in a markdown file names a base agent or skill;
#   e. every /<name>:<x> names a base skill, and /<name>-progress, /<name>-doctor, /<name>-defects and
#      /<name>-edit-direct are the only hyphen commands;
#   f. no bare /commit, /save-task-context, /report-plugin-issue, /pre-commit-review, /worktree;
#   g. every BASE_* token is a row of plugins/base/README.md → Environment switches;
#   h. every relative markdown link under plugins/base resolves;
#   i. every agents/<name>.md opens with frontmatter whose `name:` is <name> and carries a
#      `description:` — the spawn name base:<name> is that field;
#   k. no Jira/Confluence/Notion write tool a reader or the writer must not call is reachable under
#      the plugin's own prefix, resolved as the engine does (disallowedTools first, then the tools
#      allowlist), nor a server of base's it does not use, nor Edit, NotebookEdit, Agent, Task or a
#      built-in its role leaves out; under any other server name the MCP guard
#      (hooks/mods/guards/mcp.ts) refuses the writes and the servers out of the agent's scope;
#  k2. that guard holds both write lists (JIRA_WRITES, NOTION_WRITES), which rule k reads from it;
#   p. every agent reaches base's dogfood tool mcp__base__plugin_defect (a tools allowlist names it), so
#      a subagent can report a plugin defect;
#   j. each reader (jira-, doc-, figma-reader) names the files a real slim handle points at, the
#      list base's shared untrusted-content section leaves out;
#   m. figma-reader stops calling the Figma MCP after its per-seat tool call limit and writes the
#      fixed `variable names unavailable` tokens line instead of hunting names off the node;
#   t. the team plugins base's shared text names (every plugins/<p> whose manifest `dependencies` is
#      exactly ["base"]): every <p root>/… path exists in plugins/<p>, every /<p>:<x> names a skill
#      of p, every <p>:<x> in a markdown file an agent or skill of p; a /<x>:<y> or <x root>/… whose
#      <x> is no team plugin (and no generic placeholder such as <project root>) is flagged.
# The same checker runs against a planted fixture first, so a rule that stopped firing fails here.
# Exit 0 = all green.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NODE_BIN="$(command -v node || true)"
[ -n "$NODE_BIN" ] || { echo "base-refs-lint: node not found"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0; failures=""
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); failures="${failures}  [$1] $2
"; }

# The universal skills base ships (§11 decision 6, §11.5 item 2): a /base:<name> outside this set is
# a reference to a skill base does not have.
BASE_SKILL_SET="commit save-task-context report-plugin-issue pre-commit-review worktree"

LINT="$TMP/lint.cjs"
cat > "$LINT" <<'JS'
'use strict';
const fs = require('fs');
const path = require('path');
const [dir, skillSet, teamDirs] = process.argv.slice(2);
const out = [];
const bad = (rule, where, what) => out.push(`${rule}\t${where}\t${what}`);

const ALLOW = new Set([]);

const files = [];
const walk = (d) => {
  for (const n of fs.readdirSync(d).sort()) {
    const p = path.join(d, n);
    const rel = path.relative(dir, p);
    if (rel === path.join('.claude-plugin', 'types')) continue;
    const st = fs.lstatSync(p);
    if (st.isDirectory()) walk(p);
    else if (st.isFile()) files.push(p);
  }
};
walk(dir);
const text = (p) => { try { const b = fs.readFileSync(p); return b.includes(0) ? null : b.toString('utf8'); } catch { return null; } };

let manifest = {};
try { manifest = JSON.parse(fs.readFileSync(path.join(dir, '.claude-plugin', 'plugin.json'), 'utf8')); } catch {}
const servers = new Set(Object.keys(manifest.mcpServers || {}));
const NAME = typeof manifest.name === 'string' && /^[a-z0-9][a-z0-9-]*$/.test(manifest.name) ? manifest.name : '';
if (!NAME) bad('b', path.join('.claude-plugin', 'plugin.json'), 'name');
const esc = (s) => s.replace(/[-]/g, '\\-');
const PFX = `mcp__plugin_${NAME}_`;
const OWN_SERVER_RE = new RegExp(`mcp__plugin_${esc(NAME)}_([A-Za-z0-9-]+)`, 'g');
const AGENT_REF_RE = new RegExp(`(^|[^\\/A-Za-z0-9_-])${esc(NAME)}:([a-z][a-z0-9-]*)`, 'g');
const SKILL_REF_RE = new RegExp(`\\/${esc(NAME)}:([a-z][a-z0-9-]*)`, 'g');
const HYPHEN_CMD_RE = new RegExp(`(^|[\\s\`(\\[])\\/(${esc(NAME)}-[A-Za-z0-9_-]+)`, 'g');
const agents = new Set(fs.existsSync(path.join(dir, 'agents'))
  ? fs.readdirSync(path.join(dir, 'agents')).filter((n) => n.endsWith('.md')).map((n) => n.slice(0, -3)) : []);
const skillDirs = fs.existsSync(path.join(dir, 'skills'))
  ? fs.readdirSync(path.join(dir, 'skills')).filter((n) => fs.statSync(path.join(dir, 'skills', n)).isDirectory()) : [];
const skills = new Set([...skillSet.split(/\s+/).filter(Boolean), ...skillDirs]);
const COMMANDS = new Set([`${NAME}-progress`, `${NAME}-doctor`, `${NAME}-defects`, `${NAME}-edit-direct`]);

const readme = text(path.join(dir, 'README.md')) || '';
const envSection = (readme.split(/^## Environment switches[ \t]*$/m)[1] || '').split(/^## /m)[0];
const envRows = new Set([...envSection.matchAll(/^\|\s*`(BASE_[A-Z0-9_]+)`/gm)].map((m) => m[1]));

const BANNED = [
  ['plugin_fnd_', /plugin_fnd_/], ['FND_', /FND_/], ['fnd:', /\bfnd:/], ['/fnd', /\/fnd\b/],
  ['fnd-tmp', /fnd-tmp/], ['figma-node-slim', /figma-node-slim/], ['json-slim', /json-slim/],
  ['log-slim', /log-slim/], ['adf-to-md', /adf-to-md/], ['agents-', /\bagents-/], ['.mdc', /\.mdc\b/],
  ['Cursor', /\bCursor\b/], ['Codex', /\bCodex\b/], ['OpenCode', /\bOpenCode\b/],
];
const PATH_RE = /(?:\$\{CLAUDE_PLUGIN_ROOT\}|<plugin root>|<base root>)\/([A-Za-z0-9_.\/-]*)/g;

const listing = (d, sub, pick) => (fs.existsSync(path.join(d, sub)) ? fs.readdirSync(path.join(d, sub)).filter((n) => pick(path.join(d, sub, n), n)) : []);
const TEAMS = new Map();
for (const d of (teamDirs || '').split(/\s+/).filter(Boolean)) {
  let m = {};
  try { m = JSON.parse(fs.readFileSync(path.join(d, '.claude-plugin', 'plugin.json'), 'utf8')); } catch {}
  if (typeof m.name !== 'string' || !/^[a-z0-9][a-z0-9-]*$/.test(m.name) || m.name === NAME) continue;
  TEAMS.set(m.name, {
    dir: d,
    skills: new Set(listing(d, 'skills', (p) => fs.statSync(p).isDirectory())),
    agents: new Set(listing(d, 'agents', (p, n) => n.endsWith('.md')).map((n) => n.slice(0, -3))),
  });
}
const PLACEHOLDER_ROOTS = new Set(['plugin', 'project', 'repo', NAME]);
const TEAM_PATH_RE = /<([a-z][a-z0-9-]*) root>\/([A-Za-z0-9_.\/-]*)/g;
const TEAM_SLASH_RE = /(^|[^A-Za-z0-9_.:\/-])\/([a-z][a-z0-9-]*):([a-z][a-z0-9-]*)/g;
const TEAM_NAMES = [...TEAMS.keys()].map(esc).join('|');
const TEAM_REF_RE = TEAM_NAMES ? new RegExp(`(^|[^\\/A-Za-z0-9_-])(${TEAM_NAMES}):([a-z][a-z0-9-]*)`, 'g') : null;

for (const f of files) {
  const rel = path.relative(dir, f);
  const t = text(f);
  if (t === null) continue;
  const isMd = f.endsWith('.md');
  let fence = false;
  t.split('\n').forEach((line, i) => {
    const at = `${rel}:${i + 1}`;
    if (!ALLOW.has(line.trim())) {
      for (const [name, re] of BANNED) if (re.test(line)) bad('a', at, name);
    }
    for (const m of line.matchAll(/mcp__plugin_([A-Za-z0-9-]+)_/g)) {
      if (m[1] !== NAME) bad('b', at, `mcp__plugin_${m[1]}_`);
    }
    for (const m of line.matchAll(OWN_SERVER_RE)) {
      if (!servers.has(m[1])) bad('b', at, `${PFX}${m[1]}`);
    }
    for (const m of line.matchAll(PATH_RE)) {
      const p = m[1].replace(/[.,:;]+$/, '');
      if (p && !fs.existsSync(path.join(dir, p))) bad('c', at, p);
    }
    if (isMd) {
      for (const m of line.matchAll(AGENT_REF_RE)) {
        if (!agents.has(m[2]) && !skills.has(m[2])) bad('d', at, `${NAME}:${m[2]}`);
      }
    }
    for (const m of line.matchAll(SKILL_REF_RE)) {
      if (!skills.has(m[1])) bad('e', at, `/${NAME}:${m[1]}`);
    }
    for (const m of line.matchAll(HYPHEN_CMD_RE)) {
      if (!COMMANDS.has(m[2])) bad('e', at, `/${m[2]}`);
    }
    for (const m of line.matchAll(TEAM_PATH_RE)) {
      if (PLACEHOLDER_ROOTS.has(m[1])) continue;
      const team = TEAMS.get(m[1]);
      const p = m[2].replace(/[.,:;]+$/, '');
      if (!team) bad('t', at, `<${m[1]} root>`);
      else if (p && !fs.existsSync(path.join(team.dir, p))) bad('t', at, `<${m[1]} root>/${p}`);
    }
    for (const m of line.matchAll(TEAM_SLASH_RE)) {
      if (m[2] === NAME) continue;
      const team = TEAMS.get(m[2]);
      if (!team || !team.skills.has(m[3])) bad('t', at, `/${m[2]}:${m[3]}`);
    }
    if (isMd && TEAM_REF_RE) {
      for (const m of line.matchAll(TEAM_REF_RE)) {
        const { agents: a, skills: s } = TEAMS.get(m[2]);
        if (!a.has(m[3]) && !s.has(m[3])) bad('t', at, `${m[2]}:${m[3]}`);
      }
    }
    for (const m of line.matchAll(/(^|[\s`(\["'])\/(commit|save-task-context|report-plugin-issue|pre-commit-review|worktree)\b/g)) {
      bad('f', at, `/${m[2]}`);
    }
    for (const m of line.matchAll(/\bBASE_[A-Z0-9_]+/g)) {
      if (!envRows.has(m[0])) bad('g', at, m[0]);
    }
    if (isMd) {
      if (/^\s*(```|~~~)/.test(line)) { fence = !fence; return; }
      if (fence) return;
      for (const m of line.replace(/`[^`]*`/g, '').matchAll(/\]\(([^)\s]+)\)/g)) {
        const target = m[1];
        if (/^[a-z][a-z0-9+.-]*:/i.test(target) || target.startsWith('#') || target.startsWith('<')) continue;
        const file = decodeURIComponent(target.split('#')[0]);
        if (file && !fs.existsSync(path.resolve(path.dirname(f), file))) bad('h', at, target);
      }
    }
  });
}
const frontmatter = (a) => (/^---\n([\s\S]*?)\n---\n/.exec(text(path.join(dir, 'agents', `${a}.md`)) || '') || [])[1] || '';
for (const a of agents) {
  const fm = frontmatter(a);
  const name = (/^name:\s*(\S+)\s*$/m.exec(fm) || [])[1];
  if (name !== a) bad('i', `agents/${a}.md`, `name: ${name || '(none)'}`);
  if (!/^description:\s*\S/m.test(fm)) bad('i', `agents/${a}.md`, 'description');
}
const GUARD = path.join('hooks', 'mods', 'guards', 'mcp.ts');
const guardText = text(path.join(dir, GUARD)) || '';
const writesOf = (name) => {
  const m = new RegExp(`export const ${name} = \\[([^\\]]*)\\]`).exec(guardText);
  const list = m ? [...m[1].matchAll(/'([^']+)'/g)].map((x) => x[1]) : [];
  if (!list.length) bad('k2', GUARD, name);
  return list;
};
const JIRA_WRITES = writesOf('JIRA_WRITES');
const NOTION_WRITES = writesOf('NOTION_WRITES');
const WHOLE = '*';
const OFF = { playwright: WHOLE, 'chrome-devtools-mcp': WHOLE, 'shopify-dev-mcp': WHOLE };
const DENY = {
  'jira-reader': { ...OFF, 'figma-dev-mode': WHOLE, atlassian: JIRA_WRITES, 'notion-mcp': NOTION_WRITES },
  'doc-reader': { ...OFF, 'figma-dev-mode': WHOLE, atlassian: JIRA_WRITES, 'notion-mcp': NOTION_WRITES },
  'jira-writer': {
    ...OFF,
    'figma-dev-mode': WHOLE,
    atlassian: JIRA_WRITES.filter((t) => t !== 'editJiraIssue' && t !== 'addOrEditJiraIssueComment'),
    'notion-mcp': NOTION_WRITES,
  },
  'figma-reader': { ...OFF, atlassian: WHOLE, 'notion-mcp': WHOLE },
};
const STD = ['Edit', 'NotebookEdit', 'Agent', 'Task'];
const BUILTIN = {
  'jira-reader': [...STD, 'Skill', 'WebFetch', 'WebSearch'],
  'doc-reader': [...STD, 'Skill'],
  'jira-writer': [...STD, 'Skill', 'Write', 'Glob', 'Grep', 'WebFetch', 'WebSearch'],
  'figma-reader': [...STD, 'WebFetch', 'WebSearch'],
};
const listOf = (fm, key) => {
  const m = new RegExp(`^${key}:[ \\t]*(.*)$`, 'm').exec(fm);
  if (!m) return [];
  let items = m[1].split(',');
  if (!m[1].trim()) {
    items = [];
    for (const l of fm.slice(m.index + m[0].length).split('\n').slice(1)) {
      const li = /^\s*-\s*(.+)$/.exec(l);
      if (!li) break;
      items.push(li[1]);
    }
  }
  return items.map((x) => x.trim().replace(/^["']|["']$/g, '')).filter(Boolean);
};
// The engine's resolution: drop what disallowedTools names (a tool or its whole server), then keep
// what tools names (a tool or its whole server); no tools line keeps everything left.
const names = (list, t) => {
  if (list.includes(t)) return true;
  const [pre, server] = t.split('__');
  return pre === 'mcp' && [`mcp__${server}`, `mcp__${server}__*`, 'mcp__*'].some((x) => list.includes(x));
};
const reachable = (fm, t) => {
  if (names(listOf(fm, 'disallowedTools'), t)) return false;
  const allow = listOf(fm, 'tools');
  return !allow.length || allow.includes('*') || names(allow, t);
};
for (const [a, rule] of Object.entries(DENY)) {
  if (!agents.has(a)) { bad('k', `agents/${a}.md`, `${a} missing`); continue; }
  const fm = frontmatter(a);
  for (const [server, tools] of Object.entries(rule)) {
    const base = `${PFX}${server}`;
    if (tools === WHOLE) { if (reachable(fm, `${base}__any`)) bad('k', `agents/${a}.md`, `${a} ${base}`); continue; }
    for (const t of tools) if (reachable(fm, `${base}__${t}`)) bad('k', `agents/${a}.md`, `${a} ${base}__${t}`);
  }
  for (const t of BUILTIN[a]) if (reachable(fm, t)) bad('k', `agents/${a}.md`, `${a} ${t}`);
}
for (const a of agents) if (!reachable(frontmatter(a), 'mcp__base__plugin_defect')) bad('p', `agents/${a}.md`, `${a} mcp__base__plugin_defect`);
for (const a of ['jira-reader', 'doc-reader', 'figma-reader']) {
  if (!agents.has(a)) continue;
  const body = text(path.join(dir, 'agents', `${a}.md`));
  for (const n of ['slim-mcp-*', 'slim-crush-*', 'slim-jsx-ids-*', 'slim-prompt-*', 'SLIM_DIR', 'tool-results/']) {
    if (!body.includes(n)) bad('j', `agents/${a}.md`, `${a} ${n}`);
  }
}
if (agents.has('figma-reader')) {
  const body = text(path.join(dir, 'agents', 'figma-reader.md'));
  for (const n of ['tool call limit', 'variable names unavailable']) if (!body.includes(n)) bad('m', 'agents/figma-reader.md', n);
}
process.stdout.write(out.join('\n') + (out.length ? '\n' : ''));
JS

run_lint() { "$NODE_BIN" "$LINT" "$1" "$BASE_SKILL_SET" "${2:-}"; }

# ------------------------------------------------------- the checker fires on a planted fixture --
FX="$TMP/fixture"; mkdir -p "$FX/.claude-plugin" "$FX/agents" "$FX/references" "$FX/scripts" "$FX/.claude-plugin/types/slim"
printf '{ "name": "base", "mcpServers": { "atlassian": {} } }\n' > "$FX/.claude-plugin/plugin.json"
printf '# base\n\n## Environment switches\n\n| Variable | Default | Effect |\n|---|---|---|\n| `BASE_KNOWN` | on | x |\n' > "$FX/README.md"
printf 'reads FND_SECRET and BASE_KNOWN\n' > "$FX/.claude-plugin/types/slim/index.d.ts"
printf -- '---\nname: other\n---\nno description\n' > "$FX/agents/misnamed.md"
cat > "$FX/agents/reader.md" <<'MD'
---
name: reader
description: a fixture reader
disallowedTools: mcp__plugin_base_atlassian__editJiraIssue, mcp__plugin_base_ghost__x
---
Spawn base:reader and base:missing-agent; run /base:commit, /base:nope, /base-doctor, /base-bogus.
Run /commit here. Uses ${CLAUDE_PLUGIN_ROOT}/scripts/present.sh and <plugin root>/references/absent.md.
Old names: plugin_fnd_x, FND_X, fnd:jira-reader, /fnd-progress, .claude/fnd-tmp, json-slim, Codex.
Switches: BASE_KNOWN and BASE_UNKNOWN. Links: [ok](../README.md) [gone](missing.md) [web](https://x.test) `[code](span.md)`.
.claude/base-tmp/playwright is a path, not a command.
MD
: > "$FX/scripts/present.sh"
# base's Atlassian write list but one tool, each under base's prefix: deny_but <tool>
deny_but() {
  "$NODE_BIN" -e 'const s = require("fs").readFileSync(process.argv[1], "utf8");
    const w = [.../export const JIRA_WRITES = \[([^\]]*)\]/.exec(s)[1].matchAll(/\x27([^\x27]+)\x27/g)].map((m) => m[1]);
    console.log(w.filter((t) => t !== process.argv[2]).map((t) => "mcp__plugin_base_atlassian__" + t).join(", "));' \
    "$ROOT/plugins/base/hooks/mods/guards/mcp.ts" "$1"
}
printf -- '---\nname: jira-reader\ndescription: a fixture reader with a gap in its denylist\ndisallowedTools: Edit, mcp__plugin_kore_atlassian__editJiraIssue, %s, mcp__plugin_base_notion-mcp\n---\n' \
  "$(deny_but editJiraIssue)" > "$FX/agents/jira-reader.md"
cat > "$FX/agents/figma-reader.md" <<'MD'
---
name: figma-reader
description: a fixture reader denying whole servers, one short
disallowedTools:
  - Edit
  - NotebookEdit
  - Agent
  - Task
  - WebFetch
  - WebSearch
  - mcp__plugin_base_atlassian
  - mcp__plugin_base_playwright
---
MD
printf -- '---\nname: doc-reader\ndescription: a fixture reader on an allowlist, one write tool of an allowed server left open\ntools: Read, Write, mcp__plugin_base_atlassian, mcp__slim\ndisallowedTools: %s\n---\n' \
  "$(deny_but createJiraIssueLink)" > "$FX/agents/doc-reader.md"
# rule k reads its write lists from base's own MCP guard
mkdir -p "$FX/hooks/mods/guards"; cp "$ROOT/plugins/base/hooks/mods/guards/mcp.ts" "$FX/hooks/mods/guards/mcp.ts"
# a team plugin the shared text names, and a line citing it right and wrong
KIT="$TMP/teams/kit"; mkdir -p "$KIT/.claude-plugin" "$KIT/skills/ship" "$KIT/agents" "$KIT/references"
printf '{ "name": "kit", "dependencies": ["base"] }\n' > "$KIT/.claude-plugin/plugin.json"
: > "$KIT/agents/scout.md"; : > "$KIT/references/present.md"
cat > "$FX/references/team.md" <<'MD'
Team: /kit:ship /kit:no-such-skill kit:scout kit:no-agent kit:ship <kit root>/references/present.md
<kit root>/references/no-such.md /zz:nothing <zz root>/x.md <project root>/.claude <base root>/scripts/present.sh
MD
run_lint "$FX" "$KIT" > "$TMP/fx.out"
OUTF="$TMP/fx.out"
want() { # want <rule> <what>
  if awk -F'\t' -v r="$1" -v w="$2" '$1 == r && $3 == w { f = 1 } END { exit !f }' "$OUTF"; then ok
  else bad "fixture-$1" "rule $1 did not flag '$2': $(tr '\n' ';' < "$OUTF" | head -c 400)"; fi
}
dont() { # dont <rule> <what>
  if awk -F'\t' -v r="$1" -v w="$2" '$1 == r && $3 == w { f = 1 } END { exit f }' "$OUTF"; then ok
  else bad "fixture-$1-false" "rule $1 flagged '$2'"; fi
}
for w in plugin_fnd_ FND_ fnd: /fnd fnd-tmp json-slim Codex; do want a "$w"; done
want b mcp__plugin_base_ghost;           dont b mcp__plugin_base_atlassian
want c references/absent.md;             dont c scripts/present.sh
want d base:missing-agent;               dont d base:reader
want e /base:nope;                       dont e /base:commit
want e /base-bogus;                      dont e /base-doctor;     dont e /base-tmp
want f /commit
want g BASE_UNKNOWN;                     dont g BASE_KNOWN
want h missing.md;                       dont h ../README.md;     dont h span.md
want i "name: other";                    want i description;      dont i "name: reader"
want b mcp__plugin_kore_;                dont b mcp__plugin_base_
want k "jira-reader mcp__plugin_base_atlassian__editJiraIssue"
dont k "jira-reader mcp__plugin_base_atlassian__createJiraIssue"
dont k "jira-reader mcp__plugin_base_notion-mcp__notion-update-page"
want k "figma-reader mcp__plugin_base_notion-mcp"; dont k "figma-reader mcp__plugin_base_atlassian"
want k "doc-reader mcp__plugin_base_atlassian__createJiraIssueLink"
dont k "doc-reader mcp__plugin_base_atlassian__executeWrite";  dont k "jira-reader mcp__plugin_base_atlassian__createConfluenceComment"
dont k "doc-reader mcp__plugin_base_notion-mcp__notion-update-page"
dont k "doc-reader Edit";                dont k "jira-reader Edit";  want k "jira-reader NotebookEdit"
dont k "figma-reader Task";              want k "jira-reader Task"
want k "jira-writer missing"
want k "jira-reader mcp__plugin_base_playwright"; want k "jira-reader mcp__plugin_base_figma-dev-mode"
dont k "figma-reader mcp__plugin_base_playwright"; want k "figma-reader mcp__plugin_base_shopify-dev-mcp"
dont k "doc-reader mcp__plugin_base_playwright";  dont k "doc-reader Skill"
want k "jira-reader Skill";              want k "jira-reader WebFetch";  dont k "figma-reader WebFetch"
dont k2 JIRA_WRITES;                     dont k2 NOTION_WRITES
want j "jira-reader slim-mcp-*";     dont j "jira-writer slim-mcp-*"
want m "tool call limit";               want m "variable names unavailable"
want p "doc-reader mcp__base__plugin_defect"; dont p "reader mcp__base__plugin_defect"; dont p "figma-reader mcp__base__plugin_defect"
want t /kit:no-such-skill;               dont t /kit:ship
want t kit:no-agent;                     dont t kit:scout;        dont t kit:ship
want t "<kit root>/references/no-such.md"; dont t "<kit root>/references/present.md"
want t /zz:nothing;                      want t "<zz root>";      dont t "<project root>"
dont t /base:commit

# The prefix is the manifest's name, not a literal: under another name the old prefix is stale.
FX2="$TMP/renamed"; mkdir -p "$FX2/.claude-plugin" "$FX2/references"
printf '{ "name": "kit", "mcpServers": { "atlassian": {} } }\n' > "$FX2/.claude-plugin/plugin.json"
printf 'deny mcp__plugin_base_atlassian__editJiraIssue and mcp__plugin_kit_atlassian__createJiraIssue\nspawn kit:ghost, run /kit:nope and /kit-bogus\n' > "$FX2/references/x.md"
mkdir -p "$FX2/hooks/mods/guards"; printf "export const JIRA_WRITES = ['editJiraIssue']\n" > "$FX2/hooks/mods/guards/mcp.ts"
run_lint "$FX2" > "$TMP/fx2.out"; OUTF="$TMP/fx2.out"
want b mcp__plugin_base_;                dont b mcp__plugin_kit_
want d kit:ghost;                        want e /kit:nope;        want e /kit-bogus
want k2 NOTION_WRITES;                   dont k2 JIRA_WRITES
OUTF="$TMP/fx.out"
# the laid dependency contract is the engine's copy, not base's text
if ! grep -qF 'types/slim' "$TMP/fx.out"; then ok; else bad fixture-laid-types "the laid contract was linted"; fi

# ------------------------------------------------------------------------------ plugins/base --
BASE="$ROOT/plugins/base"
# A team plugin is any plugins/<p> whose manifest `dependencies` is exactly ["base"].
TEAM_DIRS="$(for m in "$ROOT"/plugins/*/.claude-plugin/plugin.json; do
  "$NODE_BIN" -e 'try { const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    if (JSON.stringify(j.dependencies) === "[\"base\"]") console.log(require("path").dirname(require("path").dirname(process.argv[1]))); } catch (e) {}' "$m"
done | tr '\n' ' ')"
if [ -n "$TEAM_DIRS" ]; then ok; else bad team-set "no team plugin on base found under plugins/"; fi
if [ -d "$BASE" ]; then
  run_lint "$BASE" "$TEAM_DIRS" > "$TMP/base.out"
  for r in a b c d e f g h i k k2 m t; do
    hits="$(awk -F'\t' -v r="$r" '$1 == r { printf "%s %s; ", $2, $3 }' "$TMP/base.out")"
    if [ -z "$hits" ]; then ok; else bad "base-$r" "$(printf '%s' "$hits" | head -c 600)"; fi
  done
else
  bad base-present "plugins/base missing"
fi

# a base skill step that edits project files briefs the edit delegate (the main-loop guard refuses it otherwise)
if grep -qF "base's \`edit delegation\` convention" "$BASE/skills/pre-commit-review/SKILL.md"; then ok
else bad base-edit-delegation-pre-commit-review "pre-commit-review §4 Apply does not brief the edit delegate"; fi
# task-workspace.md's Read rule carries the drafter exception (a resumed session never reads a draft)
if grep -qF 'drafter agent wrote' "$BASE/references/task-workspace.md"; then ok
else bad base-task-workspace-drafts "references/task-workspace.md has no drafter exception in its Read rule"; fi

# slim view's 'Read <path> to see it as is' line after a refusal names the raw download: never a row's view
if grep -qF 'line is never a row' "$BASE/references/jira-reader-attachments.md"; then ok
else bad base-jira-reader-view-refusal "references/jira-reader-attachments.md step 2 lets a view refusal's Read-as-is line become a row's view"; fi

# comments.md's comment_count is the block count, re-checked with grep after the Write
if grep -qF "grep -cE '^### [0-9]+\\. ' <workspace>/comments.md" "$BASE/agents/jira-reader.md"; then ok
else bad base-jira-reader-comment-count "agents/jira-reader.md does not re-count the ### blocks of comments.md after the Write"; fi
# the storefront gate field keys on the form's /password action, not on a form_type input every theme lacks
if grep -qF '3. **Field** — `form[action*="/password"] input[name=password]`' "$BASE/references/storefront-login.md"; then ok
else bad base-storefront-login-field "references/storefront-login.md step 3 does not key the field on form[action*=\"/password\"]"; fi

# the overlay section's calls name the shipped snippet and the one function it defines
if grep -qF "<base root>/scripts/storefront-overlay.js" "$BASE/references/storefront-login.md" \
  && grep -q '^function storefrontOverlay(opts) {$' "$BASE/scripts/storefront-overlay.js" \
  && grep -qF 'storefrontOverlay(o)' "$BASE/references/storefront-login.md"; then ok
else bad base-storefront-overlay-call "references/storefront-login.md → Overlays does not call scripts/storefront-overlay.js's storefrontOverlay"; fi

# the sweep reference calls the shipped snippet and the one function it defines
if grep -qF "<base root>/scripts/responsive-sweep.js" "$BASE/references/responsive-sweep.md" \
  && grep -q '^function responsiveSweep(opts) {$' "$BASE/scripts/responsive-sweep.js" \
  && grep -qF 'responsiveSweep({ table: true })' "$BASE/references/responsive-sweep.md"; then ok
else bad base-responsive-sweep-call "references/responsive-sweep.md does not call scripts/responsive-sweep.js's responsiveSweep"; fi

# chrome-devtools reads sourcePath only inside the project: the routes copy the snippet there, never point at <base root>
for pair in storefront-login:storefront-overlay responsive-sweep:responsive-sweep; do
  f="$BASE/references/${pair%%:*}.md"
  if ! grep -qF "sourcePath: '<base root>" "$f" && grep -qF "cp <base root>/scripts/${pair#*:}.js .claude/tmp/" "$f" \
    && grep -qF "'<project root>/.claude/tmp/${pair#*:}.js'" "$f"; then ok
  else bad base-devtools-sourcepath-copy "references/${pair%%:*}.md: a chrome-devtools sourcePath points at <base root>, or the copy into the project is not named"; fi
done

echo "base-refs-lint: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then printf '%s' "$failures"; exit 1; fi
