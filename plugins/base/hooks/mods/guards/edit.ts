// The edit-delegation guard: in the main loop (no agentId), a Write / Edit / NotebookEdit of a file under the session
// root but outside `<root>/.claude/` is refused with a pointer to Agent(model: X) while the rules marker names X; a
// main-loop Bash command that recognisably writes such a file is counted, never refused. Escapes: the session already on
// X or cheaper, `/base-edit-direct` for this session id, BASE_GUARD=0. No marker or no `edit.model` = no edit guard, no
// count. Apart from that, whenever base runs: a main-loop read of a draft that its workspace's `.drafts.json` records as a
// drafter's is refused on any model; only BASE_GUARD=0 lifts it, and the recording goes on. README's drafter-drafts row
// names the reads it knows and the forms it allows.
import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'
import type { BaseEvent, BaseEventKind, BaseMainEdits } from '../../../types'
import { bare, isSessionName, logDir, logLine, markerPaths, pushEvent, spareRoot } from '../events.ts'
import type { Disk } from '../events.ts'
import { DRAFTER, DRAFT_NAMES, RECORD, braces, draftGlobs, globRe, parseRecord } from './drafts.ts'
import type { DraftGlob, DraftRecord } from './drafts.ts'
import { LINE_SEP, STAGE_SEP, WORD, basename, onlyPrints, program, splitUnquoted, stageOf, unquoted, withoutHeredocs } from './heredoc.ts'

export const COMMAND = {
  name: 'base-edit-direct',
  description: 'Allow direct project-file edits in this session (base edit delegation)',
  immediate: true,
} as const

