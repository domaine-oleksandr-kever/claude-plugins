// Pure work-id extraction for the progress resolver and the session title: a ticket key or a kebab slug.

export const KEY = /\b[A-Z][A-Z0-9]{1,9}-[0-9]{1,7}\b/
const SLUG = /^[a-z0-9]+(?:[.-][a-z0-9]+)*$/
/** What the host framed into a prompt as a command's output: a `!` command's or a local slash command's. */
const OUTPUT = /<(bash-stdout|bash-stderr|local-command-stdout|local-command-stderr)>[\s\S]*?(?:<\/\1>|$)/g

/** A prompt's text without the command output the host framed into it: that output is data, never the person naming a ticket. */
export const spokenText = (text: string | null | undefined): string => (text ?? '').replace(OUTPUT, '')

/** First ticket key in a branch name, else null. */
export function keyFromBranch(branch: string | null | undefined): string | null {
  const m = KEY.exec(branch ?? '')
  return m ? m[0] : null
}

/** Last `/` segment of a branch when it is a slug (`isWorkId`); `HEAD`, empty, `--x` → null. */
export function slugFromBranch(branch: string | null | undefined): string | null {
  const b = (branch ?? '').trim()
  if (!b || b === 'HEAD') return null
  const last = b.slice(b.lastIndexOf('/') + 1)
  return SLUG.test(last) ? last : null
}

/**
 * The distinct tickets one prompt names, the one it is about first: most mentions first (a `.claude/tasks/<KEY>/`
 * path is a mention), ties in order of first mention. A key counts when a Jira `/browse/<KEY>` URL or a
 * project this checkout has worked (`known` = the projects of its `.claude/tasks/<KEY>` dirs) corroborates
 * it: key shape alone is not evidence, as UTF-8, SHA-256 and ISO-8601 match it.
 */
export function ticketKeys(text: string | null | undefined, known: ReadonlySet<string>): string[] {
  const s = text ?? ''
  const n = new Map<string, number>()
  const re = new RegExp(KEY.source, 'g')
  let m: RegExpExecArray | null
  while ((m = re.exec(s)) !== null) {
    const key = m[0]
    const browse = /browse\/$/i.test(s.slice(Math.max(0, m.index - 7), m.index))
    if (browse || known.has(key.slice(0, key.indexOf('-')))) n.set(key, (n.get(key) ?? 0) + 1)
  }
  return [...n.keys()].sort((a, b) => (n.get(b) ?? 0) - (n.get(a) ?? 0))
}

const KEY_WHOLE = new RegExp(`^${KEY.source.replace(/\\b/g, '')}$`)

/** `ABC-1591` → `ABC`; a slug → null. */
export function projectOf(id: string): string | null {
  return KEY_WHOLE.test(id) ? id.slice(0, id.indexOf('-')) : null
}

/** The projects of a checkout's `.claude/tasks/<KEY>` dir names: what corroborates a bare key. */
export function projectsOf(dirs: Iterable<string>): Set<string> {
  const out = new Set<string>()
  for (const d of dirs) {
    const project = projectOf(d)
    if (project) out.add(project)
  }
  return out
}

/** A ticket key or a kebab slug (dots allowed between its letters and digits): the only names the resolver turns into a workspace path. */
export function isWorkId(id: string): boolean {
  return KEY_WHOLE.test(id) || SLUG.test(id)
}
