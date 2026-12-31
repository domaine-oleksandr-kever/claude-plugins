// The drafts of a task workspace, for the drafter rule (edit.ts): the record of who wrote them (`<workspace>/.drafts.json`,
// `{"pr-body.md":"fe:pr-body-drafter"}`, written by edit.ts alone) and the globs that name them. Pure.

export const DRAFT_NAMES = ['steps-to-test.md', 'pr-body.md', 'jira-comment.md']
export const RECORD = '.drafts.json'
/** An agent type whose writes make a draft. */
export const DRAFTER = /-drafter$/

export type DraftRecord = Record<string, string>

/** The entries of a record file; text that is no JSON object holds none. */
export function parseRecord(text: string): DraftRecord {
  try {
    const all = JSON.parse(text) as unknown
    if (typeof all !== 'object' || all === null) return {}
    return Object.fromEntries(Object.entries(all).filter(([name, type]) => DRAFT_NAMES.includes(name) && typeof type === 'string' && type !== ''))
  } catch {
    return {}
  }
}

/** A path part with `*`, `?`, `[…]` or `{a,b}` as a RegExp; one that does not parse matches nothing. */
export function globRe(glob: string): RegExp {
  const src = glob.replace(/[.+^$()|\\]/g, '\\$&').replace(/\[(?:!|\\\^)/g, '[^').replace(/\*+/g, '[^/]*').replace(/\?/g, '[^/]')
    .replace(/\{([^{}]*)\}/g, (_m, alt: string) => `(?:${alt.replace(/,/g, '|')})`)
  try {
    return new RegExp(`^${src}$`)
  } catch {
    return /(?!)/
  }
}

export interface DraftGlob {
  /** A leading `!`: what it names is left out. */
  not: boolean
  /** The folder the file must lie in, itself a glob; null for any. */
  dir: string | null
  name: RegExp
}

const BRACES_CAP = 200

/** `a{b,c}` as `ab` and `ac`, nested ones too; null past the cap. */
export function braces(glob: string): string[] | null {
  let out = [glob]
  for (;;) {
    const next = out.flatMap(g => {
      const m = /\{([^{}]*)\}/.exec(g)
      return m ? m[1]!.split(',').map(alt => g.slice(0, m.index) + alt + g.slice(m.index + m[0].length)) : [g]
    })
    if (next.length > BRACES_CAP) return null
    if (next.every((g, i) => g === out[i])) return out
    out = next
  }
}

/** The globs of a Grep tool's `glob`, an `rg -g` or a `grep --include`: separated by blanks, or by commas outside braces. */
export function draftGlobs(text: string): DraftGlob[] {
  const parts = ['']
  let depth = 0
  for (const c of text) {
    if (c === '{') depth++
    else if (c === '}') depth--
    if (/\s/.test(c) || (c === ',' && depth <= 0)) parts.push('')
    else parts[parts.length - 1] += c
  }
  return parts.filter(p => p !== '').flatMap(p => {
    const not = p.startsWith('!')
    return (braces(p.replace(/^!/, '')) ?? (not ? [] : ['*'])).map(g => {
      const path = g.split('/')
      const name = path.pop()!
      const dir = path.pop() ?? ''
      // `tasks/**` holds every draft below it, `!tmp/**` leaves out only that folder's
      const any = dir === '' || dir === '**' || (name === '**' && (!not || /^(?:tasks|\.claude)$/.test(dir)))
      return { not, dir: any ? null : dir, name: globRe(name) }
    })
  })
}
