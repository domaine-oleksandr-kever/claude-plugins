// The two Bash guards in one tool.call hook: no AI attribution in a commit message of a Domaine repo
// (the matcher pure, in attribution.ts; the repo decision conventions.cjs's, read off its core marker)
// and no git-hooks bypass (delegated to hooks/no-verify-bypass.sh, whose heuristics
// tests/no-verify-bypass-matrix.sh pins row by row; it reads the command without its heredoc bodies when nothing in it can run them).
// Each deny writes one `guard` event.
import { atom, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'
import type { BaseEvent } from '../../../types'
import { logLine, markerPaths, pushEvent } from '../events.ts'
import type { Disk } from '../events.ts'
import { buildHookRun } from '../node-hook.ts'
import { ATTRIBUTION_DENY, carriesAttribution } from './attribution.ts'
import { savesBody, withoutDataBodies } from './heredoc.ts'

/** Every block of the script sits behind one of these words; a command naming none never spawns it. */
const GIT_WORD = /git|commit|push|merge|pull|\sam/
export const NO_VERIFY_FALLBACK =
  'Domaine convention (references/commit-message-format.md): git hooks are quality gates — never bypass them.'
/** Added when the refused command saves a heredoc to a file: there may be no git command to re-run. */
export const HEREDOC_HINT =
  ' If those words are only text in a file this command writes, save that file with the Write or Edit tool in a call of its own, and run what needs it in a later call; never run such a script on a repository of this machine.'

const events = atom({ plugin: 'base', key: 'events' } as const, [] as BaseEvent[])

type $ = EngineInterface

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

async function logGuard($: $, text: string): Promise<void> {
  try {
    if ((await $.env.get('BASE_EVENT_LOG')) === '0') return
    const ev: BaseEvent = { atMs: await $.clock.now(), kind: 'guard', text }
    await update($, events, l => pushEvent(l, ev))
    await logLine(diskOf($), ev)
  } catch {}
}

/** The Domaine-repo decision conventions.cjs recorded in this session's core marker; no marker reads as not one. */
async function domaineRepo($: $): Promise<boolean> {
  const sid = String(await $.session.id())
  for (const file of markerPaths(await $.env.get('HOME'), await $.env.get('DOMAINE_LOG_DIR'), await $.env.get('TMPDIR'), sid)) {
    const text = await $.fs.read(file).catch(() => null)
    if (text === null) continue
    try {
      return (JSON.parse(text) as { domaine?: unknown }).domaine === true
    } catch {
      return false
    }
  }
  return false
}

/** The script's deny reason (exit 2, its stderr), with HEREDOC_HINT added when the command saves a heredoc to a file, else null; a spawn that fails or times out lets the call run. */
async function noVerifyDeny($: $, raw: string): Promise<string | null> {
  let command = raw
  try {
    command = withoutDataBodies(raw)
  } catch {}
  if (!GIT_WORD.test(command)) return null
  const { argv, init } = buildHookRun(
    'bash',
    $.plugin.root,
    'hooks/no-verify-bypass.sh',
    { tool_name: 'Bash', tool_input: { command } },
    {},
    10_000,
  )
  const run = await $.process.run(argv, init).catch(() => null)
  if (run?.exitCode !== 2) return null
  let hint = ''
  try {
    if (savesBody(raw)) hint = HEREDOC_HINT
  } catch {}
  return (run.stderr.trim() || NO_VERIFY_FALLBACK) + hint
}

export function registerBashGuards(on: On): void {
  // A matcher apart from the workspace's `{ tool: 'Bash' }` hook.
  on('tool.call', { tool: /^Bash$/ }, async ($, e, next) => {
    if (e.tool !== 'Bash' || (await $.env.get('BASE_GUARD')) === '0') return next(e)
    if (carriesAttribution(e.command) && (await domaineRepo($).catch(() => false))) {
      await logGuard($, 'Bash: a commit message with AI attribution')
      return { deny: ATTRIBUTION_DENY }
    }
    const deny = await noVerifyDeny($, e.command)
    if (deny === null) return next(e)
    await logGuard($, 'Bash: a git hooks bypass')
    return { deny }
  })
}
