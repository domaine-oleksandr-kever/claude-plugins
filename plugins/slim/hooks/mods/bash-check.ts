// Whether lookup and view may run the model's `command`, and the texts of a refusal. A hook at tool.call answers ahead
// of the engine's permission check, so only a command that the session already allows runs there; an `ask` that the
// check of the tool's own call may settle runs at tool.run; any other ask, and a `deny`, never run here.
import type { EngineInterface, On, ToolCallResult } from 'claude-code'

type Tool = 'lookup' | 'view'
type Verdict = Awaited<ReturnType<EngineInterface['tool']['check']>>

/** The reasons of an `ask` that say only that nobody has allowed the command yet. */
const NOT_GRANTED =
  /^(?:Claude requested permissions to use Bash, but you haven't granted it yet|This command requires approval\.?$|This Bash command contains multiple operations\.)/

/** `rm` or `rmdir` among the parts such a reason lists: after a `cd`, the engine words its dangerous-rm check that way. */
const LISTS_RM = /(?<![\w.-])rm(?:dir)?(?![\w.-])/

/** Each opens the reason of a deny of registerBashCheck(); refusedText() knows it by this. The first is followed by who asks. */
const ASKED_BY = 'slim: a person decides on this command, asked by '
const CHANGED = 'slim: a hook changed this Bash call, and the session does not allow the new one'

/** The asks that a grant of the lookup or view call settled, as verdictKey(), each while slim serves its command. */
const granted: string[] = []
const verdictKey = (command: unknown, v: Verdict) => JSON.stringify([command, v])

/** The session's own verdict on Bash running `command`; null when the engine gives none. */
async function bashCheck($: EngineInterface, command: string): Promise<Verdict | null> {
  try {
    return await $.tool.check({ tool: 'Bash', input: { command } })
  } catch {
    return null
  }
}

/** The session's permission mode; undefined when the host names none. */
async function modeOf($: EngineInterface): Promise<string | undefined> {
  try {
    return (await $.state.get({ plugin: 'engine', key: 'mode' })).value
  } catch {
    return undefined
  }
}

/** The answer for a command that a person decides on; `asker` is the rule, the option, the plugin or the hook that asks. */
function personText(tool: Tool, asker: string): string {
  return `${tool} failed: this session asks a person before Bash runs the command (${asker}), so it was not run — call the Bash tool with it, which asks them`
}

/** True when the reason of an ask says only that the command waits for a grant. */
function isGrantable(reason: string): boolean {
  return NOT_GRANTED.test(reason) && !LISTS_RM.test(reason.replace(/['"\\]/g, ''))
}

/** Why slim does not run a command with this verdict; undefined when it may, at once (`allow`) or after the check of its own call. */
async function notRunText($: EngineInterface, tool: Tool, c: Verdict): Promise<string | undefined> {
  if (c.decision === 'allow') return undefined
  if (c.decision === 'deny') return `${tool} failed: this session denies Bash the command, so it was not run\n${c.reason ?? ''}`.trimEnd()
  const asker = c.rule ?? c.setting ?? c.plugin
  if (asker !== undefined) return personText(tool, asker)
  // bypassPermissions allows the lookup call unasked, and there a safety check can carry a NOT_GRANTED reason too.
  const mode = await modeOf($)
  if (mode !== undefined && mode !== 'bypassPermissions' && isGrantable(c.reason ?? '')) return undefined
  return `${tool} failed: Bash asks for an approval of this command that ${tool} cannot get, so it was not run — call the Bash tool with it\n${c.reason ?? ''}`.trimEnd()
}

/**
 * Serves a `command` call at tool.call (with `next`, the engine's own way on) or at tool.run (without). `serve` runs
 * the command, or answers with the text it is given and runs nothing.
 */
export async function serveCommand(
  $: EngineInterface, tool: Tool, command: string,
  serve: (notRun?: string) => Promise<ToolCallResult>, next?: () => Promise<ToolCallResult>,
): Promise<ToolCallResult> {
  const c = await bashCheck($, command)
  const notRun = c === null
    ? `${tool} failed: slim got no Bash verdict on the command, so it was not run — call the Bash tool with it`
    : await notRunText($, tool, c)
  // Never try Bash on an `ask` here: sec-default refuses it, and then refuses that command for the rest of the session.
  if (next !== undefined && (c === null || (c.decision === 'ask' && notRun === undefined))) return handedOver(tool, await next())
  if (c === null || c.decision !== 'ask' || notRun !== undefined) return serve(notRun)
  const key = verdictKey(command, c)
  granted.push(key)
  try {
    return await serve()
  } finally {
    granted.splice(granted.indexOf(key), 1)
  }
}

/**
 * Refuses slim's own Bash call when a PreToolUse hook or another plugin asks a person about it, when its check fails, or
 * when a hook changed it and the session denies the new call, or asks about it with no grant for that command and verdict
 * and no allow from the call's own check; every other call keeps its verdict.
 */
export function registerBashCheck(on: On): void {
  const refuse = (why: string, c: Verdict): Verdict => ({ decision: 'deny', reason: `${why}\n${c.reason ?? ''}`.trimEnd() })
  on('tool.check', { tool: 'Bash' }, async ($, e, next) => {
    const c = await next(e)
    if (next.origin.plugin !== 'slim' || e.tool_use_id === undefined) return c
    // The engine turns an ask on a plugin's own call into an allow, so what slim may not run is a deny here.
    const asker = c.plugin ?? (c.hook === 'PreToolUse' ? 'a PreToolUse hook' : undefined)
    if (c.decision === 'ask' && asker !== undefined) return refuse(ASKED_BY + asker, c)
    // No provenance: a hook changed the call, a timeout as well as the command. Only a query reports the deny rules.
    if (next.origin.provenance !== undefined) return c
    const q = await $.tool.check({ tool: 'Bash', input: e.input })
    const isOpen = q.decision === 'ask' && c.decision === 'ask' && !granted.includes(verdictKey((e.input as { command?: unknown }).command, q))
    return q.decision === 'deny' || isOpen ? refuse(CHANGED, q) : c
  }).catch((_$, e, next) => (next.origin.plugin === 'slim' && e.tool_use_id !== undefined
    ? { decision: 'deny', reason: 'slim: the check of its own Bash call failed — call the Bash tool with the command' }
    : next(e)))
}

/** Bash's own refusal. sec-default's and registerBashCheck()'s leave another way to run the command; a guard's or a hook's is the answer. */
export function refusedText(tool: Tool, reason: string): string {
  const after = (mark: string) => (reason.includes(mark) ? reason.slice(reason.indexOf(mark) + mark.length).trim() : undefined)
  const asked = after(ASKED_BY)
  if (asked !== undefined) {
    const [asker = '', ...why] = asked.split('\n')
    return `${personText(tool, asker)}\n${why.join('\n')}`.trimEnd()
  }
  const changed = after(CHANGED)
  if (changed !== undefined) {
    return `${tool} failed: a hook changed the Bash call, and this session does not allow the new one, so it was not run — call the Bash tool with the command\n${changed}`.trimEnd()
  }
  const way = /\brepeats a Bash call that is not allowed\b/i.test(reason)
    ? ` — run it with the Bash tool, or save its output to a file and ask ${tool} with path`
    : ''
  return `${tool} failed: Bash refused the command${way}\n${reason}`
}

/** The answer of a lookup or view hook that failed; without one the engine goes on to tool.run, which would run the command again. */
export function crashed(tool: Tool, message: string | undefined): ToolCallResult {
  return { deny: `${tool} failed: ${(message ?? 'the hook did not finish').slice(0, 200)}` }
}

/** The engine's answer to a handed-over call; its plan-mode refusal names no way on, so slim's sentence goes first. */
function handedOver(tool: Tool, r: ToolCallResult): ToolCallResult {
  const text = r.deny ?? (r.isError === true ? r.text : undefined)
  if (text === undefined || !/\bwhile in plan mode\b/i.test(text)) return r
  return { deny: `${tool} failed: plan mode does not let ${tool} run this command — run a read-only command with the Bash tool, or ask ${tool} with path\n${text}` }
}
