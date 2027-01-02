// What of a shell command is text for a program, not words the shell runs: pure, shared by the git-hooks guard (bash.ts: heredoc
// bodies and quoted arguments) and the drafter rule (edit.ts: heredoc bodies), with the word and separator readers both use.
// Where the parse is not certain everything stays in the text they read.

const WORD_SRC = String.raw`(?:\$'(?:[^'\\]|\\.)*'|'[^']*'|"(?:[^"\\]|\\.)*"|\\.|[^\s'"${'`'};|&<>()\\])+`
/** A shell word: quoted and bare pieces glued together. */
export const WORD = new RegExp(WORD_SRC, 'gs')
const TOKEN = new RegExp(String.raw`\d*>[>|&]?|\d*<[<>&]?<?|[()]|${WORD_SRC}`, 'gs')
export const LINE_SEP = /&&|\|\||[;\n]|(?<![<>|])&(?!>)/y
export const STAGE_SEP = /(?<!>)\|&?/y
// a CR is part of the shell's delimiter, a backslash in a quoted one is an escape: neither is read here
const START = /<<-?[ \t]*(?:'(\w[^'\r\n]*)'|"(\w[^"\\\r\n]*)"|(\w[\w.-]*))(?=$|[ \t\n;|&<>)`])/y
const KEYWORD = /^(?:[!{}]|if|then|elif|else|fi|do|done|while|until|esac|time)$/
const ASSIGN = /^\w+\+?=/
const WRAPPER = /^(?:command|env|exec|nohup|builtin|noglob|nocorrect|g?timeout|nice|ionice|stdbuf|sudo|doas|caffeinate|setsid)$/
// a wrapper's options with a value of their own that is no number
const WRAPPER_VALUED = /^-[aCgsuU]$/

// what may take a list of paths or a count on stdin and open none of them
const TEXT_FILTER = /^(?:wc|head|tail|sort|uniq|[ef]?grep|tr|cut|cat|sed|awk|tee|nl|column|rev|jq)$/
/** By text filter, the arguments that make it run a text or write a file. */
const REFUSED: Record<string, RegExp> = {
  sort: /^(?:-\w*o|--(?:o|co))/,
  sed: /^-(?![nEr]*e?$)/,
  // a `>` before a number compares, unless the program prints; a `=>` or ` ->` can only stand in a string
  awk: /^-(?![Fv])|^(?!-F|\|$).*(?:system|getline|print.*(?<!=|[^-]-)>|[|`@$]|(?<!=|[^-]-)>(?!=?\s*\d+\s*(?:[{&)]|$)))/s,
  uniq: /^--$/,
}
const SED = /^(?:(?:(?:(?:\d+|\uE003|\/(?:[^/\\\n]|\\.)*\/)(?:,(?!$)|(?=[pdq])))*[pdq]|s([/|#,])(?:(?!\1)[^\\\n]|\\.)*\1(?:(?!\1)[^\\\n]|\\.)*\1[gp\d]*)(?:;|$))+$/
const INTERPRETER = /^(?:python[\d.]*|node|bun|ruby|perl|php)$/
const LAUNCHER = /^(?:npx|bunx|pnpm|yarn|uvx?|poetry|pipenv|run|exec|dlx|-y|--yes|--no-install)$/
const SHELL = /^(?:(?:r?ba|z|da|k|mk|c|tc|fi|a)?sh|ksh\d+|\$\{?(?:SHELL|BASH|0)\}?)$/
/** The builtins and programs, apart from the shells, that run their arguments as shell text. */
const RUNS_TEXT = /^(?:eval|trap|alias|ssh|su)$/
/** The builtins that take an expanded argument as assignments (`export $(cat .env)`). */
const SETS = /^(?:export|declare|typeset|readonly|local)$/
const EXECUTOR = /^(?:ssh|su|eval|xargs|parallel|docker|podman|kubectl|osascript|expect|run-parts)$/
// a variable that names a program, a start-up file or an option of one, or one whose value the shell evaluates as arithmetic:
// setting it decides what the rest of the command runs
const REBOUND = new RegExp(`^(?:${[
  String.raw`F?PATH|f?path|CDPATH|cdpath|IFS|ZDOTDIR|BASH_ENV|ENV|PS\d|PROMPT_COMMAND|VISUAL|(?:READ)?NULLCMD`,
  String.raw`\w*(?:HOME|SHELL|PAGER|EDITOR|ASKPASS|BROWSER|_CONFIG_PATH|_CONFIG_DIR|_ADDOPTS|_PLUGINS)`,
  String.raw`LESS\w+|LD_\w+|DYLD_\w+|NODE_(?:OPTIONS|PATH)|PYTHON\w+|PERL5\w+|RUBY(?:OPT|LIB)|(?:npm|NPM)_(?:config|CONFIG)_\w+`,
  String.raw`GIT_(?!(?:AUTHOR|COMMITTER)_|TERMINAL_PROMPT$|OPTIONAL_LOCKS$|MERGE_AUTOEDIT$)\w+|GH_PATH`,
  'ARGC|COLUMNS|E?[UG]ID|FUNCNEST|HISTSIZE|KEYTIMEOUT|LINES|LISTMAX|MAILCHECK|OPTIND|RANDOM|SAVEHIST|SECONDS|SHLVL|TRY_BLOCK_\\w+',
].join('|')})$`)
const SAFE_VALUE = /^(?:PATH=(?:(?:\/opt\/homebrew|\/usr(?:\/local)?)?\/s?bin:)*\$\{?PATH\}?|\w*PAGER=(?:cat)?|\w*EDITOR=(?:true|:)|\w+=(?:-?\d*|\$[?#]))$/
// substitutions whose output is a number or a new temporary file: no text of a body
const COUNTS = /^(?:[^;&]*\|)?\s*(?:wc(?:\s+-[clmw]+)+(?:\s*<\s*[^\s<>|;&]+)?|grep\s+-[Eiwxqv]*c[Eiwxv]*(?:\s+(?:'[^']*'|"[^"$`\\]*"|[\w./-]+)){1,2}|git\s+rev-list\s+--count(?:\s+[\w@~^./]+)+|seq(?:\s+\d+)+|gh\s+\w+\s+list(?:\s+[\w./=,-]+)*\s+(?:-q|--jq)\s+['"]?length['"]?)(?:\s*\|\s*tr\s+-d\s+['"](?:\s+|\[:space:\])['"])?$/
const TEMP_FILE = /^mktemp(?:\s+-t\s+\w[\w.-]*|\s+"?(?:\/tmp|\$\{?TMPDIR(?::-\/tmp)?\}?)\/\w[\w.-]*X{3,}(?:\.\w+)?"?)?$/

interface Stage {
  words: string[]
  /** The words as written. */
  raw: string[]
  reads: string[]
  writes: string[]
  /** Part of a group, a loop or a condition, whose output another command may take. */
  grouped: boolean
  /** A `(` after a word: a function, an array or a zsh glob qualifier. */
  defines: boolean
  /** The words, apart from the first, at which a command may start with no separator before it, each with the token before it: a
   *  keyword, a parenthesis or the end of a condition (`for x do a`, `if (a) then b`, `f() a`, zsh's `if [[ a ]] b`). */
  starts: { at: number; past: string }[]
  /** How many words stand before the first `)` that closes nothing in it, else -1. */
  closes: number
}