const TOOLS = /^(Edit|Write|NotebookEdit)$/
/** Twin of scripts/edit-delegation.cjs FAMILIES: cheapest first. */
export const FAMILIES = ['haiku', 'sonnet', 'opus', 'fable']
const MODELS = ['opus', 'sonnet', 'haiku']
// conservative: a shell command that writes a file in place or by redirection (`=>` and `->` are no redirection)
export const SHELL_WRITE = /\bsed\b[^|;&\n]*\s-[a-zA-Z]*i|\bperl\s+-[a-zA-Z]*i|(?<![=-])>>?\s*[^\s&|>=]|\btee\s|\bgit\s+apply\b|\bpatch\s/
const SHELL_SKIP = /\.claude\/|\/dev\/|\/tmp\/|\$TMPDIR/
/** Where a drafter's draft lies: the main session shows the path of a recorded one and never reads it. */
export const DRAFT = /\/\.claude\/tasks\/[^/]+\/(steps-to-test|pr-body|jira-comment)\.md$/
const DRAFT_NAME = /(steps-to-test|pr-body|jira-comment)\.md/
// a draft named in a shell command: a workspace path, or a variable's (`$W/pr-body.md`)
const DRAFT_ARG = /(?:\.claude\/tasks\/[^\s'"/]+|\$\{?\w+\}?)\/(?:steps-to-test|pr-body|jira-comment)\.md\b/
// the sanctioned consumers of a draft path: the checker, gh's --body-file (`-F`), an existence test
const DRAFT_OK = /drafter-check\.cjs\b|\bgh\s+(?:pr|issue)\s+(?:create|edit|comment|review)\b[^\n]*\s(?:--body-file|-F)\b|^\s*(?:test|\[\[?)\s+(?:!\s+)?-[sefr]\s/
// what may stand before a stage's program
const LEAD = String.raw`(?:(?:do|then|else|if|elif|while|until|!|\{)\s+|\(\s*)*`
const LEADING = new RegExp(String.raw`^\s*${LEAD}`)
// a definition or a PATH that makes `grep` another program
const GREP_REBOUND = /(?<!-)\bgrep['"]?(?:\s*\(\s*\)|\]?=)|\b(?:alias|function|hash)\s[^;&|\n]*\bgrep\b|\bPATH=/
// what may take a list of paths or a count on stdin and open none of them
const TEXT_ONLY = /^(?:wc|head|tail|sort|uniq|[ef]?grep|tr|cut|cat|sed|awk|tee|nl|column|rev|jq)$/
// the programs that print the files a glob names
const PRINTS = /^(?:jq|yq|perl|iconv|glow|pandoc|cat|bat|less|more|head|tail|tac|nl|sed|g?awk|[efz]?grep|rg|ag|cut|sort|uniq|strings|fold|fmt|column|diff|od|xxd|hexdump|paste|pr|rev|base64|comm|join)$/
// the programs that print no text of a file they are given, and leave it where it lies
const SILENT = /^(?:stat|touch|chmod|chown|du|basename|dirname|realpath|readlink|test|\[\[?|md5|shasum|cksum|sum|open|file|code|cursor|subl|webstorm)$/
const REMOVES = /^(?:rm|unlink|trash)$/
const GIT_SILENT = /^(?:add|rm|mv|status|check-ignore|check-attr|ls-files|restore|reset)$/
// an option that makes one of them print the file: a patch, or its lines as the names to look up
const PRINTS_FILE: Record<string, RegExp> = { git: /^(?:-[a-z]*[piev]|--(?:stdin|patch|interactive|edit|verbose|pathspec-from))/, file: /^(?:-\w*f|--files-from)/ }
// a git command that prints what another one staged
const GIT_PRINTS = /\bgit\b[^;&|\n]*\s(?:diff|show|stash|grep|cat-file|format-patch|(?:log|commit)\s[^;&|\n]*(?:-\w*[pv]|--patch|--verbose))(?![^;&|\n]*--(?:stat|shortstat|numstat|name-only|name-status|quiet))(?=\s|$)/
// a loop variable that holds a glob: quoted or not, a use of it is one file the glob names
const LOOP_GLOB = '\uE002'
const LOOP_CAP = 40
// the `}` of `${V}` alone: the one after a bare `$V` ends a brace list
const VAR = /\$\{?(\w+)(?:(?<=\$\{\w+)\})?/g
// a workspace id that globRe reads as every shell does: no letter range, which bash sorts by locale, and lists one level deep
const ID_PART = String.raw`(?:[\w.*?-]|\[[!^]?(?:\d-\d|\w)+\])`
const KNOWN_ID = new RegExp(String.raw`^(?:${ID_PART}|\{${ID_PART}*(?:,${ID_PART}*)+\})+$`)
// an operator with a comma (`${V,,}`, `${V-x,y}`): with its value set it looks like a brace list
const COMMA_OP = /\$\{\w+(?:,|[^\w}][^}]*,)/
// a line that may name a draft it does not spell (a glob parked in a variable, an ANSI-C quote), or a loop's head
const UNSPELLED = /\uE002|\$'|\bfor\b/
// what reaches a draft it does not name: a glob, a listing, a search; only in the session's workspace or past a `.claude`
const SEARCHERS = ['grep', 'egrep', 'fgrep', 'zgrep', 'rg', 'ag', 'diff', 'ls', 'xargs', 'parallel']
const SEARCHES = new RegExp(String.raw`[*?]|\[(?![\s[])|(?<!\$)\{|\b(?:${SEARCHERS.join('|')})\b`)
const DOT_CLAUDE = new RegExp(String.raw`${DRAFT_NAME.source}|\.claude|\.c?l?a?u?d?e?[*?[{,}]`)
// the longest start of one of the names at the end of a text
const startOf = (names: string[]) => new RegExp(`(?:${names.map(n => [...n].reduceRight((rest, c) => `${c === '.' ? '\\.' : c}${rest && `(?:${rest})?`}`, '')).join('|')})$`)
const NAME_START = startOf([...DRAFT_NAMES, '.claude'])
const SEARCH_START = startOf(SEARCHERS)
// what may open the paths a loop prints
const OPENS_LIST = /\b(?:xargs|parallel|eval|read|mapfile|readarray|(?:ba|z)?sh)\b/
const WORKSPACE = /\/\.claude\/tasks\/[^/]+$/
const CHECKER = /drafter-check\.cjs\b/
const DRAFT_PATH = String.raw`(?:[^\s'"\`$()<>;|&\\]|\$\{?\w+\}?)*${DRAFT_ARG.source}`
// the rest of a stage whose stdin is one draft and nothing else
const STDIN_DRAFT = String.raw`\s*<\s*(['"]?)${DRAFT_PATH}\1\s*$`
// a whole stage that prints only counts of one draft on stdin (`wc -c < path`)
const COUNT = new RegExp(String.raw`^\s*wc(?:\s+-[clwm]+)+${STDIN_DRAFT}`)
// the same with file arguments: it prints their paths too, so what takes its output must open none
const COUNT_FILES = /^\s*wc(?:\s+-[clwm]+)+(?:\s+(?!['"]?-)(?:'[^']*'|"(?:[^"`$\\]|\$\{?\w)*"|(?:[^\s'"`$()<>;|&\\]|\$\{?\w)+))+(?:\s+2>(?:\s*\/dev\/null|&1))?\s*$/
// a stage that prints only a count of what it is fed
const COUNT_LINES = /^\s*wc(?:\s+-[clwm]+)+\s*$/
// a whole stage that puts one draft on the clipboard and prints none of it: `pbcopy < path`, base's `clipboard.sh --file path`
const COPY = new RegExp(String.raw`^\s*(?:pbcopy${STDIN_DRAFT}|(?:bash\s+)?(['"]?)[^\s'"\`$()<>;|&\\]*\/base(?:@[\w.-]+)?\/(?:[^\s'"/]+\/)?scripts\/clipboard\.sh\2\s+--file\s+(['"]?)${DRAFT_PATH}\3\s*$)`)
// what prints the clipboard; once a draft is on it only a count (`pbpaste | wc -c`) is no read
const PASTE = /\b(?:pbpaste|wl-paste)\b|\bx(?:clip|sel)\b[^;&|\n]*\s-(?:o|-output)\b/
const PASTE_COUNT = /(?:^|[;&|\n(])\s*(?:pbpaste|wl-paste)\s*\|\s*wc(?:\s+-[clwm]+)+\s*(?=$|[;&|\n)])/g
const COPIES = /\bpbcopy\b|\bclipboard\.sh\b/
const pastes = (command: string) =>
  (command.match(new RegExp(PASTE.source, 'g'))?.length ?? 0) > (wcRebound(command) ? 0 : command.match(PASTE_COUNT)?.length ?? 0)
// what can rebind `wc` under any spelling of its name (a function, alias, hash or zsh table entry, sourced or eval'd code,
// a trap, a builtin, a variable set by name) or move PATH: any of it voids the count and copy exemptions for the whole command
const WC_REBOUND = new RegExp(String.raw`\(\s*\)|\b(?:function|alias|hash|eval|source|trap|enable|autoload|zmodload|read|mapfile|readarray|declare|typeset|let|getopts)\b|\bprintf\s+-v\b|(?:^|[;&|\n({])\s*\.\s|\w\[[^\]]*\]\+?=|\b(?:PATH|path)\b|\$\{[^}]*=|\b(?:export|local|readonly)\s+(?:-\S+\s+)*["'$\\]`)
const WC_WORD = /(?<![\w-])wc\b/g
const WC_HEAD = new RegExp(String.raw`(?:^|[;&|\n]|\$\()\s*${LEAD}wc\s+-`, 'g')
// a command whose quoted arguments are data to it, never code it or the shell runs (so not node, awk, sed, git, gh or rg)
const INERT_HEAD = new RegExp(String.raw`^\s*${LEAD}(?:echo|grep|cd|ls|test|mkdir|touch|cat|head|tail|tr|jq|wc|date)(?=\s|$)`)
// a quoted literal with no expansion in it
const INERT_QUOTE = /'[^']*'|"[^"$`\\]*"/g
const PIECE_SEP = /&&|\|\||[;\n&|]/y
// the quoted literals of an inert command are dropped: a note naming `source` or `wc` rebinds nothing
const withoutInertQuotes = (command: string) =>
  splitUnquoted(command, PIECE_SEP).map(p => (INERT_HEAD.test(p) && !p.includes('\\') ? p.replace(INERT_QUOTE, "''") : p)).join('\n')
// a wc anywhere but at the head of a command (`alias 'wc=cat'`, `functions[wc]=cat`) is a rebinding too
const wcRebound = (raw: string) => {
  const command = withoutInertQuotes(raw)
  return WC_REBOUND.test(command) || (command.match(WC_WORD)?.length ?? 0) > (command.match(WC_HEAD)?.length ?? 0)
}
// a drafter's receipt piped into the checker: a printf/echo that cannot print the draft (no substitution) or copy it aside
const RECEIPT = (seg: string) => /^\s*(?:printf|echo)\b/.test(seg) && !/>&|\btee\b|\$\(|`/.test(seg.replace(/'[^']*'/g, "''"))
// a draft as the target of a write (`> path`, `>> path`, `>| path`, `tee [-a] path`): its text never reaches the session
const DRAFT_WRITE = new RegExp(String.raw`(?:(?<!<)>[>|]?|\btee(?:\s+-[-\w]+)*)\s*(['"]?)[^\s'"<>]*${DRAFT_ARG.source}\1`, 'g')
// the same from Python: `open('path', 'w')`
const OPEN_WRITE = new RegExp(String.raw`\bopen\(\s*(['"])[^'"]*${DRAFT_ARG.source}\1\s*,\s*(['"])[wa]b?\2`, 'g')
// a segment that only assigns variables (`P=<draft>`, `export P="$W/pr-body.md"`); a `$(…)` or backtick value runs a command
const VALUE = String.raw`(?:"(?:[^"\`$]|\$(?!\())*"|'[^']*'|(?:[^\s'"\`$;|&]|\$(?!\())*)`
const ASSIGN_ONLY = new RegExp(String.raw`^\s*(?:(?:export|local|declare|readonly)\s+)?\w+=${VALUE}(?:\s+\w+=${VALUE})*\s*$`)
const ASSIGN = new RegExp(String.raw`(\w+)=(${VALUE})`, 'g')
const VIEW_TOOL = 'mcp__slim__view'
const FILES_CAP = 50

export const editRefusal = (model: string) =>
  `base edit delegation: this session hands project-file changes to Agent(model: "${model}") — brief one agent with ` +
  `the files, the exact change and the test, then review its diff. Allowed directly only when this session already runs ` +
  `on ${model} or a cheaper family (haiku < sonnet < opus < fable) — say which model you run on and call again after ` +
  `the developer runs /base-edit-direct — or for files under .claude/. BASE_EDIT_MODEL=0 turns delegation off.`

/** `agent` is the type the record names; `search` for a Grep of a folder. */
export const draftRefusal = (rel: string, agent = '', search = false) =>
  `base drafter rule: ${rel} is a drafter agent's draft${agent && ` (${agent})`} — never read, quote or paraphrase it. Show its path; a change ` +
  `goes to the same agent via SendMessage (it no longer answers → a fresh one with \`previous: <path>\`), and jira-writer / ` +
  `gh pr create --body-file take the path; the developer gets ` +
  `it on the clipboard with <base root>/scripts/clipboard.sh --file path; writing your own approved text to it ` +
  `(\`cat > path <<'EOF'\`) and a count alone (\`wc -c path\`, \`grep -c x path\`, \`pbpaste | wc -c\`) are no read. ` +
  `${search ? 'Narrow the search with `glob: "notes.md"`, or use output_mode files_with_matches or count. ' : ''}Refused on ` +
  `any model and after /base-edit-direct too; only BASE_GUARD=0 lifts it.`

const mainEdits = atom({ plugin: 'base', key: 'mainEdits' } as const, null as BaseMainEdits | null)
const delegation = atom({ plugin: 'base', key: 'delegation' } as const, null as { sid: string; model: string | null } | null)
const events = atom({ plugin: 'base', key: 'events' } as const, [] as BaseEvent[])

type $ = EngineInterface

/** `claude-opus-5-5[1m]` → `opus`; null for no id. */
export function modelFamily(id: string | null | undefined): string | null {
  return typeof id === 'string' && id ? (id.replace(/^claude-/, '').replace(/\[1m\]$/, '').split('-')[0] ?? null) : null
}

/** True when `family` is a known family no dearer than `model`. */
export const atOrBelow = (family: string | null, model: string): boolean =>
  family !== null && FAMILIES.includes(family) && FAMILIES.indexOf(family) <= FAMILIES.indexOf(model)

/** An absolute path under `root`, outside `<root>/.claude/`; a relative one resolves against root. */
export function inScope(path: string, root: string): boolean {
  const p = path.startsWith('/') ? path : `${root}/${path}`
  return p.startsWith(`${root}/`) && !p.startsWith(`${root}/.claude/`)
}

/** The rules marker's `edit.model` (opus, sonnet or haiku), else null. */
export function markerModel(text: string): string | null {
  try {
    const m = (JSON.parse(text) as { edit?: { model?: unknown } }).edit?.model
    return typeof m === 'string' && MODELS.includes(m) ? m : null
  } catch {
    return null
  }
}

const empty = (sid: string): BaseMainEdits => ({ sid, n: 0, files: [], shell: 0, refused: 0, direct: false })
const mine = (v: BaseMainEdits | null, sid: string): BaseMainEdits => (v && v.sid === sid ? v : empty(sid))

/** events.ts's file writer reaches `$` through this: the validator follows `$` only within one file. */
function diskOf($: $): Disk {
  return {
    session: () => $.session.id(),
    home: () => $.env.get('HOME'),
    override: () => $.env.get('DOMAINE_LOG_DIR'),
    manifest: () => $.fs.read(`${$.plugin.root}/.claude-plugin/plugin.json`),
    read: path => $.fs.read(path),
    write: (path, text) => $.fs.write(path, text),
    toast: text => $.ui.toast(text),
  }
}

async function logEvent($: $, kind: BaseEventKind, text: string): Promise<void> {
  try {
    if ((await $.env.get('BASE_EVENT_LOG')) === '0') return
    const ev: BaseEvent = { atMs: await $.clock.now(), kind, text }
    await update($, events, l => pushEvent(l, ev))
    await logLine(diskOf($), ev)
  } catch {}
}

/** The delegate model of session `sid`, read once from its rules marker; no marker caches null. */
async function modelFor($: $, sid: string): Promise<string | null> {
  const known = await read($, delegation)
  if (known && known.sid === sid) return known.model
  let model: string | null = null
  for (const file of markerPaths(await $.env.get('HOME'), await $.env.get('DOMAINE_LOG_DIR'), await $.env.get('TMPDIR'), sid, 'base.rules')) {
    const text = await $.fs.read(file).catch(() => null)
    if (text === null) continue
    model = markerModel(text)
    break
  }
  await update($, delegation, () => ({ sid, model }))
  return model
}

/** `path` from `cwd`, `.` and `..` resolved; an unknown `$VAR` stays a path part. */
function absolute(cwd: string, path: string): string {
  const parts: string[] = []
  for (const p of (/^[/~]/.test(path) ? path : `${cwd}/${path}`).split('/')) {
    if (p === '..') parts.pop()
    // `.cl*/tasks` and `.claude/*/A-1` reach the workspaces
    else if (/^\..*[*?[{]/.test(p) && globRe(p).test('.claude')) parts.push('.claude')
    else if (parts[parts.length - 1] === '.claude' && /[*?[{]/.test(p) && globRe(p).test('tasks')) parts.push('tasks', ...(p === '**' ? ['*'] : []))
    else if (p && p !== '.') parts.push(p)
  }
  return `/${parts.join('/')}`
}

const isGlob = (word: string) => word.includes(LOOP_GLOB) || /[*?[{]/.test(word.replace(/'[^']*'|"(?:[^"\\]|\\.)*"|\\./g, '').replace(/\$\{/g, ''))

/** The drafts a glob path would name in a workspace. */
const globbed = (path: string) =>
  WORKSPACE.test(path.slice(0, -basename(path).length - 1)) ? DRAFT_NAMES.filter(n => globRe(basename(path)).test(n)).map(n => path.slice(0, -basename(path).length) + n) : []

// the long options of grep and rg with a value of their own, and those that change no output kind; any other voids a count
const GREP_VALUED = /^(?:regexp|file|include|exclude|exclude-dir|exclude-from|i?glob|type|type-not|max-count|(?:after-|before-)?context|max-depth|max-columns|threads|replace|sort|encoding|ignore-file|binary-files|directories|devices|label)$/
const GREP_PLAIN = /^(?:(?:ignore|smart)-case|case-sensitive|(?:word|line|fixed|extended|basic|perl)-(?:regexp|strings)|no-messages|invert-match|(?:with|no)-filename|(?:no-)?line-number|only-matching|null|text|hidden|no-index|untracked|no-ignore[\w-]*|follow|colou?r|line-buffered)$/

interface Grep {
  /** Prints counts, names or nothing, never a line. */
  quiet: boolean
  /** Walks a directory. */
  walks: boolean
  /** The words that are a pattern or an option's value, not a path. */
  texts: string[]
  paths: string[]
  /** In the order given: the last one that names a file decides. */
  globs: DraftGlob[]
  /** Whether a file no glob names is searched beside globs that leave files out first, as GNU grep does. */
  rest: boolean
  /** The `--type`s and `--type-not`s, and whether each takes in markdown; a glob that names a file overrides them. */
  types: { not: boolean; md: boolean }[]
  /** Leaves the tasks directory out. */
  none: boolean
}
const MARKDOWN = /^(?:md|markdown|all)$/
const search = (): Grep => ({ quiet: false, walks: true, texts: [], paths: [], globs: [], rest: false, types: [], none: false })

/** The arguments of a grep, git grep, rg, ag or `diff -r`; null for another program. */
function grepOf(all: string[]): Grep | null {
  const words = all[0] === 'git' && all[1] === 'grep' ? all.slice(1) : all
  const prog = basename(words[0] ?? '')
  if (prog === 'diff' && words.some(w => /^-[a-zA-Z]*r|^--rec/.test(w))) return { ...search(), quiet: words.some(w => /^(?:-[a-zA-Z]*q|--brief)/.test(w)), paths: words.slice(1).filter(w => !w.startsWith('-')) }
  if (!/^(?:[efz]?grep|rg|ag)$/.test(prog)) return null
  const rg = prog === 'rg' || prog === 'ag'
  const valued = rg ? 'efgtTmABCjMEdr' : 'efmABCdD'
  const g: Grep = { ...search(), walks: rg || words !== all, rest: !rg }
  let given = false
  let loud = false
  const set = (flag: string, glued: string | undefined, word: string, next: string | undefined) => {
    const value = glued ?? next ?? ''
    if (!/^(?:f|file|exclude-from|ignore-file)$/.test(flag) && (glued === undefined || DRAFT_NAME.test(word) || /[*?[{]/.test(word))) g.texts.push(glued === undefined ? value : word)
    if (/^(?:e|f|regexp|file)$/.test(flag)) given = true
    else if (/^(?:d|directories)$/.test(flag) && value === 'recurse') g.walks = true
    else if (/^(?:include|exclude|g|i?glob)$/.test(flag))
      g.globs.push(...draftGlobs(value).map(d => ({ ...d, not: d.not || flag === 'exclude', name: flag === 'iglob' ? new RegExp(d.name.source, 'i') : d.name })))
    else if (rg && /^(?:t|type|T|type-not)$/.test(flag)) g.types.push({ not: /^(?:T|type-not)$/.test(flag), md: MARKDOWN.test(value) })
    else if (flag === 'exclude-dir' && globRe(basename(value)).test('tasks')) g.none = true
  }
  for (let i = 1; i < words.length; i++) {
    const w = words[i]!
    if (w === '--') {
      g.paths.push(...words.slice(i + 1))
      break
    }
    const long = /^--([\w-]+)(?:=(.*))?$/s.exec(w)
    if (long) {
      const name = long[1]!
      if (GREP_VALUED.test(name) || (rg && /^colors?$/.test(name))) set(name, long[2], w, long[2] === undefined ? words[++i] : undefined)
      else if (/^(?:count|quiet|silent|files-with(?:out)?-match(?:es)?)$/.test(name)) g.quiet = true
      else if (rg && name === 'files') g.quiet = given = true
      else if (/^(?:dereference-)?recursive$/.test(name)) g.walks = true
      else if (!GREP_PLAIN.test(name)) {
        loud = true
        // an abbreviated --regexp or --file: no operand is the pattern
        if (/^(?:reg|fil)/.test(name)) given = true
      }
    } else if (/^-./.test(w)) {
      for (let j = 1; j < w.length; j++) {
        const c = w[j]!
        if (valued.includes(c)) {
          set(c, w.slice(j + 1) || undefined, w, j + 1 < w.length ? undefined : words[++i])
          break
        }
        if ('cql'.includes(c) || (c === 'L' && !rg)) g.quiet = true
        else if (!rg && /[rR]/.test(c)) g.walks = true
      }
    } else g.paths.push(w)
  }
  if (loud) g.quiet = false
  if (!given) g.texts.push(...g.paths.splice(0, 1))
  return g
}

/** Whether the types let markdown through: the last that names it decides, else one asked for leaves it out. */
const typed = (types: Grep['types']) => {
  const own = types.filter(o => o.md).pop()
  return own ? !own.not : !types.some(o => !o.not)
}
/** The drafts a grep that walks reaches from `cwd`; `piped` reads stdin when it names no path. */
function walked(g: Grep, cwd: string, piped: boolean): string[] {
  if (!g.walks || g.none) return []
  const includes = g.globs.some(o => !o.not)
  return (g.paths.length > 0 ? g.paths : piped ? [] : ['.']).flatMap(p => {
    const root = absolute(cwd, p).replace(/\/\.claude(?:\/\*)?$/, '/.claude/tasks').replace(/\/\.claude\/tasks$/, '$&/*')
    if (!WORKSPACE.test(root)) return []
    const id = basename(root)
    const every = /[*?[{]/.test(id)
    return DRAFT_NAMES.flatMap(n => {
      // of every workspace, `!B-2/*.md` leaves out one alone
      const naming = g.globs.filter(o => o.name.test(n) && (o.dir === null || o.dir === '*' || (every ? !o.not : globRe(o.dir).test(id))))
      const cut = naming.map(o => o.not).lastIndexOf(true)
      const kept = naming.slice(cut + 1)
      if (kept.length > 0) return kept.map(o => (every && o.dir !== null ? `${root.slice(0, -id.length)}${o.dir}/${n}` : `${root}/${n}`))
      return cut < 0 && typed(g.types) && (!includes || (g.rest && g.globs[0]!.not)) ? [`${root}/${n}`] : []
    })
  })
}

/** `ls`, or a `find` that runs and writes nothing: paths only. */
const lists = (words: string[]) => basename(words[0] ?? '') === 'ls' || (words[0] === 'find' && !words.some(w => /^-(?:exec|ok|fprint|fls)/.test(w)))
const wordsOf = (stage: string) => program(stageOf(stage).words)
/** What the stages after one do with what it prints. */
interface Later {
  /** One of them prints the files listed: `xargs cat`. */
  opened: boolean
  /** They open none of its paths and save none to a file. */
  text: boolean
  /** The next one prints only a count: `wc -l`. */
  counted: boolean
}
const LAST: Later = { opened: false, text: true, counted: false }
const opens = (words: string[]) => {
  const at = /^(?:xargs|parallel)$/.test(words[0] ?? '') ? words.findIndex(w => PRINTS.test(basename(w)) || /^(?:ba|z)?sh$/.test(basename(w))) : -1
  return at > 0 && !grepOf(words.slice(at))?.quiet
}
/** For each stage what the ones after it do, read once from the last one back. */
function laterOf(stages: string[]): Later[] {
  const all: Later[] = []
  let later = LAST
  for (let i = stages.length - 1; i >= 0; i--) {
    all[i] = later
    const words = wordsOf(stages[i]!)
    later = { opened: later.opened || opens(words), text: later.text && TEXT_ONLY.test(words[0] ?? '') && !/[<>]\(/.test(stages[i]!) && onlyPrints(stages[i]!), counted: COUNT_LINES.test(stages[i]!) }
  }
  return all
}
const SUBST = /\$\([^()]*\)|`[^`]*`/g
const DRAFT_ARGS = new RegExp(DRAFT_ARG.source, 'g')
const drafts = (text: string) => text.match(DRAFT_ARGS)?.length ?? 0
/** `text` with each substitution as `$__`, a variable nothing sets. */
function flat(text: string): string {
  let out = text
  for (let i = 0; i < 20 && /\$\(|`/.test(out); i++) out = out.replace(SUBST, '$$__')
  return out
}

/** Whether some choice of the texts each piece may be, joined without quotes, holds `name`; `start` finds one a piece breaks off. */
function spells(pieces: string[][], name: RegExp, start: RegExp): boolean {
  let ends = ['']
  for (const texts of pieces) {
    const next = new Set([''])
    for (const text of texts)
      for (const end of ends) {
        const joined = end + text.replace(/\$(?=")|['"\\]/g, '')
        if (name.test(joined)) return true
        next.add(start.exec(joined)?.[0] ?? '')
      }
    ends = [...next]
  }
  return false
}

/** Whether a line run in `cwd` can reach a draft, given as its pieces with the texts each may be: false only when no choice of
 *  them does, so that nested loops need not be read once per combination of their values. */
function reaches(pieces: string[][], cwd: string): boolean {
  const all = pieces.flat()
  if (all.some(text => UNSPELLED.test(text))) return true
  const searches = all.some(text => SEARCHES.test(text)) || spells(pieces, SEARCHES, SEARCH_START)
  return (searches && cwd.includes('.claude')) || spells(pieces, searches ? DOT_CLAUDE : DRAFT_NAME, NAME_START)
}

/** `stage` without its trailing comment. */
function uncommented(stage: string): string {
  const hash = stage.includes("$'") ? undefined : [...stage.matchAll(WORD)].find(m => m[0].startsWith('#'))
  return hash ? stage.slice(0, hash.index) : stage
}

/** The paths `prefix` may end in: whole, or past an option, a `=`, `@`, `:`, a blank or a redirection; empty when it ends in one. */
const spellings = (prefix: string): string[] =>
  /[\s=@:,(<>|;&]$/.test(prefix) ? [''] : [0, ...[...prefix.matchAll(/^-\w|[\s=@:,(<>|;&]+/g)].map(m => m.index + m[0].length).slice(-8)].map(i => prefix.slice(i))

/**
 * True when a shell command run in `cwd` prints a draft: some stage reaches one and is not a sanctioned consumer.
 * `exists` answers for the drafts a glob or a recursive grep would reach, `direct` for those a command names; both get an
 * absolute path whose workspace part may be a glob. A path that starts in an unknown variable lies under `at.root`.
 */
export function shellReadsDraft(whole: string, cwd = '', exists: (path: string) => boolean = () => false, direct: (path: string) => boolean = () => true, at: { root?: string; home?: string } = {}): boolean {
  const command = withoutHeredocs(whole)
  const base = at.root ?? cwd
  const vars = new Map<string, string>()
  /** What a `for` over plain words walks. */
  const loopItems = new Map<string, string[]>()
  const expand = (s: string, one?: Map<string, string>) => s.replace(VAR, (m, v: string) => {
    const value = one?.get(v) ?? vars.get(v)
    // `${V%x}` keeps its braces, or its `}` would end a list around it
    return value === undefined ? m : /^\$\{\w+$/.test(m) ? `{${value}` : value
  })
  /** `raw` once per value of the loop variables it uses; with their first values alone when none makes it reach a draft. */
  const variants = (raw: string): string[] => {
    // the text and the names of the variables in turn
    const pieces = raw.split(VAR)
    const used = [...new Set(pieces.filter((v, i) => i % 2 === 1 && loopItems.has(v)))]
    const all = used.length === 0 || reaches(pieces.map((s, i) => (i % 2 === 0 ? [s] : loopItems.get(s) ?? [vars.get(s) ?? '$'])), cwd)
    let picks: [string, string][][] = [[]]
    for (const v of used) {
      const items = all ? loopItems.get(v)! : loopItems.get(v)!.slice(0, 1)
      if (picks.length * items.length <= LOOP_CAP * 10) picks = picks.flatMap(p => items.map((i): [string, string][] => [...p, [v, i]]))
    }
    return picks.map(p => expand(raw, new Map(p)))
  }
  /** `path` without its loop mark, a leading `~`, `$HOME` or `$PWD` known. */
  const lead = (path: string) =>
    path.replace(LOOP_GLOB, '').replace(/^(?:~|\$\{?HOME\}?)(?=\/|$)/, m => at.home ?? m).replace(/^\$\{?PWD\}?(?=\/|$)/, () => cwd)
  /** The absolute path the record is asked for: under `base` where its start is unknown, of any workspace where the id is. */
  const placed = (path: string): string => {
    const abs = absolute(cwd, lead(path))
    const [, prefix, glued, id, name] = /^(.*)\/([^/]*)\.claude\/tasks\/([^/]+)\/([^/]+)$/s.exec(abs) ?? []
    const known = id !== undefined && KNOWN_ID.test(id) && globRe(id).source !== '(?!)' && !(id.includes('{') && COMMA_OP.test(command))
    if (known && prefix && !glued && !/[$`*?[{]|^\/~/.test(prefix)) return abs
    return `${base}/.claude/tasks/${known ? id : '*'}/${name ?? basename(abs)}`
  }
  /** A word with each draft it names that `direct` answers false for made another name. */
  const settled = (word: string): string => {
    if (!DRAFT_ARG.test(word)) return word
    const kept = (before: string, path: string) => spellings(before.slice(-1024)).filter(p => direct(placed((p + path).replace(/\\(.)/g, '$1')))).length > 0
    const every = new RegExp(DRAFT_ARG.source, 'g')
    const plain = unquoted(word)
    const last = [...plain.matchAll(every)].pop()
    if (last && last.index + last[0].length === plain.length && kept(plain.slice(0, last.index), last[0])) return word
    return word.replace(every, (path, i: number) => (kept(word.slice(0, i).replace(/^.*['"\n]/s, ''), path) ? path : path.replace(/\.md$/, '\uE005.md')))
  }
  let copied = false
  const rebound = wcRebound(command)
  const grepRebound = GREP_REBOUND.test(command)
  const opensList = OPENS_LIST.test(command)
  const exempt = (raw: string, later: Later) => {
    const seg = flat(raw)
    // a substitution may stand in the path, not name the draft
    if (/\$\(|`|[<>]\(/.test(seg) || drafts(raw) !== drafts(seg)) return false
    const { words: all, writes, defines } = stageOf(uncommented(seg))
    const words = program(all)
    // `open(…)` is a line of Python; a path saved to a file is a read when the command opens lists
    const saved = defines || (opensList && writes.some(w => !w.startsWith('/dev/')))
    if (lists(words) || /^(?:echo|printf)$/.test(words[0] ?? '')) return later.text && !saved
    if (SILENT.test(words[0] ?? '') && silent(seg, words, later)) return !saved
    const grep = grepOf(words)
    if (grep?.quiet) return !grepRebound && later.text
    if (grep && later.counted && !seg.replace(/2>(?:&1|\s*\/dev\/null)/g, '').replace(INERT_QUOTE, '').includes('>')) return !grepRebound && !rebound && later.text
    return !rebound && (COUNT.test(seg) || (COUNT_FILES.test(seg) && later.text) || (COPY.test(seg) && (copied = true)))
  }
  /** A program that prints none of the draft it names; a copy is one while nothing else in the command may name the copy. */
  const silent = (stage: string, words: string[], later: Later) => {
    if (/[<>]\(|`/.test(stage) || !later.text) return false
    if (/^(?:cp|mv|ln)$/.test(words[0] ?? '')) {
      const copy = words[words.length - 1]!
      const name = basename(copy.replace(/\/+$/, ''))
      // into a directory the copy keeps the draft's name
      const names = copy.endsWith('/') || !/\.\w+$/.test(name) ? [name, ...words.slice(1, -1).filter(w => !w.startsWith('-')).map(basename)] : [name]
      return !/^\/dev\//.test(copy) && !/[$*?[{]/.test(command) && names.every(n => command.split(n).length === 2)
    }
    if (words.slice(1).some(w => PRINTS_FILE[words[0]!]?.test(w))) return false
    return SILENT.test(words[0] ?? '') || REMOVES.test(words[0] ?? '') || (words[0] === 'git' && GIT_SILENT.test(words[1] ?? '') && !GIT_PRINTS.test(command))
  }
  /** `$(wc -c < pr-body.md)`, `$(grep -c x pr-body.md)`: a substitution of one count by a bare name, printing no path. */
  const counts = (inner: string) =>
    DRAFT_NAME.test(inner) && !DRAFT_ARG.test(inner) && !/[;|&\n]/.test(inner) && /^\s*(?:wc\s[^<]*<|[efz]?grep\s(?!.*(?:\s-\w*[lL]|--files)))/.test(inner) && exempt(named(inner), LAST)
  /** What `$(…)` prints, as the files of the program around it. */
  const listed = (inner: string): string[] => {
    const stages = [...splitUnquoted(inner, STAGE_SEP), 'xargs cat']
    const later = laterOf(stages)
    return stages.map((s, i) => named(s, later[i], i > 0))
  }
  // every spelling of a draft becomes its path, so the matchers below know one; an echo's words are only text
  const named = (piece: string, later = LAST, fed = false): string => {
    const raw = uncommented(piece.replace(WORD, settled))
    const { opened } = later
    const echoes = /^\s*(?:echo|printf)\b/.test(raw) && !opened
    if (echoes && !/\$\(|`/.test(raw)) return raw
    const stage = raw.replace(/\$\(([^()]*)\)/g, (whole, inner: string) => (counts(inner) ? '$(:)' : whole))
    const parsed = stageOf(stage)
    const words = program(parsed.words)
    if (words[0] === 'find' && lists(words) && later.text) return stage
    const prints = PRINTS.test(basename(words[0] ?? ''))
    const printed = prints || (opened && (lists(words) || /^(?:echo|printf)$/.test(words[0] ?? '')))
    const quiet = silent(stage, words, later)
    const grep = grepOf(words)
    const spelled = (path: string) => DRAFT_ARG.exec(path)?.[0] ?? path
    const more = grep ? walked(grep, cwd, fed || parsed.reads.length > 0).filter(exists).map(spelled) : []
    if (opened && words[0] === 'ls' && words.slice(1).every(w => w === '.' || w.startsWith('-'))) more.push(...globbed(`${cwd}/*`).filter(exists).map(spelled))
    if (/\$\(|`/.test(stage)) {
      if (prints) for (const [m] of stage.matchAll(SUBST)) more.push(...listed(m.replace(/^\$?[(`]|[)`]$/g, '')).flatMap(s => DRAFT_ARG.exec(s)?.[0] ?? []))
      // `$(…)/pr-body.md`: the workspace is not known
      if (!echoes && !quiet)
        for (const [w] of flat(stage).matchAll(WORD)) {
          const path = unquoted(w).replace(/^[-\w]+=/, '')
          if (path.includes('$__') && DRAFT_ARG.test(path) && direct(placed(path))) more.push(spelled(path))
        }
    }
    const texts = grep ? [...grep.texts] : []
    const text = stage.replace(WORD, word => {
      const plain = unquoted(word)
      if (texts.includes(plain) && !/\$\(|`/.test(word)) {
        texts.splice(texts.indexOf(plain), 1)
        return "''"
      }
      if (DRAFT_ARG.test(word)) return word
      if (word.includes('$('))
        return word.replace(/\$\(([^()]*)\)/g, (_m, inner: string) => `$(${named(inner)})`)
      const [, option, value] = /^([-\w]+=)?@?(.*)$/s.exec(plain)!
      const path = absolute(cwd, lead(value!))
      if (DRAFT_ARG.test(path) && DRAFT_NAMES.includes(basename(path))) return !direct(placed(path)) || quiet ? word : `${option ?? ''}${spelled(path)}`
      if (printed && isGlob(word)) more.push(...(braces(path) ?? [path]).flatMap(globbed).filter(exists).map(spelled))
      return word
    })
    return [text, ...more].join(' ')
  }
  const resolved = (word: string) => absolute(cwd, lead(word)) + (word.endsWith('/') ? '/' : '')
  const globsOf = (stage: string) => [...stage.matchAll(WORD)].filter(m => isGlob(m[0])).map(m => resolved(unquoted(m[0])))
  /** Parks what a `for` walks in its variable; true when each use of it is matched with the value, so the line itself names none. */
  const loops = (segs: string[]): boolean => {
    const heads = segs.map(seg => stageOf(uncommented(seg)).words)
    const [word, name, sep] = heads[0]!
    if (word !== 'for' || sep !== 'in' || segs.some(seg => /\$\(|`|[<>]\(/.test(seg))) return false
    loopItems.delete(name!)
    const globs = segs.flatMap(globsOf)
    const draftGlob = globs.find(p => globbed(p).length > 0)
    const glob = draftGlob ?? globs.find(p => p.includes('/.claude/'))
    const items = [...new Set(heads.flatMap(words => words.slice(3)))]
    if (glob) vars.set(name!, LOOP_GLOB + glob)
    else if (items.length > 0 && items.every(w => /^[\w./~${}-]+$/.test(w))) {
      vars.set(name!, items.length > 1 ? `${LOOP_GLOB}{${items.join(',')}}` : items[0]!)
      if (items.length > LOOP_CAP) return false
      loopItems.set(name!, items)
      return !OPENS_LIST.test(command) && !new RegExp(String.raw`\$\{(?:!|#?${name}[^}\w])`).test(command)
    } else vars.delete(name!)
    return draftGlob !== undefined
  }
  /** `ls <glob> | while read f`: parks the glob in the variable, or for a listed directory any name. */
  const readsList = (stages: string[]) => {
    const read = wordsOf(stages[stages.length - 1]!)
    if (stages.length < 2 || read[0] !== 'read' || read.length < 2 || !/^(?:ls|echo|printf)$/.test(wordsOf(stages[0]!)[0] ?? '')) return
    vars.set(read[read.length - 1]!, LOOP_GLOB + (globsOf(stages[0]!)[0] ?? '*'))
    loopItems.delete(read[read.length - 1]!)
  }
  const dirs: string[] = []
  let before = cwd
  const move = (seg: string) => {
    const words = wordsOf(splitUnquoted(uncommented(seg), STAGE_SEP)[0]!)
    if (!/^(?:cd|pushd|popd)$/.test(words[0] ?? '')) return
    const to = words.slice(1).find(w => !/^-[-LPqs]+$/.test(w))
    const next = words[0] === 'popd' ? (dirs.pop() ?? cwd) : to === '-' ? before : absolute(cwd, lead(to ?? '~'))
    if (words[0] === 'pushd') dirs.push(cwd)
    before = cwd
    cwd = next
  }
  /** A line of an interpreter's heredoc that parks a draft's path in a name some `open(p)` reads; one it also writes is an edit. */
  const opensBare = (line: string) => DRAFT_NAME.test(line) && [...line.matchAll(ASSIGN)].some(([, name]) =>
    new RegExp(String.raw`\b(?:open|Path|readFile(?:Sync)?)\(\s*${name}\s*[,)]`).test(command) &&
    !new RegExp(String.raw`\bopen\(\s*${name}\s*,\s*['"][wa]|\bPath\(\s*${name}\s*\)\.write|\bwriteFile(?:Sync)?\(\s*${name}\b`).test(command))
  const outer: string[] = []
  const reads = splitUnquoted(command, LINE_SEP).some(raw => {
    // a draft path parked in a variable is no read; its later use is matched with the value substituted
    if (ASSIGN_ONLY.test(raw) && !opensBare(raw)) {
      for (const [, name, value] of raw.matchAll(ASSIGN)) {
        vars.set(name, expand(value.replace(/^(['"])(.*)\1$/, '$2')))
        loopItems.delete(name)
      }
      return false
    }
    const seg = expand(raw)
    // a `cd` in a subshell ends with it
    const parens = [...uncommented(seg).replace(WORD, '').matchAll(/[()]/g)].map(m => m[0])
    for (const p of parens) if (p === '(') outer.push(cwd)
    move(seg)
    readsList(splitUnquoted(seg, STAGE_SEP))
    const each = variants(raw)
    const runs = loops(each) ? [] : each.map(one => {
      const stages = splitUnquoted(one.replace(LEADING, ''), STAGE_SEP)
      const later = laterOf(stages)
      return stages.map((s, i) => named(s, later[i], i > 0))
    })
    // `$_` is the last word of the command before
    const last = stageOf(uncommented(seg)).words.pop() ?? ''
    if (/^[^\s'"`$();&|<>]+$/.test(last)) vars.set('_', last)
    else vars.delete('_')
    for (const p of parens) if (p === ')') cwd = outer.pop() ?? cwd
    return runs.some(stages => {
      const reached = stages.map(s => DRAFT_ARG.test(s.replace(DRAFT_WRITE, '').replace(OPEN_WRITE, '')) && !DRAFT_OK.test(s))
      if (!reached.includes(true)) return false
      const last = stages.map(s => CHECKER.test(s)).lastIndexOf(true)
      const later = laterOf(stages)
      return stages.some((s, i) => reached[i] && !exempt(s, later[i]!) && !(i < last && RECEIPT(s)))
    })
  })
  return reads || (copied && pastes(command))
}

/** The session's own escapes: /base-edit-direct, BASE_GUARD=0, a model at or below the delegate's. */
async function escaped($: $, cur: BaseMainEdits, model: string): Promise<boolean> {
  if (cur.direct || (await $.env.get('BASE_GUARD')) === '0') return true
  const own = await $.session.model().catch(() => null)
  return atOrBelow(modelFamily(own), model)
}

const rel = (path: string, root: string) => (path.startsWith(`${root}/`) ? path.slice(root.length + 1) : path)

/** The draft deny for a main-loop read, on any model and with or without a rules marker; `shown` names the path or the clipboard. */
async function draftDeny($: $, tool: string, shown: string, agent?: string, search = false): Promise<{ deny: string } | null> {
  if ((await $.env.get('BASE_GUARD')) === '0') return null
  const sid = String(await $.session.id())
  await update($, mainEdits, v => ({ ...mine(v, sid), refused: mine(v, sid).refused + 1 }))
  await logEvent($, 'guard', `${tool}: main session — ${shown} is a drafter's draft`)
  return { deny: draftRefusal(shown, agent, search) }
}

interface Recorded { path: string; agent: string }

/** The draft at an absolute path when it exists and its workspace's record names it; the workspace part may be a glob. */
async function draftRecorded($: $, path: string): Promise<Recorded | null> {
  const [, tasks, id, name] = /^(.*)\/([^/]+)\/([^/]+)$/.exec(path) ?? []
  if (!id) return null
  const ids = !/[*?[{]/.test(id) ? [id]
    : (await $.fs.list(tasks!).catch(() => [])).filter(d => d.kind !== 'file' && globRe(id).test(d.name)).map(d => d.name)
  for (const i of ids) {
    const agent = parseRecord(await $.fs.read(`${tasks}/${i}/${RECORD}`).catch(() => ''))[name!]
    if (agent && (await $.fs.exists(`${tasks}/${i}/${name}`).catch(() => false))) return { path: `${tasks}/${i}/${name}`, agent }
  }
  return null
}

/** The first of `paths` that is a recorded draft. */
async function firstRecorded($: $, paths: Iterable<string>): Promise<Recorded | null> {
  for (const p of paths) {
    const d = DRAFT.test(p) ? await draftRecorded($, p) : null
    if (d) return d
  }
  return null
}

/** The type of subagent `id`: what hooks/conventions.cjs recorded for it, else what the agent list says; null when neither names it. */
async function agentType($: $, id: string): Promise<string | null> {
  if (isSessionName(id)) {
    const sid = String(await $.session.id())
    for (const dir of [logDir(await $.env.get('HOME'), await $.env.get('DOMAINE_LOG_DIR'), sid), logDir(undefined, spareRoot(await $.env.get('TMPDIR')), sid)]) {
      if (dir === null) continue
      try {
        const type = JSON.parse(await $.fs.read(`${dir}/agents/${id}.json`)) as unknown
        if (typeof type === 'string' && type) return type
      } catch {}
    }
  }
  return (await $.agent.list().catch(() => [])).find(a => a.id === id)?.type || null
}

let recording: Promise<void> = Promise.resolve()

/** Rewrites a workspace's record through `change`, one at a time: two drafters that end together keep both entries. */
function record($: $, dir: string, change: (r: DraftRecord) => DraftRecord): Promise<void> {
  recording = recording.then(async () => {
    const old = parseRecord(await $.fs.read(`${dir}/${RECORD}`).catch(() => ''))
    const next = change(old)
    if (JSON.stringify(next) !== JSON.stringify(old)) await $.fs.write(`${dir}/${RECORD}`, `${JSON.stringify(next)}\n`)
  }).catch(() => undefined)
  return recording
}

/** The path a file tool was given, absolute; '' for none. */
async function toolPath($: $, path: unknown): Promise<string> {
  const home = await $.env.get('HOME')
  return typeof path === 'string' && path !== '' ? absolute(await $.session.cwd(), home ? path.replace(/^~(?=\/)/, () => home) : path) : ''
}

const mtime = ($: $, path: string): Promise<number | null> => $.fs.stat(path).then(s => s.mtimeMs, () => null)
/** The mtime each draft got from the last Write or Edit of someone who is no drafter. */
const othersWrites = new Map<string, number | null>()

/** After a Write or Edit of a draft: a drafter's is recorded, anyone else's whole-file Write takes the entry out. */
async function noteWrite($: $, tool: string, path: string, agentId: string | undefined): Promise<void> {
  try {
    const file = await toolPath($, path)
    if (!DRAFT.test(file)) return
    const name = basename(file)
    const type = agentId === undefined ? '' : await agentType($, agentId)
    if (type === null) return
    if (DRAFTER.test(type)) await record($, file.slice(0, -name.length - 1), r => ({ ...r, [name]: type }))
    else {
      othersWrites.set(file, await mtime($, file))
      if (tool === 'Write') await record($, file.slice(0, -name.length - 1), ({ [name]: _gone, ...rest }) => rest)
    }
  } catch {}
}

/** What a drafter's shell command may write. */
interface Watch {
  type: string
  /** The drafts it names, by their name without `.md`; all when it names none. */
  names: string[]
  dirs: () => Promise<string[]>
  before: Map<string, number | null>
}

async function draftTimes($: $, dirs: string[], names: string[]): Promise<Map<string, number | null>> {
  const times = new Map<string, number | null>()
  for (const dir of dirs) for (const n of names) times.set(`${dir}/${n}`, await mtime($, `${dir}/${n}`))
  return times
}

/** The mtimes of the drafts a drafter's shell command may write; null for a command of another agent or one that reaches no workspace. */
async function watch($: $, command: string, agentId: string): Promise<Watch | null> {
  try {
    const cwd = await $.session.cwd()
    const own = /^.*\/\.claude\/tasks\/[^/]+/.exec(cwd)?.[0]
    if (!own && !DRAFT_NAME.test(command) && !command.includes('.claude/tasks')) return null
    const type = await agentType($, agentId)
    if (!type || !DRAFTER.test(type)) return null
    const tasks = `${await $.session.root()}/.claude/tasks`
    const ids = [...command.matchAll(/([^\s'"=`$()<>;|&]*\.claude\/tasks\/)([^\s'"/;|&()<>]+)/g)]
    const plain = ids.filter(m => !/[*?[{$`\\]|\.(?:md|json)$/.test(m[2]!))
    const named = [...(own ? [own] : []), ...plain.map(m => absolute(cwd, m[0]))]
    const dirs = async () => {
      const all = (await $.fs.list(tasks).catch(() => [])).filter(d => d.kind !== 'file').map(d => d.name)
      // behind a `cd` or a variable the command still spells the work id; with a glob or a joined id it may be any
      const spelled = all.filter(id => command.includes(id))
      const open = ids.some(m => /[*?[{$`\\]/.test(m[2]!)) || (named.length === 0 && spelled.length === 0)
      return [...new Set([...named, ...(open ? all : spelled).map(id => `${tasks}/${id}`)])]
    }
    const said = DRAFT_NAMES.filter(n => command.includes(n.slice(0, -3)))
    const names = said.length > 0 ? said : DRAFT_NAMES
    return { type, names, dirs, before: await draftTimes($, await dirs(), names) }
  } catch {
    return null
  }
}

/** Records the drafts whose mtime the drafter's command changed; an entry another drafter's own write made stays, and a file
 *  someone else's Write or Edit touched last is theirs. */
async function noteShell($: $, { type, names, dirs, before }: Watch): Promise<void> {
  try {
    for (const [path, now] of await draftTimes($, await dirs(), names)) {
      if (now === null || now === (before.get(path) ?? null) || now === othersWrites.get(path)) continue
      const name = basename(path)
      await record($, path.slice(0, -name.length - 1), r => ({ [name]: type, ...r }))
    }
  } catch {}
}

/** The command on every session start and at the first prompt of a new session id. */
async function arm($: $, start: boolean): Promise<void> {
  try {
    const sid = String(await $.session.id())
    const known = await read($, mainEdits)
    if (start || known?.sid !== sid) await $.command.register(COMMAND).catch(() => undefined)
  } catch {}
}

export function registerEditGuard(on: On): void {
  // Matchers apart from base's other start hooks: one unmatched hook per event per plugin.
  on('session.start', { cwd: /(?:)$/ }, async ($, e, next) => {
    const r = await next(e)
    await arm($, true)
    return r
  })

  on('prompt.submit', { text: /(?:)$/ }, async ($, e, next) => {
    const r = await next(e)
    await arm($, false)
    return r
  })

  // A developer's gesture only: a run another plugin or a delivered message queued grants nothing.
  on('command.run', { command: COMMAND.name }, async ($, e) => {
    const kind = e.origin.kind
    if (kind !== 'composer' && kind !== 'bridge' && kind !== 'sdk') return { text: 'base: /base-edit-direct is the developer\'s to run at the prompt' }
    const sid = String(await $.session.id())
    const model = await modelFor($, sid).catch(() => null)
    await update($, mainEdits, v => ({ ...mine(v, sid), direct: true }))
    return {
      text: model
        ? `base: direct edits allowed for this session (edit delegation: ${model}); /clear starts over.`
        : 'base: direct edits allowed for this session (edit delegation is off here); /clear starts over.',
    }
  })

  on('tool.call', { tool: TOOLS }, async ($, e, next) => {
    if (e.tool !== 'Edit' && e.tool !== 'Write' && e.tool !== 'NotebookEdit') return next(e)
    const path = e.tool === 'NotebookEdit' ? e.notebook_path : e.file_path
    let counted: { root: string; sid: string; model: string; direct: boolean } | null = null
    try {
      const root = await $.session.root()
      if (e.agentId === undefined && typeof path === 'string' && inScope(path, root)) {
        const sid = String(await $.session.id())
        const model = await modelFor($, sid)
        const cur = mine(await read($, mainEdits), sid)
        if (model && !(await escaped($, cur, model))) {
          await update($, mainEdits, v => ({ ...mine(v, sid), refused: mine(v, sid).refused + 1 }))
          await logEvent($, 'guard', `${e.tool}: main session — delegate to Agent(model: ${model})`)
          return { deny: editRefusal(model) }
        }
        if (model) counted = { root, sid, model, direct: cur.direct }
      }
    } catch {}
    const r = await next(e)
    if (r.deny !== undefined || r.isError || typeof path !== 'string') return r
    if (e.tool !== 'NotebookEdit') await noteWrite($, e.tool, path, e.agentId)
    if (!counted) return r
    try {
      const { root, sid, model, direct } = counted
      const abs = path.startsWith('/') ? path : `${root}/${path}`
      let fresh = false
      await update($, mainEdits, v => {
        const c = mine(v, sid)
        fresh = !c.files.includes(abs)
        return { ...c, n: c.n + 1, files: fresh ? [...c.files, abs].slice(-FILES_CAP) : c.files }
      })
      if (fresh) await logEvent($, 'delegate', bare(`main-session ${e.tool} of ${rel(abs, root)} (delegation: ${model}${direct ? ', direct' : ''})`))
    } catch {}
    return r
  })

  on('tool.call', { tool: /^(Read|Grep)$/ }, async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    try {
      const args = e as unknown as Record<string, unknown>
      // a Grep that prints no line: its default lists file names
      if (e.tool === 'Grep' && args.output_mode !== 'content') return next(e)
      const path = await toolPath($, e.tool === 'Read' ? args.file_path : (args.path ?? '.'))
      const folder = e.tool === 'Grep' && !DRAFT.test(path)
      const globs = typeof args.glob === 'string' ? draftGlobs(args.glob) : []
      const types = typeof args.type === 'string' ? [{ not: false, md: MARKDOWN.test(args.type) }] : []
      const d = await firstRecorded($, folder ? walked({ ...search(), paths: [path], globs, types }, '', false) : [path])
      return (d && (await draftDeny($, e.tool, rel(d.path, await $.session.root()), d.agent, folder))) ?? next(e)
    } catch {
      return next(e)
    }
  })

  on('tool.call', { tool: VIEW_TOOL }, async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    try {
      const d = await firstRecorded($, [await toolPath($, (e as unknown as Record<string, unknown>).path)])
      return (d && (await draftDeny($, 'view', rel(d.path, await $.session.root()), d.agent))) ?? next(e)
    } catch {
      return next(e)
    }
  })

  // Apart from the shell-write counter below: a `command` matcher of its own, true for every command.
  on('tool.call', { tool: 'Bash', command: /(?:)/ }, async ($, e, next) => {
    if (e.tool !== 'Bash') return next(e)
    if (e.agentId !== undefined) {
      const before = await watch($, e.command, e.agentId)
      const r = await next(e)
      if (before) await noteShell($, before)
      return r
    }
    try {
      const cwd = await $.session.cwd()
      if (!DRAFT_NAME.test(e.command) && !/\.claude\b|\btasks\b|(?:^|[\s'"/])\.\w*[*?[{]/.test(e.command) && !/\/\.claude(?:\/|$)/.test(cwd)) return next(e)
      const root = await $.session.root()
      const at = { root, home: await $.env.get('HOME') }
      const asked = new Set<string>()
      const ask = (path: string) => !asked.add(path)
      const unasked = shellReadsDraft(e.command, cwd, ask, ask, at)
      let any = false
      for (const path of asked) {
        const d = await draftRecorded($, path)
        if (!d) continue
        any = true
        const is = (p: string) => p === path
        if (shellReadsDraft(e.command, cwd, is, is, at)) return (await draftDeny($, 'Bash', rel(d.path, root), d.agent)) ?? next(e)
      }
      // a draft reached by a path no pass could place counts as one of every workspace
      if (unasked) {
        const names = DRAFT_NAMES.filter(n => e.command.includes(n))
        const d = await firstRecorded($, (names.length > 0 ? names : DRAFT_NAMES).map(n => `${root}/.claude/tasks/*/${n}`))
        if (d) return (await draftDeny($, 'Bash', rel(d.path, root), d.agent)) ?? next(e)
      }
      if (any && COPIES.test(e.command)) {
        const sid = String(await $.session.id())
        await update($, mainEdits, v => ({ ...mine(v, sid), copied: true }))
      }
      return next(e)
    } catch {
      return next(e)
    }
  })

  // A paste in a later command than the copy: refused for the rest of the session id unless it only counts.
  on('tool.call', { tool: 'Bash', command: PASTE }, async ($, e, next) => {
    if (e.agentId !== undefined || e.tool !== 'Bash') return next(e)
    try {
      const sid = String(await $.session.id())
      if (!mine(await read($, mainEdits), sid).copied || !pastes(e.command)) return next(e)
      return (await draftDeny($, 'Bash', 'the clipboard (a draft was copied to it)')) ?? next(e)
    } catch {
      return next(e)
    }
  })

  // Matched apart from progress.ts's Bash hook: the `command` field narrows this one.
  on('tool.call', { tool: 'Bash', command: SHELL_WRITE }, async ($, e, next) => {
    const r = await next(e)
    if (e.agentId !== undefined || e.tool !== 'Bash' || r.deny !== undefined || r.isError) return r
    try {
      if (SHELL_SKIP.test(e.command)) return r
      const sid = String(await $.session.id())
      if (!(await modelFor($, sid))) return r
      await update($, mainEdits, v => ({ ...mine(v, sid), shell: mine(v, sid).shell + 1 }))
    } catch {}
    return r
  })
}
