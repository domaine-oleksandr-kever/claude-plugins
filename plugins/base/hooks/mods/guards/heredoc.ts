// Which heredoc bodies of a shell command are data, not commands: pure, shared by the git-hooks guard (bash.ts) and the
// drafter rule (edit.ts), with the word and separator readers both use. Where the parse is not certain every body stays in
// the text they read.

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

// programs that hand their stdin on as text
const FILTER = /^(?:cat|tee|echo|printf|head|tail|tr|wc|[ef]?grep|cut|jq|nl|fold|fmt|column|diff|cmp)$/
// programs that run no text and no file they are given and write none an operand names, but for the arguments in REFUSED
const INERT = /^(?:comm|paste|rev|tac|sort|uniq|sed|awk|rg|find|cp|mv|cd|pushd|popd|pwd|ls|mkdir|rmdir|touch|rm|chmod|mktemp|which|type|test|\[\[?|stat|file|basename|dirname|realpath|readlink|shasum|md5|du|seq|date|sleep|true|false|:|exit|break|continue|wait|pbcopy|pbpaste|wl-copy|wl-paste|xclip|xsel|git|gh|curl|for|set|export)$/
// a path part that a later glob hands on as an option; Claude Code names its own project folders `-Users-…`
const DASHED = String.raw`(?<!\/claude-\d+|\/\.claude[\w-]*\/projects)\/-`
const DASHED_NAME = new RegExp(`^--$|${DASHED}`)
/** By program, the arguments that make it run a text or a file, or write one of any name; git's down to the prefixes it accepts. */
const REFUSED: Record<string, RegExp> = {
  git: /^--(?:e(?:x(?:[et][\w-]*)?)?|r(?:e(?:c(?:e[\w-]*)?)?)?|u(?:p(?:l[\w-]*)?)?|o(?:u(?:t[\w-]*)?|p[\w-]*)?)(?:=|$)|^ext::/,
  gh: /^(?:alias|ext\w*|codespace|config|download|clone)$/,
  // a short cluster ends at the first option with a value of its own
  curl: /^-[^-AbCdeEFhHmPQrtTuUwxXyYz]*(?:[OKDcJ]|o.|w@)|^--(?:o(?!utput$)|rem|conf|du|cookie-j|tr|st(?!yled)|etag-s|lib|hs|al|expand|ssl-sess)|%output/,
  sort: /^(?:-\w*o|--(?:o|co))/,
  find: /^-(?:exec|ok|fprint|fls)/,
  rg: /^--(?:pre|hostname-bin)/,
  sed: /^-(?![nEr]*e?$)/,
  // a `>` before a number compares, unless the program prints; a `=>` or ` ->` can only stand in a string
  awk: /^-(?![Fv])|^(?!-F|\|$).*(?:system|getline|print.*(?<!=|[^-]-)>|[|`@$]|(?<!=|[^-]-)>(?!=?\s*\d+\s*(?:[{&)]|$)))/s,
  printf: /^-v/,
  uniq: /^--$/,
  'wl-paste': /^-(?:w|-w)/,
  // a file named like an option is one to the next glob
  touch: DASHED_NAME,
  mkdir: DASHED_NAME,
  set: /^(?![-+][a-z]+$|pipefail$)/,
}
const SED = /^(?:(?:(?:(?:\d+|\uE003|\/(?:[^/\\\n]|\\.)*\/)(?:,(?!$)|(?=[pdq])))*[pdq]|s([/|#,])(?:(?!\1)[^\\\n]|\\.)*\1(?:(?!\1)[^\\\n]|\\.)*\1[gp\d]*)(?:;|$))+$/
const GIT_INERT = /^(?:add|commit|status|diff|log|show|push|pull|fetch|rev-parse|rev-list|branch|tag|notes|merge|merge-base|ls-files|ls-tree|ls-remote|blame|stash|restore|checkout|switch|reset|rm|mv|cherry-pick|revert|remote|describe|cat-file|for-each-ref|show-ref|reflog|shortlog|grep|check-ignore|symbolic-ref|(?:--)?version|hash-object|diff-tree|show-branch|name-rev|clean)$/
// verbs that only read in this form
const GIT_READ = /^(?:worktree (?:list|prune|remove(?: -f| --force)* [^-].*)|submodule (?:status|summary)|config(?: --(?:get|get-all|list|global|local|system|show-origin|show-scope)| -l)*(?: \w[\w.-]*)?)(?: --porcelain)?$/
const GIT_CONFIG = /^(?:user\.(?:name|email)|commit\.gpgsign|core\.quotepath|color\.\w+|advice\.\w+)=/i
const INTERPRETER = /^(?:python[\d.]*|node|bun|ruby|perl|php)$/
const LAUNCHER = /^(?:npx|bunx|pnpm|yarn|uvx?|poetry|pipenv|run|exec|dlx|-y|--yes|--no-install)$/
const FORMATTER = /^(?:prettier|markdownlint(?:-cli2?)?|cspell|vale)$/
const CHECKER = /^(?:eslint|stylelint|tsc|jest|vitest|pytest|shellcheck)$/
const SHELL = /^(?:(?:ba|z|da|k|mk|c|tc|fi|a)?sh|\$\{?(?:SHELL|BASH|0)\}?)$/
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
const DOCUMENT = /(?:^|\/)[^./$*?[{-][^/$*?[{]*\.(?:md|mdx|markdown|txt|rst|adoc|html?|csv|tsv|log)$/i
// one that a runner executes without being told: pytest the examples of a test*.txt, a site build an .mdx
const RUN_DOCUMENT = /(?:^|\/)test[^/]*\.txt$|\.mdx$/i
// a source file: something has to name it to run it. Any other name (no extension, a shell or build file, a config) is code
const SOURCE = /^[^$*?[{]*\.(?:[cm]?[jt]sx?|py|rb|php|liquid|css|s[ac]ss|less|vue|svelte|graphql|gql|sql|svg|diff|patch)$/i
const BUILD_FILE = /(?:^|\/)(?:CMakeLists\.txt|(?:gulp|grunt|jake|rake|fab|dodo|nox|danger)(?:file)?(?:\.\w+)+|(?:setup|conftest|sitecustomize|tasks)\.py|[^/]*\.(?:config|conf|mix|setup)\.\w+)$/i
// a dotfile or a file of a tool's dot directory, which a later command runs without naming it, or a name that reads as an option
const DOT_PATH = new RegExp(String.raw`^-|${DASHED}|(?:^|\/)\.(?!claude[\w-]*\/|github\/|\.?\/)`)
// the expansions that only read a variable: any other may assign one or evaluate a text (`${X:=…}`, `${(e)X}`, `${a[X]}`, `${!X}`)
const READS_VAR = /\$\{#?(?:\w+|[@*?#$!])(?:\[(?:\d+|[@*])\])?(?:\}|:?[-+?]|[%#/^,]|: ?-?\d+(?::-?\d+)?\})/y
const EVALUATES = /\$\[|\$\w+\[(?!(?:-?\d+|[@*])\])/y
// substitutions whose output is a number, a new temporary file, or ids and names: no option and no text of a body
const COUNTS = /^\s*(?:[^;&]*\|)?\s*(?:wc(?:\s+-[clmw]+)+(?:\s*<\s*[^\s<>|;&]+)?|grep\s+-[Eiwxqv]*c[Eiwxv]*(?:\s+(?:'[^']*'|"[^"$`\\]*"|[\w./-]+)){1,2}|git\s+rev-list\s+--count(?:\s+[\w@~^./]+)+|seq(?:\s+\d+)+|gh\s+\w+\s+list(?:\s+[\w./=,-]+)*\s+(?:-q|--jq)\s+['"]?length['"]?)(?:\s*\|\s*tr\s+-d\s+['"](?:\s+|\[:space:\])['"])?\s*$/
const TEMP_FILE = /^\s*mktemp(?:\s+-t\s+\w[\w.-]*|\s+"?(?:\/tmp|\$\{?TMPDIR(?::-\/tmp)?\}?)\/\w[\w.-]*X{3,}(?:\.\w+)?"?)?\s*$/
const ARG = String.raw`(?:[\w@.~^*]|\/(?!-)|\$(?:PWD|HOME|_)(?!\w))(?:[\w@.~^*:{}-]|\/(?!-))*`
const FLAG = String.raw`-(?:-(?:short|abbrev|abbrev-ref|show-toplevel|symbolic-full-name|verify|tags|always|cached|staged|name-only|diff-filter)(?:=\w+)?|q|n ?\d+|\d+)`
const NAMES = new RegExp(String.raw`^(?:${[
  String.raw`pwd|mktemp -d|date(?: -u)?(?: \+[%\w](?:[%\w:.-]| (?=%))*)?|(?:base|dir)name ${ARG}(?: \.\w+)?|ls(?: -\w+)?(?: ${ARG})*|jq -r \.[\w.]+ [\w./]+\.json`,
  String.raw`gh (?:pr|repo) view(?: ${ARG}| --json \w+| (?:-q|--jq) \.(?:number|url|state|name|nameWithOwner|headRefName|baseRefName|headRefOid))+`,
  String.raw`git(?: -C ${ARG})? (?:branch --show-current|diff(?=.* --name-only(?: |$))(?: ${ARG}| ${FLAG})+|log(?=.*format=)(?: ${ARG}| ${FLAG}| --(?:pretty=)?format=%(?:H|h|ct|at|cs|as))+)`,
  // it prints ids whatever it is given
  String.raw`git(?: -C ${ARG})? merge-base(?: [^\s;&|<>()\x60]+)+`,
  String.raw`git(?: -C ${ARG})? (?:rev-parse|symbolic-ref|rev-list|describe|ls-files|remote)(?: ${ARG}| ${FLAG})*`,
].join('|')})(?: 2>\/dev\/null)?(?: ?\| ?(?:head|tail) -(?:n ?)?\d+)?$`)
// where a quoted word is an option's value, whatever it starts with
const VALUED: Record<string, RegExp> = {
  git: /^(?:-[a-zA-Z]*[mF]|--(?:message|file|author|date))$/,
  gh: /^(?:-[lt]|--(?:(?:add-|remove-)?label|title))$/,
  curl: /^(?:-[^-AbCdeEFhHmPQrtTuUwxXyYz]*[AbdeFHmTuUxX]|--(?:data[\w-]*|header|url|user|request|form[\w-]*|user-agent|cookie|referer))$/,
}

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
  const s: Stage = { words: [], raw: [], reads: [], writes: [], grouped: false, defines: false }
  let into: string[] | null = null
  let last = ''
  for (const [t] of text.matchAll(TOKEN)) {
    if (/^\d*>/.test(t)) into = s.writes
    else if (/^\d*</.test(t)) into = t.endsWith('<>') ? s.writes : s.reads
    else if (t === '(' || t === ')') {
      s.grouped = true
      if (t === '(' && s.words.length > 0) s.defines = true
    } else {
      const word = plain(t)
      if (into) {
        // `2>&1`; another descriptor (`>&3`) is a file of unknown name
        if (!last.endsWith('&') || !/^[12-]$/.test(word)) into.push(word)
      } else if (s.words.length === 0 && KEYWORD.test(t)) s.grouped = true
      else {
        s.words.push(word)
        s.raw.push(t)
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

// `\uE004` after a mark: the word is the body itself (`"$(cat <<EOF …)"`), not a stdin
const mark = (n: number) => `\uE000${n}\uE001`
const isMark = (w: string) => /^\uE000\d+\uE001$/.test(w)

/** A backslash-newline of an unquoted body joins two lines before the shell looks for the delimiter: the end may be another one. */
const splitsEnd = (body: string, end: string) =>
  body.endsWith('\\\n') || (body.includes('\\\n') && body.replace(/\\\n\t*/g, '').split('\n').some(l => l.replace(/^\t+/, '') === end))

interface Body { start: number; stop: number; end: number; quoted: boolean }
interface Parsed {
  bodies: Body[]
  /** The pipelines outside a substitution. */
  main: Stage[][]
  all: Stage[][]
  /** The outermost substitutions as written, a line each. */
  raw: string
  /** The text of each `((…))` and `$((…))`. */
  sums: string[]
  /** An expansion that may assign or evaluate a text. */
  evaluates: boolean
}

const BODIES_CAP = 100
/** The heredocs, pipelines and substitutions of `command`; null when their ends are not certain or it holds a `<(…)`, `>(…)`.
 *  `inBody` reads it as the text of an unquoted heredoc: only substitutions count. */
function parse(command: string, inBody = false): Parsed | null {
  const open: string[] = []
  const pending: { end: string; tabs: boolean; quoted: boolean }[] = []
  const bodies: Body[] = []
  const subs: string[] = []
  const sums: string[] = []
  let evaluates = false
  let raw = ''
  const outer: { out: string; at: number }[] = []
  let out = ''
  let from = 0
  let escaped = -2
  let sure = true
  const enter = (kind: string, at: number, size: number) => {
    open.push(kind)
    outer.push({ out: out + command.slice(from, at), at })
    out = ''
    from = at + size
  }
  const leave = (i: number, size: number) => {
    const inner = out + command.slice(from, i)
    const { out: before, at } = outer.pop()!
    const body = /^\s*cat\s+(\uE000\d+\uE001)\s*$/.exec(inner)?.[1]
    // the `)` of a case arm ends no substitution
    if (/(?:^|[\s;&|(])case\s/.test(inner) || pending.length > 0) sure = false
    const arithmetic = open.pop() === '(('
    if (arithmetic) sums.push(inner)
    else if (!body) subs.push(inner)
    out = before + (arithmetic ? (command[at] === '(' ? '1 ' : '1') : body ? `${body}\uE004` : standIn(inner))
    from = i + size
    if (outer.length === 0) raw += `${command.slice(at, from)}\n`
  }
  for (let i = 0; i < command.length && sure; i++) {
    const c = command[i]
    const top = open[open.length - 1]
    const text = top === '"' || (inBody && !top)
    const before = () => (i > from ? command[i - 1]! : (out[out.length - 1] ?? ''))
    if (c === '$' && top !== "'" && top !== "$'" && readsMore(command, i)) evaluates = true
    // backticks take one level of backslashes off
    if (c === '\\' && open.includes('`')) return null
    if (c === "'" && (top === c || top === "$'")) open.pop()
    else if (top === "'") continue
    else if (c === '\\') {
      if (command[i + 1] === '\n') {
        out += command.slice(from, i)
        from = i + 2
      }
      escaped = ++i
    } else if (top === "$'") continue
    else if (c === '`') {
      if (top === '`') leave(i, 1)
      else if (open.includes('`')) return null
      else enter('`', i, 1)
    } else if (c === '"' && !(inBody && !top)) {
      if (top === '"') open.pop()
      else open.push('"')
    } else if (command.startsWith('$(', i)) {
      const size = command[i + 2] === '(' ? 3 : 2
      enter(size === 3 ? '((' : '$(', i, size)
      i += size - 1
    } else if (text) continue
    else if (c === "'") open.push("'")
    else if (command.startsWith("$'", i)) {
      // `$$'…'`: the process id and a plain quote
      if (command[i - 1] === '$' && escaped !== i - 1) return null
      open.push("$'")
      i++
    } else if (command.startsWith('${', i) || (c === '[' && /[\w$]/.test(before()))) {
      open.push(c === '[' ? c : '${')
      i += c === '[' ? 0 : 1
    } else if (c === '}' || c === ']') {
      if (top === (c === '}' ? '${' : '[')) open.pop()
    } else if (c === '(') {
      // `<(`, `>(`, `$\<newline>(`
      if (/[$<>]/.test(before())) return null
      if (command[i + 1] === '(') enter('((', i++, 2)
      else open.push('(')
    } else if (c === ')') {
      // `$((a); b)`: a subshell, no arithmetic
      if (top === '((' && command[i + 1] !== ')') return null
      if (top === '((') leave(i++, 2)
      else if (top === '$(') leave(i, 1)
      else if (top === '(') open.pop()
    } else if (top === '((' || top === '${') continue
    else if (c === '#' && /^$|[\s;|&()]/.test(before()) && escaped !== i - 1) {
      const nl = command.indexOf('\n', i)
      out += command.slice(from, i)
      from = nl < 0 ? command.length : nl
      i = from - 1
    } else if (command.startsWith('<<<', i)) i += 2
    else if (command.startsWith('<<', i)) {
      START.lastIndex = i
      const m = START.exec(command)
      // in `$[ … ]`, a subscript or `${…}` it may be a shift
      if (!m || inBody || open.includes('[') || open.includes('${') || bodies.length + pending.length >= BODIES_CAP) return null
      out += `${command.slice(from, i)} ${mark(bodies.length + pending.length)} `
      pending.push({ end: (m[1] ?? m[2] ?? m[3])!, tabs: m[0][2] === '-', quoted: m[3] === undefined })
      i += m[0].length - 1
      from = i + 1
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
      from = at
      i = at - 1
    }
  }
  if (!sure || open.length > 0 || pending.length > 0) return null
  const main = inBody ? [] : pipelines(out + command.slice(from))
  return { bodies, main, all: [...main, ...subs.flatMap(pipelines)], raw, sums, evaluates }
}

/** A stage cut where a command starts with no separator before it: past the `)`, `]]` or `}` that ends a condition, a loop's head or
 *  a group (`if (a) then b`, `for ((…)) { b`, zsh's `if [[ a ]] b`). */
function restarts(stage: string): string[] {
  const cuts = [0]
  let last = ''
  let test = false
  let ended = false
  for (const { 0: t, index } of stage.matchAll(TOKEN)) {
    const own = t === ')' || isMark(t) || /^\d*[<>]/.test(t) || /^\d*[<>]/.test(last)
    if (ended && !own) cuts.push(index)
    // the `1` is a `((…))`
    ended = t === ')' || t === '}' || (test && t === ']]') || (t === '1' && last === 'for') || (ended && own)
    test ||= t === '[['
    last = t
  }
  return cuts.map((at, i) => stage.slice(at, cuts[i + 1]))
}

const pipelines = (text: string): Stage[][] =>
  splitUnquoted(text.replace(/(\|&?|&&)[ \t]*\n\s*/g, '$1 '), LINE_SEP).flatMap(line => {
    const all: Stage[][] = [[]]
    for (const stage of splitUnquoted(line, STAGE_SEP)) restarts(stage).forEach((s, i) => (i > 0 ? all.push([stageOf(s, literal)]) : all[all.length - 1]!.push(stageOf(s, literal))))
    return all
  })

const matchAt = (re: RegExp, text: string, i: number) => {
  re.lastIndex = i
  return re.test(text)
}
/** Whether the `$` at `i` starts an expansion that does more than read a variable. */
const readsMore = (text: string, i: number) => (text[i + 1] === '{' ? !matchAt(READS_VAR, text, i) : matchAt(EVALUATES, text, i))

/** The word a substitution becomes: a number, a document's path, `$_` for ids and names, `$__` for any other text. */
const standIn = (inner: string) =>
  inner.includes('\n') ? '$__' : COUNTS.test(inner) ? '1' : TEMP_FILE.test(inner) ? '/tmp/_.md' : NAMES.test(inner.replace(/['"]/g, '').trim().replace(/ +/g, ' ')) ? '$_' : '$__'

function gitVerb(words: string[]): string {
  let i = 1
  while (words[i] === '-C' || words[i] === '--no-pager' || (words[i] === '-c' && GIT_CONFIG.test(words[i + 1] ?? ''))) i += words[i] === '--no-pager' ? 1 : 2
  return words[i] ?? ''
}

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

/** A program whose stdin or argument may be a body: it hands it on as text or sends it away. */
const takesData = (words: string[]) =>
  FILTER.test(words[0] ?? '') || runsScript(words) || /^(?:curl|pbcopy)$/.test(words[0] ?? '') || (words[0] === 'git' && /^(?:commit|tag|notes|merge)$/.test(gitVerb(words))) ||
  (words[0] === 'gh' && /^(?:pr|issue|api|release|gist)$/.test(words[1] ?? ''))
const assigns = ({ words }: Stage) => words.length > 0 && words.every(w => ASSIGN.test(w))
const toFile = (path: string) => !/^\/dev\/(?:null|stdout|stderr)$/.test(path)
/** What the command gives its variables, by assignments and `for` lists, and which of them may hold an option or no number. */
interface Vars {
  values: Map<string, string[]>
  options: Set<string>
  texts: Set<string>
}
const refs = (w: string) => [...w.matchAll(/\$\{?[#!]?(\w+)/g)].map(m => m[1]!)
/** A `${X%…}`, `${X/…}` or `${X:-…}` that may leave a text with a dash. */
const cuts = (w: string, values: Map<string, string[]>) =>
  [...w.matchAll(/\$\{#?(\w+)([^}]+)\}?/g)].some(([, name, rest]) => rest!.replace(/^:?-/, '').includes('-') || (values.get(name!) ?? []).some(v => /[-$\uE000]/.test(v)))

function varsOf(stages: Stage[]): Vars {
  const values = new Map<string, string[]>()
  const add = (name: string, value: string) => values.set(name, [...(values.get(name) ?? []), value])
  for (const { words } of stages) {
    for (const w of words) if (ASSIGN.test(w)) add(/^\w+/.exec(w)![0], w.slice(w.indexOf('=') + 1))
    if (words[0] === 'for') for (const w of words.slice(3)) add(words[1] ?? '', w)
  }
  /** The names with a value `own` finds, or one that takes such a name. */
  const spread = (own: (v: string) => boolean) => {
    const found = new Set<string>()
    for (let size = -1; size < found.size;) {
      size = found.size
      for (const [name, all] of values) if (all.some(v => own(v) || refs(v).some(n => found.has(n)))) found.add(name)
    }
    return found
  }
  return {
    values,
    options: spread(v => /\uE000|\$__|(?:^|\s)-(?=\S|$)|\s$/.test(v) || cuts(v, values)),
    texts: spread(v => !/^(?:-?\d*|\$\{?\w+\}?|\$[?#]|\{\d+\.\.\d+\})$/.test(v) || /^\$__?$/.test(v)),
  }
}

/** An argument whose expansion may add an option nobody read: an unquoted one that may hold a blank and a dash, a quoted one at
 *  the start of a word that is no option's value, one in an option's name, a brace list. */
function hidesOption(args: string[], raw: string[], valued: RegExp | undefined, { values, options, texts }: Vars): boolean {
  return args.some((w, i) => {
    const bare = raw[i]!.replace(QUOTED, 'q')
    if (/\{.*(?:,|\.\.)/s.test(bare) && /^-|[{,]-/.test(w)) return true
    const option = /^-[^=\s$\uE000]*(?=[$\uE000])/.exec(w)?.[0]
    if (option && !valued?.test(option) && (w.includes('\uE000') || refs(w).some(n => texts.has(n) || /^__?$/.test(n)))) return true
    if (!/[$\uE004]/.test(bare) && (!/^(?:\$|\uE000)/.test(w) || valued?.test(args[i - 1] ?? ''))) return false
    // `$X--exec=…` with nothing in X
    const lead = /^((?:\$\w+|\$\{[^}]*\})+)-/.exec(w)?.[1]
    if (lead && refs(lead).every(n => n !== '_' && (values.get(n) ?? ['']).includes(''))) return true
    return /\uE004|\$__/.test(w) || cuts(w, values) || refs(w).some(n => options.has(n))
  })
}

/** Whether every name in `text` holds a number, or a value the command did not set: the shell evaluates it as arithmetic. */
const isSum = (text: string, { texts }: Vars) =>
  !/[\uE000\uE003`'"\\]/.test(text) && !(text.match(/[A-Za-z_]\w*/g) ?? []).some(n => texts.has(n) || /^__?$/.test(n))
const COMPARES = /^-(?:eq|ne|lt|le|gt|ge)$/
/** A builtin given a text it evaluates as arithmetic: `[[ X -eq 1 ]]`, zsh's `[ -t X ]`, `printf %d X`, `exit X`. */
function sumsText(head: string, args: string[], vars: Vars): boolean {
  const format = args[0] === '--' ? 1 : 0
  const sums = /^(?:test|\[\[?)$/.test(head) ? args.filter((_w, i) => /^-[vtR]$/.test(args[i - 1] ?? '') || (head === '[[' && (COMPARES.test(args[i - 1] ?? '') || COMPARES.test(args[i + 1] ?? ''))))
    : /^(?:exit|break|continue)$/.test(head) || (head === 'printf' && /%[^%\sa-zA-Z]*[*diouxXeEfFgGaA]|\$/.test(args[format] ?? '')) ? args.slice(head === 'printf' ? format + 1 : 0) : []
  return sums.some(w => !isSum(w, vars))
}

/** An assignment that changes no program. */
const setsData = (w: string) => ASSIGN.test(w) && (SAFE_VALUE.test(w) || !REBOUND.test(/^\w+/.exec(w)![0]))

const headOf = (words: string[]) => program(words)[0] ?? ''
/** The words past a package runner: `npx tsc`, `yarn run eslint`. */
const tool = (words: string[]) => words.slice(words.findIndex(w => !LAUNCHER.test(w)))

const HIDES = /^(?:git|curl|sort|uniq|find|rg|sed|awk|wl-paste|touch|mkdir|printf)$/
/** The files a stage writes, redirections apart, when it is known to run nothing; `runs` for a program not on the list, null
 *  when its arguments or what stands in front of it may run something. */
function written(s: Stage, vars: Vars): string[] | 'runs' | null {
  const words = program(s.words)
  const [head = '', ...args] = words
  if (/^command -[vV] /.test(s.words.join(' '))) return []
  const before = s.words.slice(0, s.words.length - words.length)
  if (!before.every(w => WRAPPER.test(w) || setsData(w) || /^(?:-[kn]|\d[\d.]*[smhd]?)$/.test(w))) return null
  if (head === '') return before.every(w => ASSIGN.test(w) || /^(?:exec|env)$/.test(w)) ? [] : null
  if (basename(words[scriptAt(words)]!) === 'clipboard.sh') return []
  const raw = s.raw.slice(s.raw.length - args.length)
  const verb = head === 'git' ? gitVerb(words) : head
  const formats = FORMATTER.test(tool(words)[0]!)
  // no option of these verbs runs anything
  const checked = head === 'printf' ? 1 : /^(?:add|rm|status|branch|checkout|switch|restore|reset|rev-parse|merge-base|ls-files)$/.test(verb) && head === 'git' ? args.indexOf(verb) : args.length
  const valued = head === 'git' && !/^(?:commit|tag|notes|merge|stash)$/.test(verb) ? undefined : VALUED[head]
  if ((formats || HIDES.test(head)) && hidesOption(args.slice(0, checked), raw, valued, vars)) return null
  if (sumsText(head, args, vars)) return null
  if (formats) return tool(words).every(w => /^(?:[^-]|--(?:check|write|fix)$)/.test(w)) ? [] : null
  if (!INERT.test(head) && !FILTER.test(head)) return 'runs'
  if (args.some((w, i) => (REFUSED[head] ?? /^--out/).test(w) && !(head === 'gh' && valued?.test(args[i - 1] ?? '')))) return null
  const paths = args.filter(w => !/^-|\uE000/.test(w))
  if (/^(?:for|export)$/.test(head)) return (head === 'for' ? args.slice(0, 1) : args).every(w => setsData(w.includes('=') ? w : `${w}=x`)) ? [] : null
  // the group, or what follows `-R`
  if (head === 'gh') return args.slice(0, /^(?:-R|--repo)$/.test(args[0] ?? '') ? 4 : 2).some((w, i) => w.startsWith('$') && !/^(?:-R|--repo)$/.test(args[i - 1] ?? '')) ? null : []
  if (head === 'sed') {
    const scripts = args.filter((_w, i) => /^-[nEr]*e$/.test(args[i - 1] ?? ''))
    return (scripts.length > 0 ? scripts : [paths[0] ?? '']).every(w => SED.test(w)) ? [] : null
  }
  if (head === 'curl') return /\n(?:-[^-\n]*w|--wr[\w-]*)\n@/.test(`\n${args.join('\n')}`) ? null : args.filter((_w, i) => /^(?:-[^-AbCdeEFhHmPQrtTuUwxXyYz]*o|--output)$/.test(args[i - 1] ?? ''))
  if (head === 'uniq')
    return args.filter(w => !/^-./.test(w) && !w.includes('\uE000')).flatMap(w => (refs(w).length === 1 && vars.values.get(refs(w)[0]!)) || [w]).flatMap(w => w.split(/\s+/)).slice(1)
  if (head === 'git' && GIT_READ.test(words.slice(words.indexOf(verb)).join(' '))) return []
  if (head === 'git' && (!GIT_INERT.test(verb) || (verb === 'grep' && args.some(w => /^-\w*O/.test(w))))) return null
  // a target directory (`-t`) or a single operand leaves the name open; what may move a link gives a later write its target
  if (/^(?:cp|mv)$/.test(verb)) {
    const files = paths.slice(verb === head ? 0 : paths.indexOf(verb) + 1)
    const to = files.pop() ?? ''
    if (files.length === 0 || !args.every(w => /^(?:[^-]|-[afiknLpPrRv]+$)/.test(w))) return null
    return [...(to.endsWith('/') ? files.map(f => to + basename(f).replace(/^\*(?=\.\w+$)/, '_')) : [to]), ...(verb === 'mv' || args.some(w => /^-\w*[aPrR]/.test(w)) ? files : [])]
  }
  return []
}

/** Whether a pipeline stage hands on or prints what it reads, and neither runs any of it nor saves it to a file. */
export function onlyPrints(text: string): boolean {
  const s = stageOf(text, literal)
  const files = written(s, varsOf([]))
  return Array.isArray(files) && ![...files, ...s.writes].some(toFile)
}

/** Whether a program runs only what the project already holds: a script file, a package script, a test runner. When the command
 *  writes a document (`wrote`), an argument that may name it is refused. */
function runsProject(words: string[], wrote: boolean): boolean {
  const known = (w: string) => /^-(?:-|-?[a-zA-Z][\w-]*)$/.test(w) || SOURCE.test(w) || /^[\w./-]+\.json$/.test(w)
  // the message of a commit beside it lies in the git directory
  const harmless = (w: string) => (wrote ? known(w) : !/\.git(?:\/|$)|EDITMSG/i.test(w))
  const [head = '', verb = ''] = words
  if (CHECKER.test(tool(words)[0]!)) return tool(words).slice(1).every(w => w === '.' || harmless(w))
  if (/^(?:npm|pnpm|yarn|bun)$/.test(head)) {
    const at = verb === 'run' && /^[\w:-]+$/.test(words[2] ?? '') ? 3 : /^(?:ci|install|t|test|lint|build|typecheck|check|format)$/.test(verb) ? 2 : 0
    return at > 0 && words.slice(at).every(harmless)
  }
  if (/^python[\d.]*$/.test(head) && verb === '-m') return /^(?:pytest|unittest)$/.test(words[2] ?? '') && words.slice(3).every(harmless)
  const at = scriptAt(words)
  return at > 0 && words.slice(at + 1).every(harmless)
}

/** What the shell runs in a body while it expands it; null when the ends of its substitutions are not certain. */
const expansions = (command: string, b: Body) =>
  parse(b.quoted ? '' : command.slice(b.start, b.stop).replace(/\\(\n|.)/gs, (m, c) => (c === '\n' ? '' : m)), true)

/** What stays of each body of a command nothing in it can run; null when any part of the command is not on the list. */
function dataBodies(command: string, parsed: Parsed): string[] | null {
  const { all, bodies } = parsed
  const runs = bodies.map(b => expansions(command, b))
  if (runs.includes(null) || bodies.some(b => /^\t*#!/.test(command.slice(b.start, b.stop)))) return null
  const parts = [parsed, ...runs.map(r => r!)]
  const stages = parts.flatMap(p => p.all).flat()
  const vars = varsOf(stages)
  if (stages.some(s => s.defines) || parts.some(p => p.evaluates || !p.sums.every(t => isSum(t, vars)))) return null
  const holders = bodies.map((_b, n) => stages.find(s => s.words.some(w => w.includes(mark(n)))))
  if (!holders.every(s => s && (assigns(s) || takesData(program(s.words))))) return null
  const effects = stages.map(s => written(s, vars))
  if (effects.includes(null)) return null
  const files = [...stages.flatMap(s => s.writes), ...effects.flatMap(e => (Array.isArray(e) ? e : []))].filter(toFile)
    .flatMap(f => {
      const known = vars.values.get(/^\$\{?(\w+)\}?$/.exec(f)?.[1] ?? '')
      return known?.every(v => !/\s/.test(v)) ? known : [f]
    })
  const moved = stages.some(s => /^(?:cd|pushd)$/.test(headOf(s.words)) && s.words.slice(1).some(w => DOT_PATH.test(`${w}/`) || /[$~*]/.test(w)))
  if (!files.every(f => !BUILD_FILE.test(f) && (DOCUMENT.test(f) || (SOURCE.test(f) && !DOT_PATH.test(f) && !moved)))) return null
  const runners = stages.filter((_s, i) => effects[i] === 'runs')
  const kept = runs.map(r => r!.raw)
  if (runners.length === 0) return kept
  // a script of the project may run its stdin
  const fed = (s: Stage, i: number) =>
    (i > 0 || s.reads.some(toFile)) && (s.grouped || s.words.includes('exec') || (runners.includes(s) && (files.length > 0 || !runsScript(program(s.words)))))
  return files.every(f => DOCUMENT.test(f) && !RUN_DOCUMENT.test(f)) && !holders.some(s => assigns(s!)) && !all.some(p => p.some(fed)) &&
    runners.every(s => runsProject(program(s.words), files.length > 0)) ? kept : null
}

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

/** Each git command with a word of more than one line, a shell's `-c` text included, on one line without its message: a flag
 *  after the message stays in sight. */
function gitLines(all: Stage[][]): string[] {
  return all.flat().flatMap(({ words: every }) => {
    if (!every.some(w => /[\n\uE000]|\$_/.test(w))) return []
    const nested = every.some(w => SHELL.test(basename(w)) || w === 'eval') ? every.filter(w => w.includes('\n')) : []
    // past a case pattern, a function's head or a wrapper
    const at = every.findIndex(w => basename(w) === 'git')
    const line = every.slice(at + 1).map((w, i) =>
      /^(?:-[a-ln-zA-EG-Z]*[mF]|--message|--file)$/.test(every[at + i]!) ? 'x' : (/^(-[a-ln-zA-EG-Z]*[mF])./s.exec(w)?.[1] ?? (/^[\w@%+=:,./~^\\-]+$/.test(w) ? w : 'x')))
    return [...nested.flatMap(w => gitLines(parse(w.replace(/\uE003/g, '$'))?.all ?? [])), ...(at < 0 ? [] : [`git ${line.join(' ')}`])]
  })
}

/** `command` with what stays of each body in its place; null leaves the body. */
const replaced = (command: string, bodies: Body[], kept: (string | null)[]) =>
  bodies.reduceRight((text, b, n) => (kept[n] == null ? text : text.slice(0, b.start) + kept[n] + text.slice(b.end)), command)

/** For the drafter rule: the command without the heredoc bodies that no shell or interpreter in it runs. */
export function withoutHeredocs(command: string): string {
  const parsed = command.includes('<<') ? parse(command) : null
  // `C=x.cjs; node $C <<EOF`: the script file is known
  const { values } = varsOf(parsed?.all.flat() ?? [])
  for (const s of parsed?.all.flat() ?? [])
    s.words = s.words.map(w => {
      const [path, ...more] = values.get(/^\$\{?(\w+)\}?$/.exec(w)?.[1] ?? '') ?? []
      return path && more.length === 0 && /^(?!\$__?$)[\w./~@+${}-]+$/.test(path) ? path : w
    })
  return parsed ? replaced(command, parsed.bodies, parsed.bodies.map((b, n) => (isRun(n, parsed) ? null : (expansions(command, b)?.raw ?? null)))) : command
}

/** For the git-hooks guard: the command without its heredoc bodies when nothing in it can run them, and with a one-line copy
 *  of each git command that has a multi-line argument (the script reads line by line). */
export function withoutDataBodies(command: string): string {
  if (!command.includes('\n')) return command
  const parsed = parse(command)
  return [parsed ? replaced(command, parsed.bodies, dataBodies(command, parsed) ?? []) : command, ...gitLines(parsed?.all ?? pipelines(command))].join('\n')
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