const ESCAPES: Record<string, string> = { n: '\n', t: '\t', r: '\r', a: '\x07', b: '\b', e: '\x1b', E: '\x1b', f: '\f', v: '\v' }
/** The text of a `$'…'`. */
const ansi = (text: string) =>
  text.replace(/\\(?:x([\da-fA-F]{1,2})|u([\da-fA-F]{1,4})|U([\da-fA-F]{1,8})|([0-7]{1,3})|(.))/gs, (_m, x, u, U, octal, c) =>
    c !== undefined ? (ESCAPES[c] ?? c) : String.fromCodePoint(Math.min(octal ? parseInt(octal, 8) : parseInt(x ?? u ?? U, 16), 0x10ffff)))
const QUOTED = /\$'((?:[^'\\]|\\.)*)'|'([^']*)'|\$?"((?:[^"\\]|\\.)*)"|\\(.)/gs
export const unquoted = (word: string) => word.replace(QUOTED, (_m, e, a, b, c) => (e !== undefined ? ansi(e) : (a ?? b ?? c)))
/** The same with a `$` that expands nothing as `\uE003`. */
const literal = (word: string) =>
  word.replace(QUOTED, (_m, e, a, b, c) => b?.replace(/\\\$/g, '\uE003') ?? (e !== undefined ? ansi(e) : (a ?? c)).replace(/\$/g, '\uE003'))
export const basename = (path: string) => path.slice(path.lastIndexOf('/') + 1)

/** One pipeline stage as its words, quotes off, apart from its redirections and leading keywords. */
export function stageOf(text: string, plain = unquoted): Stage {
  const s: Stage = { words: [], raw: [], reads: [], writes: [], grouped: false, defines: false, starts: [], closes: -1 }
  let depth = 0
  let into: string[] | null = null
  let last = ''
  for (const [t] of text.matchAll(TOKEN)) {
    if (/^\d*>/.test(t)) into = s.writes
    else if (/^\d*</.test(t)) into = t.endsWith('<>') ? s.writes : s.reads
    else if (t === '(' || t === ')') {
      s.grouped = true
      if (t === '(' && s.words.length > 0) s.defines = true
      if (t === ')' && depth === 0 && s.closes < 0) s.closes = s.words.length
      depth = Math.max(0, depth + (t === '(' ? 1 : -1))
      if (t === ')' || !last.endsWith('=')) s.starts.push({ at: s.words.length, past: t })
    } else {
      const word = plain(t)
      if (into) {
        // `2>&1`; another descriptor (`>&3`) is a file of unknown name
        if (!last.endsWith('&') || !/^[12-]$/.test(word)) into.push(word)
      } else if (s.words.length === 0 && KEYWORD.test(t)) s.grouped = true
      else {
        s.words.push(word)
        s.raw.push(t)
        if (KEYWORD.test(t) || t === ']]' || t === SUM) s.starts.push({ at: s.words.length, past: t })
      }
      into = null
    }
    last = t
  }
  const at = s.words.length - program(s.words).length
  if (s.words[at]) s.words[at] = s.words[at]!.replace(/^(?:\/usr(?:\/local)?|\/opt\/homebrew)?\/bin\//, '')
  if (s.words[at] === 'tee') {
    const operands = s.words.splice(at + 1)
    const end = operands.indexOf('--')
    s.writes.push(...operands.filter((w, i) => (!/^-/.test(w) || (end >= 0 && i > end)) && !w.includes('\uE000')))
    s.words.push(...operands.filter(w => w.includes('\uE000')))
  }
  return s
}

/** The words from the program on: assignments and wrappers with their options (`LC_ALL=C`, `env`, `timeout 5`) off. */
export function program(words: string[]): string[] {
  let i = 0
  for (let wrapped = false; i < words.length; i++) {
    const w = words[i]!
    if (wrapped && words[i - 1] === 'command' && /^-[pvV]*[vV]/.test(w)) return []
    if (WRAPPER.test(w)) wrapped = true
    else if (wrapped && WRAPPER_VALUED.test(w)) i++
    else if (!ASSIGN.test(w) && !(wrapped && /^-.|^\d[\d.]*[smhd]?$/.test(w))) break
  }
  return words.slice(i)
}

/** A `((…))` command. */
const SUM = '\uE002'
// `\uE004` after a mark: the word is the body itself (`"$(cat <<EOF …)"`), not a stdin
const mark = (n: number) => `\uE000${n}\uE001`
const isMark = (w: string) => /^\uE000\d+\uE001$/.test(w)

/** A backslash-newline of an unquoted body joins two lines before the shell looks for the delimiter: the end may be another one. */
const splitsEnd = (body: string, end: string) =>
  body.endsWith('\\\n') || (body.includes('\\\n') && body.replace(/\\\n\t*/g, '').split('\n').some(l => l.replace(/^\t+/, '') === end))

interface Span { start: number; end: number }
interface Body extends Span { stop: number; quoted: boolean }
interface Parsed {
  bodies: Body[]
  /** The pipelines outside a substitution. */
  main: Stage[][]
  all: Stage[][]
  /** The outermost substitutions as written, a line each. */
  raw: string
  /** The outermost quoted strings with no substitution in them. */
  strings: Span[]
  /** It holds a `<(…)`, a `>(…)` or zsh's `=(…)`: what reads or writes a text there is not certain. */
  files: boolean
}

const BODIES_CAP = 100
const DEPTH_CAP = 500
const MASKED = /[\s'"`;|&<>()#\\${}]/g
/** An expansion or a subscript as one word: no character in it ends the word, a command or a string. */
const masked = (text: string) => text.replace(MASKED, c => String.fromCharCode(0xe100 + (c.charCodeAt(0) & 0xff)))
const unmasked = (text: string) => text.replace(/[\uE100-\uE1FF]/g, c => String.fromCharCode(c.charCodeAt(0) - 0xe100))
/** In an expansion, a quoted text or a group that ends it at the same place in each shell, whether its quotes and braces count or not. An
 *  escape in a `$'…'` is one of a control character: bash 3.2 may read the character of another one (`\x24`) as syntax. */
const PLAIN = /'[^'"`$\\{}]*'|\$'(?:[^'"`$\\{}]|\\(?:[abefnrtvE]|x[01][\da-fA-F]|0[0-3][0-7]))*'/y
const PLAIN_LAST = /(?:'[^'"`$\\]*'|\{[\w ,.:/-]*\})(?=\})/y
/** The heredocs, pipelines and substitutions of `command`; null when their ends, or those of a word or a command, are not
 *  certain. `inBody` reads it as the text of an unquoted heredoc: only substitutions count. */
function read(command: string, inBody = false): Parsed | null {
  const open: string[] = []
  const pending: { end: string; tabs: boolean; quoted: boolean }[] = []
  const bodies: Body[] = []
  const subs: string[] = []
  const strings: Span[] = []
  const quotes: number[] = []
  let ran = -1
  let raw = ''
  const outer: { out: string; at: number }[] = []
  let out = ''
  let from = 0
  // the character before `from` as the words read it
  let tail = ''
  let escaped = -2
  let sure = true
  let files = false
  const outside: string[] = []
  const skipTo = (i: number, last: string) => {
    from = i
    tail = last
  }
  const enter = (kind: string, at: number, size: number) => {
    open.push(kind)
    outer.push({ out: out + command.slice(from, at), at })
    out = ''
    skipTo(at + size, '')
  }
  /** An expansion or a subscript, from its `${` or `[` to its end. */
  const hold = (kind: string, i: number) => {
    open.push(kind)
    outside.push(out + command.slice(from, i + kind.length))
    out = ''
    skipTo(i + kind.length, kind)
  }
  const release = (i: number) => {
    open.pop()
    out = outside.pop()! + masked(out + command.slice(from, i)) + command[i]
    skipTo(i + 1, command[i]!)
  }
  const inString = () => {
    let i = open.length - 1
    while (open[i] === '${') i--
    return open[i] === '"'
  }
  /** Where the plain text or group at `i` of an expansion ends, else 0. */
  const plainEnd = (i: number) => {
    PLAIN.lastIndex = PLAIN_LAST.lastIndex = i
    return PLAIN.test(command) ? PLAIN.lastIndex : open[open.length - 2] !== '${' && PLAIN_LAST.test(command) ? PLAIN_LAST.lastIndex : 0
  }
  const leave = (i: number, size: number) => {
    const inner = out + command.slice(from, i)
    const { out: before, at } = outer.pop()!
    const body = /^\s*cat\s+(\uE000\d+\uE001)\s*$/.exec(inner)?.[1]
    // the `)` of a case arm ends no substitution
    if (/(?:^|[\s;&|(])case\s/.test(inner) || pending.length > 0) sure = false
    const arithmetic = open.pop() === '(('
    if (!arithmetic && !body) subs.push(inner)
    out = before + (arithmetic ? (command[at] === '(' ? `${SUM} ` : '1') : body ? `${body}\uE004` : standIn(inner.trim()))
    ran = i + size
    skipTo(ran, arithmetic ? ' ' : '_')
    if (outer.length === 0) raw += `${command.slice(at, from)}\n`
  }
  const quote = (kind: string, at: number) => {
    open.push(kind)
    quotes.push(at)
  }
  const unquote = (i: number) => {
    open.pop()
    const start = quotes.pop()!
    if (start < ran) return
    while (strings.length > 0 && strings[strings.length - 1]!.start > start) strings.pop()
    strings.push({ start, end: i + 1 })
  }
  for (let i = 0; i < command.length && sure; i++) {
    const c = command[i]
    const top = open[open.length - 1]
    const text = top === '"' || (inBody && !top)
    const before = () => (i > from ? command[i - 1]! : tail)
    if (open.length > DEPTH_CAP) return null
    // backticks take one level of backslashes off
    if (c === '\\' && open.includes('`')) return null
    if (c === "'" && (top === c || top === "$'")) unquote(i)
    else if (top === "'") continue
    else if (c === '\\') {
      const next = command[i + 1] ?? ''
      if (next === '\n') {
        const last = before()
        out += command.slice(from, i)
        skipTo(i + 2, last)
      } else if ((top ? /\($/.test(top) : !inBody) && /[<>|&]/.test(next)) {
        // quoted, so that it is no part of the operator after it (`echo \>& x`)
        out += `${command.slice(from, i)}"${next}"`
        skipTo(i + 2, next)
      }
      i++
      if (next !== '\n') escaped = i
    } else if (top === "$'") continue
    else if (c === '`') {
      if (top === '`') leave(i, 1)
      else if (open.includes('`')) return null
      else enter('`', i, 1)
    } else if (c === '"' && !(inBody && !top)) {
      if (top === '"') unquote(i)
      else quote('"', i)
    } else if (command.startsWith('$(', i)) {
      const size = command[i + 2] === '(' ? 3 : 2
      enter(size === 3 ? '((' : '$(', i, size)
      i += size - 1
    } else if (inBody && !top) continue
    // zsh's `${(j:}:)X}`: a delimiter may be a character that ends something else
    else if (command.startsWith('$[', i) || command.startsWith('${(', i)) return null
    else if (command.startsWith('${', i)) hold('${', i++)
    else if (text) continue
    else if (top === '${' && (c === '{' || (/^\$?'/.test(command.slice(i, i + 2)) && inString())) && plainEnd(i) > 0) i = plainEnd(i) - 1
    // in `"${…}"` a `'` quotes after some operators only; a no-break space ends no word in a shell; zsh's `>&|`
    else if (((c === "'" || command.startsWith("$'", i)) && inString()) || /[^\S \t\r\n]/.test(c!) || (c === '|' && /^>&$/.test(command.slice(Math.max(0, i - 2), i)))) return null
    else if (c === "'") quote("'", i)
    else if (command.startsWith("$'", i)) {
      // `$$'…'`: the process id and a plain quote
      if (command[i - 1] === '$' && escaped !== i - 1) return null
      quote("$'", i++)
    } else if ((c === '{' && top === '${') || (top === '[' && /[;|&<>()\n]/.test(c!))) return null
    else if (c === '[' && top !== '${' && top !== '((' && /[\w$]/.test(before())) hold('[', i)
    else if (c === '}' || c === ']') {
      if (top === (c === '}' ? '${' : '[')) release(i)
    } else if (c === '(') {
      // `$\<newline>(`
      if (before() === '$') return null
      if (/[<>]/.test(before()) || /(?:^|[\s;|&(<>])=$/.test(command.slice(Math.max(0, i - 2), i))) {
        files = true
        enter('$(', i, 1)
      } else if (command[i + 1] === '(') enter('((', i++, 2)
      else open.push('(')
    } else if (c === ')') {
      // `$((a); b)`: a subshell, no arithmetic
      if (top === '((' && command[i + 1] !== ')') return null
      if (top === '((') leave(i++, 2)
      else if (top === '$(') leave(i, 1)
      else if (top === '(') open.pop()
    } else if (top === '((' || top === '${') continue
    else if (c === '#' && /^$|[\s;|&()]/.test(before()) && escaped !== i - 1) {
      // zsh's `*(#qN)`
      if (before() === '(' && /[^\s;|&(]/.test(command[i - 2] ?? ' ')) return null
      const nl = command.indexOf('\n', i)
      out += command.slice(from, i)
      skipTo(nl < 0 ? command.length : nl, '')
      i = from - 1
    } else if (command.startsWith('<<<', i)) i += 2
    else if (command.startsWith('<<', i)) {
      START.lastIndex = i
      const m = START.exec(command)
      if (!m || inBody || bodies.length + pending.length >= BODIES_CAP) return null
      out += `${command.slice(from, i)} ${mark(bodies.length + pending.length)} `
      pending.push({ end: (m[1] ?? m[2] ?? m[3])!, tabs: m[0][2] === '-', quoted: m[3] === undefined })
      i += m[0].length - 1
      skipTo(i + 1, ' ')
    } else if (c === '\n' && pending.length > 0) {
      out += command.slice(from, i + 1)
      let at = i + 1
      for (const h of pending.splice(0)) {
        const start = at
        const line = new RegExp(`(?<![^\\n])${h.tabs ? '\\t*' : ''}${h.end.replace(/\W/g, '\\$&')}(?![^\\n])`, 'g')
        line.lastIndex = at
        const last = line.exec(command)
        if (!last || (!h.quoted && splitsEnd(command.slice(start, last.index), h.end))) return null
        at = Math.min(line.lastIndex + 1, command.length)
        bodies.push({ start, stop: last.index, end: at, quoted: h.quoted })
      }
      skipTo(at, '\n')
      i = at - 1
    }
  }
  if (!sure || open.length > 0 || pending.length > 0) return null
  const main = inBody ? [] : pipelines(out + command.slice(from))
  return { bodies, main, all: [...main, ...subs.flatMap(pipelines)], raw, strings, files }
}
/** The same; null where it is not certain too what a program reads or writes. */
function parse(command: string, inBody = false): Parsed | null {
  const parsed = read(command, inBody)
  return parsed?.files ? null : parsed
}

const pipelines = (text: string): Stage[][] =>
  splitUnquoted(text.replace(/(\|&?|&&)[ \t]*\n\s*/g, '$1 '), LINE_SEP).map(line => splitUnquoted(line, STAGE_SEP).map(s => stageOf(s, literal)))

/** The word a substitution becomes: a number, a document's path, `$__` for any other text. */
const standIn = (inner: string) => (inner.length > 300 || inner.includes('\n') ? '$__' : COUNTS.test(inner) ? '1' : TEMP_FILE.test(inner) ? '/tmp/_.md' : '$__')

/** Where the words of a shell or an interpreter name a real script file, else 0. */
function scriptAt(words: string[]): number {
  const head = words[0] ?? ''
  let i = 1
  if (/^(?:ba|z|da)?sh$/.test(head)) {
    if (/^-[enuvx]+$/.test(words[1] ?? '')) i++
    return /\.(?:ba|z)?sh$/.test(words[i] ?? '') ? i : 0
  }
  // options that take no value: past any other one, the next word may not be the script
  while (/^--(?:no-warnings|experimental-strip-types|test)$/.test(words[i] ?? '') || (head.startsWith('python') && /^-[BEIOPSsu]+$/.test(words[i] ?? ''))) i++
  return INTERPRETER.test(head) && /^(?!\/dev\/).*\.(?:[cm]?[jt]s|py|rb|pl|php)$/.test(words[i] ?? '') ? i : 0
}
// a script that runs the code it is given
const CODE_RUNNER = /(?:^|\/)(?:manage\.py$|(?:node_modules|site-packages)\/)|^(?:shell(?:_plus)?|repl|console|exec|eval)$/
/** An interpreter with a real script file: its stdin and arguments are that script's data. */
const runsScript = (words: string[]) => INTERPRETER.test(words[0] ?? '') && scriptAt(words) > 0 && !words.slice(1).some(w => CODE_RUNNER.test(w))

const assigns = ({ words }: Stage) => words.length > 0 && words.every(w => ASSIGN.test(w))
const toFile = (path: string) => !/^\/dev\/(?:null|stdout|stderr)$/.test(path)
const refs = (w: string) => [...w.matchAll(/\$\{?[#!]?(\w+)/g)].map(m => m[1]!)
/** What the command gives its variables, by assignments and `for` lists. */
function valuesOf(stages: Stage[], values = new Map<string, string[]>()): Map<string, string[]> {
  const add = (name: string, value: string) => {
    const known = values.get(name)
    if (known) known.push(value)
    else values.set(name, [value])
  }
  for (const { words } of stages) {
    const sets = words.some(w => /^(?:read|printf|mapfile|readarray|getopts|vared)$/.test(w))
    for (const w of words) {
      const [, name, more] = /^(\w+)(\+?=)/.exec(w) ?? []
      // `$`: a value that the command does not show
      if (name) add(name, more === '=' ? w.slice(name.length + 1) : '$')
      else if (sets && /^[a-zA-Z_]\w*$/.test(w)) add(w, '$')
      if (w.includes('${')) for (const m of w.matchAll(/\$\{(\w+):?=/g)) add(m[1]!, '$')
    }
    // `for x in a b`, zsh's `for x (a b)`; `for x do` takes the arguments
    if (/^(?:for|foreach|select)$/.test(words[0] ?? '') && words[2] !== 'do') for (const w of words.slice(words[2] === 'in' ? 3 : 2)) add(words[1]!, w)
  }
  return values
}

/** An argument of a text filter whose expansion may add an option nobody read: one that starts with an expansion, one in an
 *  option's name, a brace list. */
const hidesOption = (args: string[], raw: string[]) =>
  args.some((w, i) => {
    const bare = raw[i]!.replace(QUOTED, 'q')
    if (/\{.*(?:,|\.\.)/s.test(bare) && /^-|[{,]-/.test(w)) return true
    if (/^-[^=\s$]*\$/.test(w) && refs(w).some(n => /^__?$/.test(n))) return true
    if (!/\$/.test(bare) && !/^\$/.test(w)) return false
    // `$X--exec=…` with nothing in X
    const lead = /^((?:\$\w+|\$\{[^}]*\})+)-/.exec(w)?.[1]
    if (lead && refs(lead).every(n => n !== '_')) return true
    // `${X#…-…}` may leave a text with a dash
    return /\$__/.test(w) || [...w.matchAll(/\$\{#?\w+([^}]+)\}?/g)].some(m => m[1]!.replace(/^:?-/, '').includes('-'))
  })

/** An assignment that changes no program. */
const setsData = (w: string) => ASSIGN.test(w) && (SAFE_VALUE.test(w) || !REBOUND.test(/^\w+/.exec(w)![0]))

const headOf = (words: string[]) => program(words)[0] ?? ''
/** The words past a package runner: `npx tsc`, `yarn run eslint`. */
const tool = (words: string[]) => words.slice(words.findIndex(w => !LAUNCHER.test(w)))

/** Whether a pipeline stage is a text filter that hands on or prints what it reads, and neither runs any of it nor saves it to a file. */
export function onlyPrints(text: string): boolean {
  const s = stageOf(text, literal)
  const words = program(s.words)
  const [head = '', ...args] = words
  if (!TEXT_FILTER.test(head)) return false
  const before = s.words.slice(0, s.words.length - words.length)
  if (!before.every(w => WRAPPER.test(w) || setsData(w) || /^(?:-[kn]|\d[\d.]*[smhd]?)$/.test(w))) return false
  if (head in REFUSED && hidesOption(args, s.raw.slice(s.raw.length - args.length))) return false
  if (args.some(w => (REFUSED[head] ?? /^--out/).test(w))) return false
  if (head === 'sed') {
    const scripts = args.filter((_w, i) => /^-[nEr]*e$/.test(args[i - 1] ?? ''))
    if (!(scripts.length > 0 ? scripts : [args.find(w => !/^-/.test(w)) ?? '']).every(w => SED.test(w))) return false
  }
  // uniq writes its second operand
  const copies = head === 'uniq' ? args.filter(w => !/^-./.test(w)).flatMap(w => w.split(/\s+/)).slice(1) : []
  return ![...copies, ...s.writes].some(toFile)
}

/** What the shell runs in a body while it expands it; null when the ends of its substitutions are not certain. */
const expansions = (command: string, b: Body) =>
  parse(b.quoted ? '' : command.slice(b.start, b.stop).replace(/\\(\n|.)/gs, (m, c) => (c === '\n' ? '' : m)), true)

const executes = (head: string) => SHELL.test(head) || INTERPRETER.test(head) || EXECUTOR.test(head) || /^[$~./]|^source$/.test(head)
/** A shell or an interpreter, also behind a wrapper or a package runner (`npx tsx`, `uv run`), that runs its stdin or an
 *  argument, not a script file; a variable or a body as the program is one. */
const runsInput = (s: Stage) => {
  const all = program(s.words.filter(w => !isMark(w)))
  const rest = tool(all)
  const words = /^(?:uv|poetry|pipenv)$/.test(all[0] ?? '') && (!rest[0] || rest[0] === '-') ? ['python', ...rest] : rest
  const head = words[0] ?? ''
  if (SHELL.test(head) || /^(?:source|\.)$/.test(head)) return !words[1] || /^-|^\/dev\/|\uE000|^\$__?$/.test(words[1])
  if (/^(?:tsx|ts-node|deno)$/.test(head)) return !words.some(w => /\.[cm]?[jt]sx?$/.test(w))
  return INTERPRETER.test(head) ? !runsScript(words) : EXECUTOR.test(head) || /^\$[^/]*$|\uE004/.test(head) || (head === '' && /^(?:sudo|doas)$/.test(s.words[0] ?? ''))
}

/** Whether a shell or an interpreter in the command runs the body marked `n`. */
function isRun(n: number, { all, main }: Parsed): boolean {
  const holds = (s: Stage) => s.words.some(w => w.includes(mark(n)))
  const own = main.find(p => p.some(holds))
  if (!own) return true
  const from = own.slice(own.findIndex(holds))
  const rest = all.filter(p => p !== own)
  if (from.some(runsInput) || rest.some(p => p.slice(1).some(runsInput) && from.some(s => s.grouped))) return true
  // `done <<EOF`, `} <<EOF`: the loop runs or prints the files the lines name, or a shell in the group runs them
  const usesLine = (s: Stage) => (executes(headOf(s.words)) || /^(?:cat|bat|less|more|head|tail|nl|sed|g?awk|jq)$/.test(headOf(s.words))) && [...s.words, ...s.reads].some(w => w.includes('$'))
  if (from[0]!.words.every(isMark) && rest.some(p => p.some(s => runsInput(s) || usesLine(s)))) return true
  const names = assigns(from[0]!) ? ['\0'] : from.flatMap(s => s.writes).filter(toFile).map(basename)
  const reaches = (s: Stage) => /^(?:xargs|parallel)$/.test(headOf(s.words)) ||
    [...s.words, ...s.reads].some(w => names.some(f => w.toLowerCase().includes(f.toLowerCase())) || /[$`*?[{]/.test(basename(w)))
  return names.length > 0 && rest.some(p => p.some(s => executes(headOf(s.words))) && p.some(reaches))
}

/** Each git command with a word of more than one line, on one line without its message: a flag after the message stays in sight. */
function gitLines(all: Stage[][]): string[] {
  return all.flat().flatMap(({ words: every }) => {
    if (!every.some(w => /[\n\uE000]|\$_/.test(w))) return []
    // past a case pattern, a function's head or a wrapper
    const at = every.findIndex(w => basename(w) === 'git')
    const line = every.slice(at + 1).map((w, i) =>
      /^(?:-[a-ln-zA-EG-Z]*[mF]|--message|--file)$/.test(every[at + i]!) ? 'x' : (/^(-[a-ln-zA-EG-Z]*[mF])./s.exec(w)?.[1] ?? (/^[\w@%+=:,./~^\\-]+$/.test(w) ? w : 'x')))
    return at < 0 ? [] : [`git ${line.join(' ')}`]
  })
}

/** The pipelines of the texts of more than one line that name git: `bodies`, and the words of `stages`, also with the escapes of a
 *  `"…"` off. */
function linesGiven(bodies: string[], stages: Stage[]): Stage[][] {
  const named = (t: string) => t.includes('\n') && /\bgit\b/.test(t)
  const words = stages.flatMap(s => [...s.words, ...s.reads]).filter(named).map(w => unmasked(w.replace(ASSIGN, '')).replace(/\uE003/g, '$'))
  let left = TEXT_CAP
  return [...new Set([...bodies.filter(named), ...words, ...words.map(w => w.replace(/\\(["\\`])/g, '$1'))])]
    .filter(t => (left -= t.length) >= 0).flatMap(t => read(t)?.all ?? [])
}

/** `command` with each span as its text; the spans stand in order. */
function replaced(command: string, edits: (Span & { text: string })[]): string {
  let at = 0
  let out = ''
  for (const e of edits) {
    out += command.slice(at, e.start) + e.text
    at = e.end
  }
  return out + command.slice(at)
}

/** The pipelines with each stage cut past the end of a condition, a loop's head or a group: there another command starts. */
function restarted(pipeline: Stage[]): Stage[][] {
  const all: Stage[][] = [[]]
  for (const s of pipeline) {
    const cuts = new Set([0])
    let next = 0
    for (const { at, past } of s.starts) {
      if (!/^(?:[)}]|\]\]|\uE002)$/.test(past)) continue
      next = Math.max(next, at)
      while (next < s.words.length && (isMark(s.words[next]!) || KEYWORD.test(s.words[next]!))) next++
      if (next < s.words.length) cuts.add(next)
    }
    ;[...cuts].forEach((at, i, each) => {
      const piece = { ...s, words: s.words.slice(at, each[i + 1]) }
      if (i > 0) all.push([piece])
      else all[all.length - 1]!.push(piece)
    })
  }
  return all
}

/** For the drafter rule: the command without the heredoc bodies that no shell or interpreter in it runs. */
export function withoutHeredocs(command: string): string {
  const parsed = command.includes('<<') ? parse(command) : null
  // `main` leads `all`, and isRun tells the pipelines of the two apart by identity
  if (parsed) {
    const main = parsed.main.flatMap(restarted)
    Object.assign(parsed, { main, all: [...main, ...parsed.all.slice(parsed.main.length).flatMap(restarted)] })
  }
  // `C=x.cjs; node $C <<EOF`: the script file is known
  const values = valuesOf(parsed?.all.flat() ?? [])
  for (const s of parsed?.all.flat() ?? [])
    s.words = s.words.map(w => {
      const [path, ...more] = values.get(/^\$\{?(\w+)\}?$/.exec(w)?.[1] ?? '') ?? []
      return path && more.length === 0 && /^(?!\$__?$)[\w./~@+${}-]+$/.test(path) ? path : w
    })
  if (!parsed) return command
  return replaced(command, parsed.bodies.flatMap((b, n) => {
    const text = isRun(n, parsed) ? null : expansions(command, b)?.raw
    return text == null ? [] : [{ ...b, text }]
  }))
}

type Known = (w: string) => string
/** Reads a word with the variables that the command gives one short, plain value. */
const readerOf = (values: Map<string, string[]>): Known => w => {
  let text = w
  // a value may name another variable
  for (let i = 0; i < 5 && text.includes('$'); i++) {
    const next = text.replace(/\$(?:(\w+)|\{(\w+)\})/g, (m, name, braced) => {
      const list = values.get(name ?? braced)
      const value = list?.length === 1 ? list[0]! : ''
      return value.length < 300 && /^[\w./~@+${}-]+$/.test(value) ? value : m
    })
    if (next === text || next.length > w.length + 1000) break
    text = next
  }
  return text
}

const STARTS_CAP = 50
const ASSIGNED = /^\w+(?:\[.*\])?\+?=/s
/** The commands that a stage may run: from each place where one may start, past assignments, keywords and wrappers, without the marks
 *  of its stdin. A path after a wrapper's option may be its value or the program, so it counts as one (`stdbuf -o L ./x`). An empty
 *  one: nothing but a wrapper or a redirection. */
function commandsOf(s: Stage, known: Known): string[][] {
  const found: string[][] = []
  // a pattern: what may be any program
  const unknown = [['*'], ['*']]
  if (s.starts.length > STARTS_CAP) return unknown
  for (const start of new Set([0, ...s.starts.map(({ at }) => at)])) {
    const words = s.words.slice(start).filter((w, i, all) => !isMark(w) && !(/^\d+$/.test(w) && isMark(all[i + 1] ?? ''))).map(known)
      .flatMap((w, i, all) => (/^(?:-\w*S|--split-string)$/.test(all[i - 1] ?? '') ? w.split(/\s+/) : [w]))
    let wrapper = ''
    let ended = false
    let first = true
    for (let i = 0; i < words.length && !ended; i++) {
      const w = words[i]!
      if (wrapper === 'command' && /^-[pvV]*[vV]/.test(w)) break
      if (WRAPPER.test(basename(w)) || /^(?:time|coproc)$/.test(basename(w))) wrapper = basename(w)
      else if (!KEYWORD.test(w) && !ASSIGNED.test(w) && !((wrapper || start === 0) && /^-/.test(w)) && !(wrapper && /^\d[\d.]*[smhd]?$/.test(w))) {
        if (first || /[/$\uE000]|^(?:\.|source)$/.test(w)) found.push(words.slice(i))
        if (found.length > STARTS_CAP) return unknown
        first = false
        ended = !(wrapper && /^-[^=]*$/.test(words[i - 1] ?? ''))
      }
    }
    if (!ended) found.push([])
  }
  return found
}

/** Whether the shell makes the name of the program: of a variable, a substitution, a glob, a brace list or zsh's `=sh`. */
const isMade = (head: string) => /^[$\uE000]|[$\uE000][^/]*$/.test(head) || isPattern(head)
/** `/bin/s[h]`, `{bash,-s}`, `=sh`, zsh's `{cmd}`; not `[`, `[[`. */
const isPattern = (head: string) => /^=|[*?[{]/.test(head.replace(/\$\{[^}]*\}?|\$\?|^\[\[?$/g, ''))

/** Where the words of a command name a shell or a builtin that runs text: at any place, for a program may start one
 *  (`docker exec c sh`); a text filter starts none. A program of unknown name may be a shell. */
function shellsAt(words: string[]): number[] {
  const head = words[0] ?? ''
  const made = isMade(head) || /^(?:source|\.)$/.test(head)
  if (!made && TEXT_FILTER.test(basename(head))) return []
  // `rg --pre` runs a program
  if (basename(head) === 'rg' && !words.some(w => /^--pre|[$\uE000]/.test(w))) return []
  const found = words.flatMap((w, i) => {
    const path = w.replace(/^(?:--[\w-]+)?=|\$\{\w+:?-([^{}]*)\}/g, '$1')
    return (i > 0 || !made) && (SHELL.test(basename(path)) || RUNS_TEXT.test(basename(path)) || /\bbin\/[^/]*[*?[{]/.test(path)) ? [i] : []
  })
  return made ? [0, ...found.slice(0, 9)] : found[0] === 0 ? [0] : found.slice(0, 9)
}

/** How many words after a shell's name are its options, with the values of those that take one. */
function optionsOf(words: string[]): number {
  let i = 0
  while (/^[-+]/.test(words[i] ?? '')) i += /^(?:[-+][a-z]*o|--(?:rcfile|init-file|emulate))$/i.test(words[i]!) ? 2 : 1
  return i
}
const RUNS_ARGUMENT = /^-[a-z]*c/i

/** The texts on the command line that a shell named in `words` runs. */
function textsFor(words: string[]): string[] {
  return shellsAt(words).flatMap(at => {
    const name = basename(words[at]!)
    const rest = words.slice(at + 1)
    if (name === 'alias') return rest.map(w => w.slice(w.indexOf('=') + 1))
    // the command may start at any word: `ssh -p 1 host ls`, `su bob -c ls`
    if (/^(?:ssh|su)$/.test(name)) return rest.slice(0, 9).map((w, i) => (name === 'su' ? w : rest.slice(i).join(' ')))
    const end = optionsOf(rest)
    if (RUNS_TEXT.test(name)) return [rest.slice(end).join(' ')]
    return rest.slice(0, end).some(w => RUNS_ARGUMENT.test(w)) ? [rest[end] ?? ''] : []
  })
}

const TEXT_CAP = 300_000
/** How many words all the commands of a command line may have together, one in several commands counted in each. */
const WORDS_CAP = 200_000
/** Adds to `all` the pipelines of the texts on the command line that a shell in it runs (`sh -c "…"`, `eval "…"`), and theirs; false
 *  where the parse of one is not certain or there is too much to read. */
function addTexts(all: Stage[][], values: Map<string, string[]>, known: Known): boolean {
  let left = TEXT_CAP
  let words = WORDS_CAP
  let sure = true
  for (const pipeline of all)
    for (const s of pipeline) {
      words -= s.starts.length * s.words.length
      const commands = words < 0 ? [] : commandsOf(s, known)
      for (const c of commands) words -= c.length
      if (words < 0) return false
      for (const text of commands.flatMap(textsFor).map(w => w.replace(/\uE003/g, '$'))) {
        left -= text.length
        const parsed = left < 0 ? null : read(text)
        if (!parsed || parsed.files) sure = false
        for (const p of [...(parsed?.all ?? []), ...(parsed?.bodies ?? []).flatMap(b => expansions(text, b)?.all ?? [])]) {
          all.push(p)
          valuesOf(p, values)
        }
      }
    }
  return sure
}

const NAMES_CAP = 50
/** The name of a file in lower case, each part that the command does not show, or that has more than one spelling (`é`), as one `$`;
 *  without the `!` of zsh's `>!f`. */
function fileName(path: string): string {
  const name = basename(path.replace(/\$\{[^}]*\}?|\$(?:\w+|[@*])|\uE000\d+\uE001\uE004?|[^\x00-\x7f]/g, '$')).replace(/^!|\$(?=\$)/g, '').toLowerCase()
  return name.length > 255 ? '$' : name
}
/** Whether two such names may be one file, by what follows the last `$` of each. */
const mayBe = (a: string, b: string) => {
  if (!a.includes('$') && !b.includes('$')) return a === b
  const [x, y] = [a, b].map(n => n.slice(n.lastIndexOf('$') + 1)) as [string, string]
  return x.endsWith(y) || y.endsWith(x)
}

/** Whether a shell in the command is given a text that its own line does not show: a heredoc body, a file the command writes or an
 *  expansion, as its stdin, its argument, its script file or the command itself. A program of unknown name may be a shell. */
function feedsShell(all: Stage[][], values: Map<string, string[]>, known: Known): boolean {
  const stages = all.flat()
  const names = new Map<string, string[]>()
  const namesOf = (path: string): string[] => {
    const text = known(path)
    const seen = names.get(text)
    if (seen) return seen
    const each = values.get(/^\$\{?(\w+)\}?$/.exec(text)?.[1] ?? '') ?? [text]
    // unquoted, a value with blanks is several files
    const list = each.length > NAMES_CAP ? ['$'] : each.flatMap(v => [v, ...(/\s/.test(v) ? v.split(/\s+/) : [])]).map(v => fileName(known(v)))
    names.set(text, list)
    return list
  }
  const commands = new Map(stages.map(s => [s, commandsOf(s, known)]))
  const teed = stages.filter(s => commands.get(s)!.some(([head]) => basename(head ?? '') === 'tee')).flatMap(s => s.raw.filter(w => !isMark(w)).map(literal)).filter(w => basename(known(w)) !== 'tee')
  const found = new Set([...stages.flatMap(s => s.writes), ...teed].filter(toFile).flatMap(namesOf).filter(Boolean))
  const wrote = found.has('$') || found.size > NAMES_CAP ? ['$'] : [...found]
  const isWritten = (path: string) => namesOf(path).some(n => wrote.some(w => mayBe(w, n)))
  const unseen = (w: string) => /[$\uE000]/.test(known(w))
  // a blank: the text of a `<<<`
  const given = (s: Stage) => s.words.some(isMark) || s.reads.some(r => /\s/.test(r) || unseen(r) || isWritten(r))
  const own = new Set(stages.flatMap(({ words, defines }) => {
    const [head = '', ...rest] = words
    if (head === 'alias') return rest.map(w => w.split('=')[0]!)
    // zsh's `function f g {`, `f g() {`
    return head === 'function' ? rest.slice(0, rest.indexOf('{') < 0 ? 9 : rest.indexOf('{')) : defines && !ASSIGN.test(head) ? words.slice(0, 9) : []
  }))
  // `case $x in *.a|*.b) …;; *.c) …`: the patterns, each a stage's first word, are no glob that names a program
  const isCase = (s: Stage) => s.words[0] === 'case'
  const arms = new Set(!stages.some(isCase) ? [] : all.flatMap(p => {
    const lead = p.slice(0, p.findIndex(s => s.closes === 1) + 1)
    return lead.every(s => isCase(s) || ((s.closes === 1 || s.words.length === 1) && !given(s))) ? lead : []
  }))
  // what follows the `)` is a command of its own; the word before it may be one too (`(a; $X)`)
  for (const s of arms) commands.get(s)![0]!.splice(1)
  // `{ …; } <<EOF`, `… | while`, `exec < f`, `f <<EOF`: the stdin of what stands in or after it, or in the function
  const shared = all.some(p => p.some((s, i) => (i > 0 && s.grouped && !arms.has(s)) || ((i > 0 || given(s)) && commands.get(s)!.some(([head]) => (head === undefined ? given(s) : own.has(head))))))
  // zsh's `>! f cmd`: in bash the file is `!`
  if (stages.some(s => s.writes.includes('!'))) return true
  // a start-up file of each shell that starts after it
  if (wrote.length > 0 && stages.some(s => s.words.some(w => /^(?:BASH_ENV|ZDOTDIR)=/.test(w) || (/^ENV=/.test(w) && (unseen(w) || isWritten(w.slice(4))))))) return true
  // a file that the command writes and makes executable is one to run, by whatever program; one of unknown name only beside such a write
  const isMadeRunnable = (path: string) => namesOf(path).some(n => (n !== '$' || wrote.includes('$')) && wrote.some(w => mayBe(w, n)))
  if (stages.some(s => {
    const args = s.words.slice(s.words.findIndex(w => basename(w) === 'chmod'))
    return basename(args[0] ?? '') === 'chmod' && args.some(w => /^[0-7]*[1357][0-7]*$|[+=]\w*x/.test(w)) && args.some(isMadeRunnable)
  })) return true
  const isFed = (words: string[], s: Stage, stdin: boolean): boolean => {
    const [head = '', ...args] = words
    const path = head.replace(/\$\{[^}]*\}?/g, '$')
    const first = basename(path)
    // `sudo -s <<EOF`
    if (head === '') return stdin && s.words.some(w => /^(?:sudo|doas)$/.test(basename(w)))
    // zsh's `repeat 1 cmd`
    if (head === 'repeat' || (isPattern(head) && !(arms.has(s) && words.length === 1))) return true
    if (SETS.test(head) && args.some(w => !ASSIGN.test(w) && unseen(w))) return true
    if (wrote.includes(fileName(head)) || (/[/$]/.test(path) && isWritten(head))) return true
    if (/[$\uE000]/.test(first) && !SHELL.test(first)) {
      const raw = s.raw.find(r => !isMark(r) && known(literal(r)) === head) ?? ''
      // one word for each part of it: a command line
      if ((/^\$(?!['"])|^\uE000/.test(raw) && !path.includes('/')) || /^"\$(?:@|\{[@=\uE128]|\{[^}]*\[[@*]\])/.test(raw)) return true
      if (stdin || args.some(unseen)) return true
    }
    return shellsAt(words).some(at => {
      const rest = words.slice(at + 1)
      if (RUNS_TEXT.test(basename(words[at]!))) return stdin || rest.some(unseen)
      if (at === 0 && isMade(head) && !SHELL.test(first)) return false
      const end = optionsOf(rest)
      const options = rest.slice(0, end)
      if (options.some(isWritten)) return true
      if (options.some(w => RUNS_ARGUMENT.test(w))) return stdin || rest.some(unseen)
      const script = rest[end] ?? ''
      // for a shell that a program starts, the next word may be the program's own
      if (stdin && at > 0) return true
      if (script === '' || options.some(w => /^-[a-z]*s/i.test(w))) return (at === 0 && !arms.has(s)) || stdin
      return /^\/(?:dev|proc)\//.test(script) || isWritten(script) || (wrote.length > 0 && script.includes('{}')) || /^\$__$|\uE000/.test(basename(script))
    })
  }
  return all.some(p => p.some((s, i) => commands.get(s)!.some(words => isFed(words, s, shared || i > 0 || given(s)))))
}

const STRING = /\$'(?:[^'\\]|\\.)*'|'[^']*'|"(?:[^"\\]|\\.)*"|\\./gs
/** The quoted strings in the arguments of the programs that are not git and start no shell; one of unknown name may. */
function textOf(stages: Stage[], known: Known): Set<string> {
  const text = new Set<string>()
  const read = new Set<string>()
  for (const s of stages) {
    const runs = commandsOf(s, known).some(words => shellsAt(words).length > 0 || words.some(w => basename(w) === 'git'))
    for (const r of s.raw) for (const [string] of r.matchAll(STRING)) (runs || ASSIGNED.test(r) ? read : text).add(unmasked(string))
  }
  for (const string of read) text.delete(string)
  return text
}

/** A line end or a tab as `printf`, `echo -e` and `$'…'` spell it. */
const BREAKS = /\\(?:n|0{0,2}12|x0?[aA](?![\da-fA-F])|[uU]0*[aA](?![\da-fA-F])|c[jJ]|(t|0{0,2}11|x0?9(?![\da-fA-F])|[uU]0*9(?![\da-fA-F])|c[iI]))/g
const BREAK = new RegExp(BREAKS.source)

/** `command` without the quoted messages of its git commands: a `\n` in one ends no line. What follows a substitution that holds a quote or
 *  a backslash stays. It needs no parse, for it is used where there is none too. */
function withoutMessages(command: string): string {
  let at: 'start' | 'wrapper' | 'git' | 'option' | 'message' | 'other' = 'start'
  let end = 0
  return command.replace(/\$?"(?:[^"\\]|\\.)*"|\$'(?:[^'\\]|\\.)*'|'[^']*'|\\.|[\n;|&()`]|[^\s;|&()`'"\\]+/gs, (w, offset: number) => {
    const glued = offset === end
    end = offset + w.length
    const quoted = /^\$?['"]/.test(w)
    if (/^[\n;|&()`]/.test(w)) at = 'start'
    else if (at === 'message' ? glued : at === 'option' && quoted) {
      const own = /^\$?"/.test(w) ? /^(?:[^$`]|\$(?!\()|\$\([^()'"`\\]*\)|`[^'"`\\]*`)*/.exec(w)![0] : w
      at = own.length < w.length ? 'git' : 'message'
      return `x${w.slice(own.length)}`
    } else if (at === 'start' || at === 'wrapper') {
      if (basename(w) === 'git') at = 'git'
      else if (WRAPPER.test(basename(w))) at = 'wrapper'
      else if (at === 'start' && !quoted && !KEYWORD.test(w) && !ASSIGN.test(w)) at = 'other'
    } else if (at !== 'other') at = /^(?:-[a-ln-zA-EG-Z]*m|--message=?)$/.test(w) ? 'option' : 'git'
    return w
  })
}

/** For the git-hooks guard: the words that the shell itself runs. A heredoc body goes and a `git …` in a quoted argument is blunted:
 *  they are text for a program, unless a shell in the command is given such text or the parse is not certain. Each git command
 *  with a multi-line argument, also one in a text for a shell, is added on one line, and a text for a shell with its `\n` as line
 *  ends (the script reads line by line). */
export function withoutDataBodies(command: string): string {
  if (!/['"\n]/.test(command)) return command
  const withLines = (text: string, all: Stage[][], printed: string[]) =>
    [text, ...(command.includes('\n') ? gitLines(all) : []), ...printed.filter(p => BREAK.test(p)).map(p => p.replace(BREAKS, (_m, tab) => (tab ? '\t' : '\n')))].join('\n')
  const parsed = read(command)
  const runs = (parsed?.bodies ?? []).map(b => expansions(command, b))
  const all = parsed ? [parsed, ...runs].flatMap(p => p?.all ?? []) : pipelines(command)
  const values = valuesOf(all.flat())
  const known = readerOf(values)
  const sure = addTexts(all, values, known)
  if (!parsed || parsed.files || !sure || feedsShell(all, values, known)) {
    const given = linesGiven((parsed?.bodies ?? []).map(b => command.slice(b.start, b.stop)), all.flat().filter(s => headOf(s.words) !== 'git'))
    return withLines(command, [...all, ...given], [withoutMessages(command)])
  }
  const strings = textOf(parsed.all.flat(), known)
  const edits = [
    ...parsed.bodies.flatMap((b, n) => (runs[n] ? [{ ...b, text: runs[n]!.raw }] : [])),
    ...parsed.strings.flatMap(({ start, end }) => {
      const string = command.slice(start, end)
      return strings.has(string) ? [{ start, end, text: string.replace(/git(?=\s)/g, 'x') }] : []
    }),
  ]
  const shells = all.flat().filter(s => commandsOf(s, known).some(words => shellsAt(words).length > 0))
  const text = replaced(command, edits.sort((a, b) => a.start - b.start))
  return withLines(text, [...all, ...linesGiven([], shells)], shells.flatMap(s => s.raw.map(unmasked)))
}

const HOOK_PATH = /(?:\.husky|\.git\/+hooks)(?![\w.-])/i
/** Whether the command saves a heredoc body to a file (`cat > f <<EOF`, `tee f <<EOF`); false where the parse is not certain
 *  or a git hook's path is named: that file may be the hook itself. */
export function savesBody(command: string): boolean {
  const stages = parse(command)?.all.flat() ?? []
  return !stages.some(s => [...s.words, ...s.writes].some(w => HOOK_PATH.test(w))) &&
    stages.some(s => /^(?:cat|tee)$/.test(headOf(s.words)) && s.words.some(w => w.includes('\uE000')) && s.writes.some(toFile))
}

/** `s` split at each match of the sticky `sep` outside quotes (`'…'`, `"…"`, `$'…'`), backslash escapes and `#` comments;
 *  an unclosed quote fails closed to the plain split. */
export function splitUnquoted(s: string, sep: RegExp): string[] {
  const parts: string[] = []
  let start = 0
  let quote = ''
  let escaped = -1
  for (let i = 0; i < s.length; i++) {
    const c = s[i]
    if (quote === "'") {
      if (c === "'") quote = ''
    } else if (c === '\\') escaped = ++i
    else if (quote) {
      if (c === quote[quote.length - 1]) quote = ''
    } else if (c === '$' && s[i + 1] === "'") {
      quote = "$'"
      i++
    }
    else if (c === "'" || c === '"') quote = c
    else if (c === '#' && (i === 0 || (escaped !== i - 1 && /[\s;|&]/.test(s[i - 1])))) {
      const nl = s.indexOf('\n', i)
      i = (nl < 0 ? s.length : nl) - 1
    } else {
      sep.lastIndex = i
      const m = sep.exec(s)
      if (m) {
        parts.push(s.slice(start, i))
        start = i + m[0].length
        i = start - 1
      }
    }
  }
  if (quote) return s.split(new RegExp(sep.source, 'g'))
  parts.push(s.slice(start))
  return parts
}
