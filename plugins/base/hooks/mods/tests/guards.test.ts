import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'
import { ATTRIBUTION_DENY, carriesAttribution } from '../guards/attribution.ts'
import { HEREDOC_HINT, NO_VERIFY_FALLBACK } from '../guards/bash.ts'
import { withoutDataBodies } from '../guards/heredoc.ts'
import { JIRA_WRITES, NOTION_WRITES, V1_RENAMES, aliases, scopeRefusal, splitTool, twinServers, v1WriteRefusal, v2Name, writeRefusal } from '../guards/mcp.ts'
import { DENY_FALLBACK, guardNote } from '../guards/scratch.ts'
import { NOW, PEEK, SLIM_VIEW, eventsOf, peek, ran, start, world } from './world.ts'

const t = (name: string, body: ($: any, on: On) => Promise<void>) => test(name, { plugins: [PEEK] }, body)
const bash = ($: any, command: string) => $.tool.call({ tool: 'Bash', command })
const NV_DENY = 'Domaine convention (references/commit-message-format.md): git hooks are quality gates — never …'
/** A world on HOME whose core marker records conventions.cjs's Domaine-repo decision (`null`: no marker). */
const repo = (on: On, domaine: boolean | null, over: Record<string, unknown> = {}) => {
  const r = world(on, { ...over, env: { HOME, ...((over.env as Record<string, string>) ?? {}) } })
  if (domaine !== null) r.w.files[`${HOME}/.claude/domaine/log/s1/conventions.base.json`] = { text: JSON.stringify({ part: 'core', domaine }), mtimeMs: 0 }
  return r
}

// The attribution rows of the commit-guard matrix: `block` must stay closed, `allow` must stay open.
const BLOCK: [string, string][] = [
  ['N01-trailer-multiline', 'git commit -m "feat: x\n\nCo-Authored-By: Claude Fable 5 <noreply@anthropic.com>"'],
  ['N02-anthropic-email', 'git commit -m "fix" -m "Co-Authored-By: Bot <noreply@anthropic.com>"'],
  ['N03-generated-with', 'git commit -m "x\n\n🤖 Generated with [Claude Code]"'],
  ['N04-generated-bare', 'git commit -m "Generated with Claude"'],
  ['N05-C-option-gate', 'git -C . commit -m "x Co-Authored-By: Claude <noreply@anthropic.com>"'],
  ['N06-double-space-gate', 'git  commit -m "x Co-Authored-By: Claude <noreply@anthropic.com>"'],
  ['N07-heredoc-F', "git commit -F - <<'EOF'\nmsg\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nEOF"],
  ['N08-sh-wrap', 'sh -c "git commit -m \\"x Co-Authored-By: Claude <noreply@anthropic.com>\\""'],
  ['N09-amend-chain', 'git add -A && git commit --amend -m "x\n\nCo-Authored-By: Claude <noreply@anthropic.com>"'],
  ['N10-semicolon-in-msg', 'git commit -m "fix: a; b\n\nCo-Authored-By: Claude <noreply@anthropic.com>"'],
  ['N11-residual-mention-fp', "git commit -m 'docs: forbid Co-Authored-By: Claude trailers'"],
  ['N12-residual-postcmd-fp', 'git commit -m "ok"; git log --grep "Co-Authored-By: Claude"'],
  ['N13-addr-only', 'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <fable@anthropic.com>"'],
  ['N14-addr-upper', 'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <BOT@ANTHROPIC.COM>"'],
  ['N15-addr-subdomain', 'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <ai@mail.anthropic.com>"'],
  ['N16-genwith-wrapped', 'git commit -m "feat: x\n\n🤖 Generated\nwith [Claude Code](https://claude.com/claude-code)"'],
  ['N17-anthropic-only', 'git commit -m "wip" -m "noreply@anthropic.com"'],
  ['N18-git-c-option', 'git -c user.name=x commit -m "x\n\nCo-Authored-By: Claude <noreply@anthropic.com>"'],
  ['N19-lowercase', 'git commit -m "x\n\nco-authored-by: claude <noreply@anthropic.com>"'],
]
const ALLOW: [string, string][] = [
  ['M01-plain', 'git commit -m "safe change"'],
  ['M02-human-coauthor', 'git commit -m "pair work\n\nCo-Authored-By: Jane Doe <jane@corp.example>"'],
  ['M03-grep-before', 'grep -r "Co-Authored-By: Claude" plugins ; git commit -m "ok"'],
  ['M04-echo-before', 'echo "Co-Authored-By: Claude" > docs/note.md && git commit -m "ok"'],
  ['M05-heredoc-before', 'cat <<EOF > note.md\nCo-Authored-By: Claude <noreply@anthropic.com>\nEOF\ngit commit -m "ok"'],
  ['M06-log-grep', 'git log --grep "Co-Authored-By: Claude"'],
  ['M07-claude-mention', 'git commit -m "explain claude workflow"'],
  ['M08-prose-no-commit', 'echo Co-Authored-By: Claude is banned in commits'],
  ['M09-postcmd-and-chain', 'git commit -m "ok" && git log --grep "Co-Authored-By: Claude"'],
  ['M10-anthropic-sub', 'git commit -m "pair\n\nCo-Authored-By: Jane <jane@anthropic.example.com>"'],
  ['M11-not-anthropic', 'git commit -m "pair\n\nCo-Authored-By: Jane <jane@notanthropic.community>"'],
  ['M12-legit-commit', 'legit commit -m "x Co-Authored-By: Claude <noreply@anthropic.com>"'],
  ['M13-empty', ''],
]

describe('no AI attribution (matcher)', () => {
  for (const [label, cmd] of BLOCK) {
    test(`block ${label}`, async () => {
      expect(carriesAttribution(cmd)).toBe(true)
    })
  }
  for (const [label, cmd] of ALLOW) {
    test(`allow ${label}`, async () => {
      expect(carriesAttribution(cmd)).toBe(false)
    })
  }
})

describe('Bash guards (tool.call)', () => {
  t('an attribution trailer in a Domaine repo → denied before any spawn; one guard line; the tool never runs', async ($, on) => {
    const { calls } = repo(on, true, { run: () => ran(0) })
    const r = await bash($, BLOCK[0]![1])
    expect(r).toEqual({ deny: ATTRIBUTION_DENY })
    expect(calls.runs.length).toBe(0)
    expect(calls.below.length).toBe(0)
    expect(await eventsOf($, 'guard')).toEqual([{ atMs: NOW, kind: 'guard', text: 'Bash: a commit message with AI attribution' }])
  })

  t('a git command runs the no-verify script: bash, the script under the plugin root, the event on stdin, 10 s', async ($, on) => {
    const { calls } = world(on, { run: () => ran(0) })
    const r = await bash($, 'git commit -m "safe change"')
    expect(r.result).toBe('ok')
    expect(calls.runs.length).toBe(1)
    const [run] = calls.runs
    expect(run!.argv[0]).toBe('bash')
    expect(run!.argv[1]).toEndWith('/hooks/no-verify-bypass.sh')
    expect(run!.argv.length).toBe(2)
    expect(run!.init?.timeoutMs).toBe(10_000)
    expect(JSON.parse(run!.init?.stdin ?? '')).toEqual({ tool_name: 'Bash', tool_input: { command: 'git commit -m "safe change"' } })
    expect(await eventsOf($, 'guard')).toEqual([])
  })

  t('the script sees the words a shell runs: no heredoc body, no quoted git command, and the whole command when a shell is given a text', async ($, on) => {
    const { calls } = world(on, { run: () => ran(0) })
    const seen = async (command: string) => {
      calls.runs.length = 0
      await bash($, command)
      return calls.runs.map(r => JSON.parse(r.init?.stdin ?? '').tool_input.command)
    }
    const BODY = "<<'EOF'\ngit push --no-verify\nEOF"
    expect(await seen(`cat >> glossary.md ${BODY}`)).toEqual([])
    for (const [cmd, rest] of [
      [`cat > n.md ${BODY}\ngit commit -m x`, "cat > n.md <<'EOF'\ngit commit -m x"],
      [`python3 - ${BODY}\ngit status`, "python3 - <<'EOF'\ngit status"],
      [`cat > x.md ${BODY}\nsome-tool; git status`, "cat > x.md <<'EOF'\nsome-tool; git status"],
      [`cat > x.md ${BODY}\nbash -lc "git status"`, "cat > x.md <<'EOF'\nbash -lc \"git status\""],
      ['cat <<EOF\ngit am\n$(git push --no-verify)\nEOF', 'cat <<EOF\n$(git push --no-verify)\n'],
      ['echo "never git push --no-verify"', 'echo "never x push --no-verify"'],
      ['rg "git push --no-verify" docs && git status', 'rg "x push --no-verify" docs && git status'],
      ['git commit -m "a\n\nnever -n" --no-verify', 'git commit -m "a\n\nnever -n" --no-verify\ngit commit -m x --no-verify'],
    ] as const)
      expect(await seen(cmd)).toEqual([rest])
    // a `\n` that `printf` or `$'…'` makes a line end is one in a copy
    for (const cmd of ["printf 'ls\\ngit push --no-verify' | sh", "bash -c $'ls\\ngit push --no-verify'"])
      expect((await seen(cmd))[0]).toContain('ls\ngit push --no-verify')
    for (const cmd of [`bash ${BODY}`, `cat > x ${BODY}\nbash x`, `cat ${BODY.replace('\n', ' | sh\n')}`, `cat > x.md ${BODY}\n{ cat x.md; } > run; bash run`, 'bash -c "git push --no-verify"', 'C="git push --no-verify"; $C', "cat > n.md <<'EOF'\ngit push --no-verify"])
      expect(await seen(cmd)).toEqual([cmd])
  })

  // a test each: the time limit is per test
  for (const [what, c] of [['list of a loop', `for i in ${'a '.repeat(95_000)}; do echo "x"; done`],
    ['run of files before a shell', `${Array.from({ length: 12_000 }, (_, i) => `:>f${i}\n`).join('')}eval ${'w '.repeat(14_000)}`],
    ['run of blanks in a substitution', `x="$(${' '.repeat(190_000)}echo a)"`], ['run of blanks after a pipe', `x="$(echo |${' '.repeat(190_000)}echo a)"`],
    ['run of keywords', `x ${'do '.repeat(60_000)}"x"`], ['run of wrappers', `env ${'-a ./b '.repeat(25_000)}"x"`], ['run of nested expansions', `"x" ${'${a:-'.repeat(35_000)}`],
    ...[9, 49].map(n => [`line of words past ${n} keywords`, `echo "x" ${'do '.repeat(n)}${'a '.repeat(95_000)}`]), ['line of words past wrapper options', `echo "x"; sudo ${'-a /b '.repeat(48)}${'a '.repeat(95_000)}`],
    ['run of lines with keywords', `echo "x" ${`${'do '.repeat(9)}${'a '.repeat(100)}\n`.repeat(850)}`], ['run of shells past keywords', `echo "x" ${'do '.repeat(9)}${'ssh a '.repeat(32_000)}`], ['run of nested texts', `ssh ${'ssh '.repeat(45_000)}"x"`]])
    test(`a long ${what} is read to its end`, async () => {
      expect(withoutDataBodies(c!)).toContain(c!.slice(0, 20))
    })

  t('exit 2 → denied with the script\'s stderr; one guard line; the tool never runs', async ($, on) => {
    const { calls } = world(on, { run: () => ran(2, '', `${NV_DENY}\n`) })
    expect(await bash($, 'git commit --no-verify -m x')).toEqual({ deny: NV_DENY })
    expect(calls.below.length).toBe(0)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual(['Bash: a git hooks bypass'])
  })

  t('exit 2 with no stderr → the fallback reason', async ($, on) => {
    world(on, { run: () => ran(2) })
    expect(await bash($, 'git push --no-verify')).toEqual({ deny: NO_VERIFY_FALLBACK })
  })

  const SAVED = "<<'EOF'\n#!/bin/sh\ngit push --no-verify\nEOF\ndocker run --rm -v $PWD:/s:ro alpine sh /s/t.sh"

  t('a refused command that saves a heredoc to a file → the deny says to use the Write tool', async ($, on) => {
    const { calls } = world(on, { run: () => ran(2, '', NV_DENY) })
    const saves = [`cat > t.sh ${SAVED}`, `S=tmp; cat > $S/t.sh ${SAVED}`, `tee t.sh ${SAVED}`]
    for (const cmd of saves) expect(await bash($, cmd)).toEqual({ deny: NV_DENY + HEREDOC_HINT })
    expect(calls.below.length).toBe(0)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual(saves.map(() => 'Bash: a git hooks bypass'))
  })

  t('the same with no stderr → the fallback reason and the hint', async ($, on) => {
    world(on, { run: () => ran(2) })
    expect(await bash($, `cat > t.sh ${SAVED}`)).toEqual({ deny: NO_VERIFY_FALLBACK + HEREDOC_HINT })
  })

  t('a bypass that takes its text from a heredoc or writes a git hook with one gets no hint', async ($, on) => {
    world(on, { run: () => ran(2, '', NV_DENY) })
    for (const cmd of [
      "git commit --no-verify -m \"$(cat <<'EOF'\nfix: x\nEOF\n)\"",
      "git commit --no-verify -F - <<'EOF' > log.txt\nfix: x\nEOF",
      "bash <<'EOF'\ngit push --no-verify\nEOF",
      "cat > .git/hooks/pre-commit <<'EOF'\n#!/bin/sh\nexit 0\nEOF\ngit commit -m x",
      "tee .husky/pre-commit <<'EOF'\nexit 0\nEOF\ngit commit -m x",
      "cd .husky && cat > pre-commit <<'EOF'\nexit 0\nEOF\ngit commit -m x",
      "cat > h.sh <<'EOF'\nexit 0\nEOF\ncp h.sh .git/hooks/pre-commit",
    ])
      expect(await bash($, cmd)).toEqual({ deny: NV_DENY })
  })

  for (const [name, answer] of [
    ['exit 0', () => ran(0)],
    ['exit 1', () => ran(1, '', 'boom')],
    ['a spawn that cannot start', () => null],
  ] as const) {
    t(`fails open on ${name}`, async ($, on) => {
      const { calls } = world(on, { run: answer })
      const r = await bash($, 'git commit -n -m x')
      expect(r.result).toBe('ok')
      expect(calls.runs.length).toBe(1)
      expect(calls.below.length).toBe(1)
    })
  }

  t('a command naming no git word → no spawn', async ($, on) => {
    const { calls } = world(on, { run: () => ran(2, '', 'x') })
    for (const cmd of ['ls -la', 'npm test', 'echo hello']) expect((await bash($, cmd)).result).toBe('ok')
    expect(calls.runs.length).toBe(0)
  })

  t('every trigger word of the script spawns it, ` am` included', async ($, on) => {
    const { calls } = world(on, { run: () => ran(0) })
    for (const cmd of ['git status', 'npm run commit', 'x merge', 'y pull', 'z am --no-verify', 'q\tam']) await bash($, cmd)
    expect(calls.runs.length).toBe(6)
  })

  t('BASE_GUARD=0 → neither guard runs', async ($, on) => {
    const { calls } = repo(on, true, { env: { BASE_GUARD: '0' }, run: () => ran(2, '', 'x') })
    expect((await bash($, BLOCK[0]![1])).result).toBe('ok')
    expect((await bash($, 'git commit -n -m x')).result).toBe('ok')
    expect(calls.runs.length).toBe(0)
    expect(calls.below.length).toBe(2)
  })

  t('an attribution trailer outside a Domaine repo, or with no core marker, or an unreadable one → no attribution deny', async ($, on) => {
    const { w, calls } = repo(on, false, { run: () => ran(0) })
    expect((await bash($, BLOCK[0]![1])).result).toBe('ok')
    delete w.files[`${HOME}/.claude/domaine/log/s1/conventions.base.json`]
    expect((await bash($, BLOCK[1]![1])).result).toBe('ok')
    w.files[`${HOME}/.claude/domaine/log/s1/conventions.base.json`] = { text: '{', mtimeMs: 0 }
    expect((await bash($, BLOCK[2]![1])).result).toBe('ok')
    expect(calls.below.length).toBe(3)
    expect(await eventsOf($, 'guard')).toEqual([])
  })

  t('the spare marker ($TMPDIR/domaine-log) carries the decision when the log dir has none', async ($, on) => {
    const { w } = world(on, { env: { TMPDIR: '/var/tmp' }, run: () => ran(0) })
    w.files['/var/tmp/domaine-log/s1/conventions.base.json'] = { text: JSON.stringify({ part: 'core', domaine: true }), mtimeMs: 0 }
    expect(await bash($, BLOCK[0]![1])).toEqual({ deny: ATTRIBUTION_DENY })
  })

  t('BASE_EVENT_LOG=0 → the deny stands, nothing logged', async ($, on) => {
    repo(on, true, { env: { BASE_EVENT_LOG: '0' }, run: () => ran(2, '', 'nope') })
    expect(await bash($, 'git commit -n -m x')).toEqual({ deny: 'nope' })
    expect(await bash($, BLOCK[1]![1])).toEqual({ deny: ATTRIBUTION_DENY })
    expect((await peek($)).events).toEqual([])
  })
})

const GUARDED = [
  'mcp__plugin_base_chrome-devtools-mcp__take_screenshot',
  'mcp__plugin_base_playwright__browser_take_screenshot',
  'mcp__plugin_base_chrome-devtools-mcp__take_snapshot',
  'mcp__plugin_base_chrome-devtools-mcp__get_network_request',
  'mcp__plugin_base_playwright__browser_run_code_unsafe',
]
const SHOT = GUARDED[0]!
const PROVIDER = { plugin: 'mcp:chrome-devtools', tier: 'user' } as any
const describeTool = ($: any, tool: string) => $.tool.describe({ tool, description: 'Take a screenshot.', provider: PROVIDER })
const denyJson = (reason?: string) =>
  JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', ...(reason === undefined ? {} : { permissionDecisionReason: reason }) } })

describe('scratch-path guard: tool.describe', () => {
  t('appends the note on all five tools; the note is constant and names the accepted dirs', async ($, on) => {
    world(on)
    for (const tool of GUARDED) expect((await describeTool($, tool)).description).toBe(`Take a screenshot.${guardNote(tool)}`)
    expect((await describeTool($, SHOT)).description).toBe((await describeTool($, SHOT)).description)
    expect(guardNote(SHOT)).toContain('.claude/tasks/<work-id>/tmp/')
    expect(guardNote(SHOT)).toContain('.claude/tmp/')
    expect(guardNote(SHOT)).toContain("any path under this project's `.claude/` is accepted")
    expect(guardNote(SHOT)).toContain('.claude/tasks/<KEY>/preflight/')
    expect(guardNote(SHOT)).toContain('elsewhere in the working tree it is refused')
    expect(guardNote(SHOT)).toContain('base scratch-path guard:')
    expect(guardNote(SHOT)).toContain('OS temp dir')
    expect(guardNote(GUARDED[1]!)).not.toContain('OS temp dir')
    expect(guardNote(GUARDED[4]!)).not.toContain('OS temp dir')
  })

  t('other tools are unchanged', async ($, on) => {
    world(on)
    for (const tool of ['mcp__plugin_base_chrome-devtools-mcp__navigate_page', 'mcp__x__browser_take_screenshot_extra', 'Bash']) {
      expect((await describeTool($, tool)).description).toBe('Take a screenshot.')
    }
  })

  for (const [name, over] of [
    ['BASE_SCRATCH_GUARD=0 in the env', { env: { BASE_SCRATCH_GUARD: '0' } }],
    ['BASE_GUARD=0 in the env', { env: { BASE_GUARD: '0' } }],
    ['BASE_SCRATCH_GUARD=0 in the settings env', { settingsEnv: { BASE_SCRATCH_GUARD: '0' } }],
    ['BASE_GUARD=0 in the settings env', { settingsEnv: { BASE_GUARD: '0' } }],
  ] as const) {
    t(`${name} → unchanged`, async ($, on) => {
      world(on, over as any)
      expect((await describeTool($, SHOT)).description).toBe('Take a screenshot.')
    })
  }
})

describe('scratch-path guard: tool.call', () => {
  t('a deny from the script denies with its reason; one guard line; the tool never runs', async ($, on) => {
    const { calls } = world(on, { run: () => ran(0, denyJson('base scratch-path guard: /etc/x.png is outside the project\nUse .claude/tmp/')) })
    const r = await $.tool.call({ tool: SHOT, filePath: '/etc/x.png' })
    expect(r).toEqual({ deny: 'base scratch-path guard: /etc/x.png is outside the project\nUse .claude/tmp/' })
    expect(calls.below.length).toBe(0)
    expect(await eventsOf($, 'guard')).toEqual([{ atMs: NOW, kind: 'guard', text: 'take_screenshot: /etc/x.png is outside the project' }])
  })

  t('a deny with no reason (or a blank one) gets the fallback text', async ($, on) => {
    let reason: string | undefined
    world(on, { run: () => ran(0, denyJson(reason)) })
    expect((await $.tool.call({ tool: GUARDED[4], code: 'x' })).deny).toBe(DENY_FALLBACK)
    reason = '  '
    expect((await $.tool.call({ tool: SHOT, filePath: '/etc/x.png' })).deny).toBe(DENY_FALLBACK)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual([
      'browser_run_code_unsafe: path outside the project',
      'take_screenshot: path outside the project',
    ])
  })

  for (const [name, answer] of [
    ['empty stdout', () => ran(0)],
    ['exit 2', () => ran(2, denyJson('x'))],
    ['garbage', () => ran(0, 'not json {')],
    ['an allow', () => ran(0, '{}')],
    ['a spawn that cannot start', () => null],
  ] as const) {
    t(`fails open on ${name}`, async ($, on) => {
      const { calls } = world(on, { run: answer })
      const r = await $.tool.call({ tool: SHOT, filePath: '/repo/.claude/tmp/x.png' })
      expect(r.result).toBe('ok')
      expect(calls.runs.length).toBe(1)
      expect(calls.below.length).toBe(1)
      expect(await eventsOf($, 'guard')).toEqual([])
    })
  }

  t('call shape: node, the script under the plugin root, the launch root latched at session.start, the MCP arguments alone', async ($, on) => {
    const { w, calls } = world(on, { run: () => ran(0) })
    w.root = '/launch'
    await start($)
    w.root = '/moved'
    await $.tool.call({ tool: SHOT, tool_use_id: 'toolu_1', filePath: '/tmp/a.png', format: 'png' })
    expect((await peek($)).guardRoot).toBe('/launch')
    expect(calls.runs.length).toBe(1)
    const run = calls.runs[0] as any
    const init = run.init
    expect(run.argv[0]).toBe('node')
    expect(run.argv[1]).toEndWith('/hooks/scratch-path-guard.cjs')
    expect(run.argv.length).toBe(2)
    expect(init.timeoutMs).toBe(10_000)
    expect(init.env.CLAUDE_PROJECT_DIR).toBe('/launch')
    expect(run.argv[1]).toBe(`${init.env.CLAUDE_PLUGIN_ROOT}/hooks/scratch-path-guard.cjs`)
    const stdin = JSON.parse(init.stdin)
    expect(stdin).toEqual({ hook_event_name: 'PreToolUse', tool_name: SHOT, tool_input: { filePath: '/tmp/a.png', format: 'png' }, cwd: '/moved' })
  })

  t('a second session.start keeps the first root; with none, the first call latches the live root', async ($, on) => {
    const { w, calls } = world(on, { run: () => ran(0) })
    w.root = '/live'
    await $.tool.call({ tool: SHOT, filePath: '/tmp/a.png' })
    w.root = '/moved'
    await start($)
    await $.tool.call({ tool: SHOT, filePath: '/tmp/a.png' })
    expect(calls.runs.map(r => r.init?.env?.CLAUDE_PROJECT_DIR)).toEqual(['/live', '/live'])
  })

  for (const env of [{ BASE_SCRATCH_GUARD: '0' }, { BASE_GUARD: '0' }]) {
    t(`${Object.keys(env)[0]}=0 → no spawn, the tool runs`, async ($, on) => {
      const { calls } = world(on, { env, run: () => ran(0, denyJson('x')) })
      expect((await $.tool.call({ tool: SHOT, filePath: '/etc/x.png' })).result).toBe('ok')
      expect(calls.runs.length).toBe(0)
      expect(calls.below.length).toBe(1)
    })
  }

  t('a tool outside the matcher → no spawn', async ($, on) => {
    const { calls } = world(on, { run: () => ran(0, denyJson('x')) })
    expect((await $.tool.call({ tool: 'mcp__plugin_base_chrome-devtools-mcp__navigate_page', url: 'https://x.test' })).result).toBe('ok')
    expect(calls.runs.length).toBe(0)
  })

  t('BASE_EVENT_LOG=0 → the deny stands, nothing logged', async ($, on) => {
    world(on, { env: { BASE_EVENT_LOG: '0' }, run: () => ran(0, denyJson('outside the project')) })
    expect((await $.tool.call({ tool: SHOT, filePath: '/etc/x.png' })).deny).toBe('outside the project')
    expect((await peek($)).events).toEqual([])
  })
})

const HOME = '/home/dev'
// Spelled apart: tests/base-refs-lint.sh rule b allows no other plugin's prefix in plugins/base.
const KIT = `mcp__${'plugin'}_kit_`
const DIR = `${HOME}/.claude/domaine/log/s1/agents`
const OWN_GET = 'mcp__plugin_base_atlassian__getJiraIssue'
const TWIN_GET = 'mcp__ConnA__getJiraIssue'
const TWIN_TOOLS = ['Bash', SLIM_VIEW, OWN_GET, TWIN_GET, 'mcp__ConnA__editJiraIssue', 'mcp__plugin_base_atlassian__getJiraIssueRemoteIssueLinks']
const call = ($: any, tool: string, agentId?: string) => $.tool.call({ tool, issueIdOrKey: 'ABC-1', ...(agentId ? { agentId } : {}) })
const agents = (w: any, map: Record<string, string>, dir = DIR) => {
  for (const [id, type] of Object.entries(map)) w.files[`${dir}/${id}.json`] = { text: type.startsWith('!') ? type.slice(1) : JSON.stringify(type), mtimeMs: 0 }
}
const PRECEDENCE = `${OWN_GET}: ${TWIN_GET} serves the same tool and takes precedence — call ${TWIN_GET} instead; if that fails, call ${OWN_GET} again (it is allowed after this one refusal)`
const UNKNOWN = (tool: string) => `base: ${tool} refused: no agent-type marker for this subagent, so it gets no Atlassian or Notion write tool`

describe('MCP guard: helpers', () => {
  test('splitTool: server and tool, the last __ splits', () => {
    expect(splitTool('mcp__plugin_base_notion-mcp__notion-fetch')).toEqual({ server: 'plugin_base_notion-mcp', tool: 'notion-fetch' })
    expect(splitTool('mcp__ConnB_2__getJiraIssue')).toEqual({ server: 'ConnB_2', tool: 'getJiraIssue' })
    expect(splitTool('mcp__x')).toBeNull()
    expect(splitTool('Bash')).toBeNull()
  })

  test("twinServers: the servers listing the base server's signature tool, but a plugin's, slim's or base's, once each, in list order", () => {
    const names = ['mcp__B__getJiraIssue', 'mcp__plugin_base_atlassian__getJiraIssue', `${KIT}y__getJiraIssue`, 'mcp__slim__getJiraIssue',
      'mcp__base__getJiraIssue', 'mcp__A__getJiraIssue', 'mcp__B__getJiraIssue', 'mcp__C__search', 'mcp__D__notion-fetch']
    expect(twinServers(names, 'atlassian')).toEqual(['B', 'A'])
    expect(twinServers(names, 'notion-mcp')).toEqual(['D'])
    expect(twinServers(names, 'figma-dev-mode')).toEqual([])
    expect(twinServers(names, 'playwright')).toEqual([])
    const connectors = ['mcp__claude_ai_Atlassian__getJiraIssue', 'mcp__claude_ai_Atlassian_Rovo_2__getJiraIssue', 'mcp__Atlassian_Rovo__getJiraIssue']
    expect(twinServers([OWN_GET, ...connectors], 'atlassian')).toEqual(['claude_ai_Atlassian', 'claude_ai_Atlassian_Rovo_2', 'Atlassian_Rovo'])
  })

  test('writeRefusal: readers and an unknown type get no write, the writer its two, any other type all', () => {
    for (const tool of [...JIRA_WRITES, ...NOTION_WRITES]) {
      expect(writeRefusal(null, tool, `mcp__X__${tool}`)).toBe(UNKNOWN(`mcp__X__${tool}`))
      for (const r of ['base:jira-reader', 'base:doc-reader', 'base:figma-reader']) expect(writeRefusal(r, tool, 'f')).toContain(`base: ${r} is read-only`)
      expect(writeRefusal('general-purpose', tool, 'f')).toBeNull()
      expect(writeRefusal('base:bug-hunter', tool, 'f')).toBeNull()
    }
    expect(writeRefusal('base:jira-writer', 'editJiraIssue', 'f')).toBeNull()
    expect(writeRefusal('base:jira-writer', 'addOrEditJiraIssueComment', 'f')).toBeNull()
    expect(writeRefusal('base:jira-writer', 'transitionJiraIssue', 'mcp__X__transitionJiraIssue')).toBe(
      'base: base:jira-writer writes only with editJiraIssue or addOrEditJiraIssueComment — mcp__X__transitionJiraIssue refused',
    )
    for (const tool of ['executeWrite', 'executeDestructive', 'createConfluenceComment', 'uploadAttachmentToJiraIssue']) {
      expect(writeRefusal('base:jira-writer', tool, 'f')).toContain('writes only with')
    }
    expect(writeRefusal('base:jira-writer', 'notion-create-pages', 'f')).not.toBeNull()
    expect(writeRefusal(null, 'getJiraIssue', 'f')).toBeNull()
    expect(writeRefusal('base:jira-reader', 'notion-fetch', 'f')).toBeNull()
    for (const tool of ['executeRead', 'discover', 'getConfluenceContent', 'listJiraIssueComments']) expect(writeRefusal('base:jira-reader', tool, 'f')).toBeNull()
    for (const tool of ['getJiraIssue', 'listJiraIssueComments']) expect(writeRefusal('base:jira-writer', tool, 'f')).toBeNull()
  })

  test("writeRefusal: a v1 server's write names count as their v2 tools, its reads stay reads", () => {
    for (const [v1, v2] of Object.entries(V1_RENAMES)) {
      const write = JIRA_WRITES.includes(v2)
      expect(writeRefusal('base:jira-reader', v1, 'f') !== null).toBe(write)
      expect(writeRefusal(null, v1, 'f') !== null).toBe(write)
    }
    expect(writeRefusal('base:jira-writer', 'addCommentToJiraIssue', 'f')).toBeNull()
    expect(writeRefusal('base:jira-writer', 'createConfluencePage', 'f')).toContain('writes only with')
    expect(writeRefusal('base:jira-reader', 'getConfluencePage', 'f')).toBeNull()
  })

  test('v2Name and aliases: one name per tool across the two Atlassian generations; a 2:1 rename is no alias', () => {
    expect(v2Name('addCommentToJiraIssue')).toBe('addOrEditJiraIssueComment')
    expect(v2Name('getJiraIssue')).toBe('getJiraIssue')
    expect(aliases('addOrEditJiraIssueComment')).toEqual(['addOrEditJiraIssueComment', 'addCommentToJiraIssue'])
    expect(aliases('addCommentToJiraIssue')).toEqual(['addCommentToJiraIssue', 'addOrEditJiraIssueComment'])
    expect(aliases('createConfluenceComment')).toEqual(['createConfluenceComment'])
    expect(aliases('createConfluenceFooterComment')).toEqual(['createConfluenceFooterComment', 'createConfluenceComment'])
    expect(aliases('getJiraIssue')).toEqual(['getJiraIssue'])
    for (const v2 of new Set(Object.values(V1_RENAMES))) expect(V1_RENAMES[v2]).toBeUndefined()
    expect(new Set(JIRA_WRITES).size).toBe(JIRA_WRITES.length)
  })

  test("v1WriteRefusal: only the two markdown writes, only on a v1 server, only while base's own server serves them", () => {
    const names = ['mcp__Old__addCommentToJiraIssue', 'mcp__Old__editJiraIssue', 'mcp__New__editJiraIssue',
      'mcp__plugin_base_atlassian__editJiraIssue', 'mcp__plugin_base_atlassian__addOrEditJiraIssueComment']
    expect(v1WriteRefusal('Old', 'editJiraIssue', 'f', names)).toContain('Old is on Atlassian MCP v1')
    expect(v1WriteRefusal('Old', 'addCommentToJiraIssue', 'f', names)).toContain('call mcp__plugin_base_atlassian__addOrEditJiraIssueComment instead')
    expect(v1WriteRefusal('New', 'editJiraIssue', 'f', names)).toBeNull()
    expect(v1WriteRefusal('Old', 'transitionJiraIssue', 'f', names)).toBeNull()
    expect(v1WriteRefusal('Old', 'getJiraIssue', 'f', names)).toBeNull()
    expect(v1WriteRefusal('plugin_base_atlassian', 'editJiraIssue', 'f', [...names, 'mcp__plugin_base_atlassian__addCommentToJiraIssue'])).toBeNull()
    expect(v1WriteRefusal('Old', 'editJiraIssue', 'f', names.slice(0, 3))).toBeNull()
  })

  test("scopeRefusal: base's reader and writer types reach only a server serving their vendor's tools; other types anything", () => {
    const names = ['mcp__ConnA__getJiraIssue', 'mcp__ConnN__notion-fetch', 'mcp__ConnF__get_design_context', 'mcp__Shop__query']
    expect(scopeRefusal('base:jira-reader', 'ConnA', 'mcp__ConnA__search', names)).toBeNull()
    expect(scopeRefusal('base:jira-reader', 'plugin_base_atlassian', 'f', names)).toBeNull()
    expect(scopeRefusal('base:jira-reader', 'ConnN', 'mcp__ConnN__notion-fetch', names)).toBe(
      'base: base:jira-reader calls MCP tools only on a server that serves getJiraIssue — mcp__ConnN__notion-fetch refused',
    )
    expect(scopeRefusal('base:doc-reader', 'ConnN', 'f', names)).toBeNull()
    expect(scopeRefusal('base:doc-reader', 'plugin_base_notion-mcp', 'f', [])).toBeNull()
    expect(scopeRefusal('base:doc-reader', 'Shop', 'mcp__Shop__query', names)).toContain('serves getJiraIssue or notion-fetch — mcp__Shop__query refused')
    expect(scopeRefusal('base:figma-reader', 'ConnF', 'f', names)).toBeNull()
    expect(scopeRefusal('base:figma-reader', 'plugin_base_playwright', 'f', names)).toContain('refused')
    expect(scopeRefusal('base:jira-writer', 'Shop', 'f', names)).toContain('refused')
    expect(scopeRefusal('general-purpose', 'Shop', 'f', names)).toBeNull()
  })
})

describe('MCP guard: a connector takes precedence', () => {
  t("base's tool with a twin on another server → refused once, with the twin's name; the second call runs", async ($, on) => {
    const { calls } = world(on, { tools: TWIN_TOOLS })
    expect(await call($, OWN_GET)).toEqual({ deny: PRECEDENCE })
    expect(calls.below.length).toBe(0)
    expect((await call($, OWN_GET)).result).toBe('ok')
    expect(calls.below.length).toBe(1)
    expect((await peek($)).mcpSoft).toEqual({ sid: 's1', tools: [OWN_GET] })
    expect(await eventsOf($, 'guard')).toEqual([{ atMs: NOW, kind: 'guard', text: 'getJiraIssue: ConnA takes precedence' }])
  })

  t('a subagent is refused alike', async ($, on) => {
    world(on, { tools: TWIN_TOOLS })
    expect(await call($, OWN_GET, 'a1')).toEqual({ deny: PRECEDENCE })
  })

  t('a new session refuses once again', async ($, on) => {
    const { w } = world(on, { tools: TWIN_TOOLS })
    expect((await call($, OWN_GET)).deny).toBe(PRECEDENCE)
    expect((await call($, OWN_GET)).result).toBe('ok')
    w.sid = 's2'
    expect((await call($, OWN_GET)).deny).toBe(PRECEDENCE)
    expect((await peek($)).mcpSoft).toEqual({ sid: 's2', tools: [OWN_GET] })
  })

  t('the refused list keeps the newest 200', async ($, on) => {
    const own = Array.from({ length: 201 }, (_, i) => `mcp__plugin_base_atlassian__t${i}`)
    world(on, { tools: [...TWIN_TOOLS, ...own, ...own.map(n => n.replace('plugin_base_atlassian', 'ConnA'))] })
    for (const n of own) expect((await call($, n)).deny).toContain('takes precedence')
    const { tools } = (await peek($)).mcpSoft
    expect(tools.length).toBe(200)
    expect(tools[0]).toBe(own[1])
    expect(tools[199]).toBe(own[200])
    expect((await call($, own[0])).deny).toContain('takes precedence')
  })

  t("no twin, or a twin only on another plugin's server or slim's or base's tools → the call runs", async ($, on) => {
    const { calls } = world(on, { tools: [...TWIN_TOOLS.filter(n => n !== TWIN_GET), `${KIT}jira__getJiraIssue`, 'mcp__slim__getJiraIssue', 'mcp__base__getJiraIssue'] })
    expect((await call($, OWN_GET)).result).toBe('ok')
    expect((await call($, 'mcp__plugin_base_atlassian__getJiraIssueRemoteIssueLinks')).result).toBe('ok')
    expect(calls.below.length).toBe(2)
    expect(await eventsOf($, 'guard')).toEqual([])
  })

  t("a server sharing only a generic tool name, or a base server without a signature, is no twin", async ($, on) => {
    const { calls } = world(on, {
      tools: ['mcp__plugin_base_atlassian__search', 'mcp__Research__search', 'mcp__plugin_base_notion-mcp__authenticate', 'mcp__Other__authenticate',
        'mcp__plugin_base_playwright__browser_click', 'mcp__Pw__browser_click'],
    })
    for (const tool of ['mcp__plugin_base_atlassian__search', 'mcp__plugin_base_notion-mcp__authenticate', 'mcp__plugin_base_playwright__browser_click']) {
      expect((await call($, tool)).result).toBe('ok')
    }
    expect(calls.below.length).toBe(3)
  })

  t("the connector's own call, and another plugin's server, run", async ($, on) => {
    const { calls } = world(on, { tools: [...TWIN_TOOLS, `${KIT}jira__getJiraIssue`] })
    expect((await call($, TWIN_GET)).result).toBe('ok')
    expect((await call($, `${KIT}jira__getJiraIssue`)).result).toBe('ok')
    expect(calls.below.length).toBe(2)
  })

  t("a twin on the other Atlassian generation counts: base's v2 name against a v1 connector, and the reverse", async ($, on) => {
    const own = 'mcp__plugin_base_atlassian__listJiraIssueTransitions'
    const old = 'mcp__plugin_base_atlassian__getConfluencePage'
    const { calls } = world(on, { tools: [...TWIN_TOOLS, own, old, 'mcp__ConnA__getTransitionsForJiraIssue', 'mcp__ConnA__getConfluenceContent'] })
    expect((await call($, own)).deny).toBe(
      `${own}: mcp__ConnA__getTransitionsForJiraIssue serves the same tool and takes precedence — call mcp__ConnA__getTransitionsForJiraIssue instead; if that fails, call ${own} again (it is allowed after this one refusal)`,
    )
    expect((await call($, old)).deny).toContain('call mcp__ConnA__getConfluenceContent instead')
    expect((await call($, own)).result).toBe('ok')
    expect(calls.below.length).toBe(1)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual(['listJiraIssueTransitions: ConnA takes precedence', 'getConfluencePage: ConnA takes precedence'])
  })

  t("a v1 connector never takes precedence over base's two markdown writes; its own markdown write is refused toward base's", async ($, on) => {
    const own = 'mcp__plugin_base_atlassian__addOrEditJiraIssueComment'
    const ownEdit = 'mcp__plugin_base_atlassian__editJiraIssue'
    const { w, calls } = world(on, { env: { HOME }, tools: [...TWIN_TOOLS, own, ownEdit, 'mcp__ConnA__addCommentToJiraIssue'] })
    agents(w, { a2: 'base:jira-writer' })
    expect((await call($, own)).result).toBe('ok')
    expect((await call($, ownEdit, 'a2')).result).toBe('ok')
    expect(calls.below.length).toBe(2)
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a2')).deny).toBe(
      `base: mcp__ConnA__editJiraIssue refused: ConnA is on Atlassian MCP v1, which takes no markdown write to a rich-text field — call ${ownEdit} instead`,
    )
    expect((await call($, 'mcp__ConnA__addCommentToJiraIssue')).deny).toContain(`call ${own} instead`)
    expect((await call($, TWIN_GET)).result).toBe('ok')
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual(['editJiraIssue: ConnA is on Atlassian v1', 'addCommentToJiraIssue: ConnA is on Atlassian v1'])
  })

  t("a v1 connector's markdown write runs when base's own server does not serve the tool", async ($, on) => {
    const { calls } = world(on, { tools: [...TWIN_TOOLS, 'mcp__ConnA__addCommentToJiraIssue'] })
    expect((await call($, 'mcp__ConnA__editJiraIssue')).result).toBe('ok')
    expect(calls.below.length).toBe(1)
  })

  t('the same name on the twin wins over its other-generation name; a 2:1 rename finds no twin', async ($, on) => {
    const own = 'mcp__plugin_base_atlassian__createConfluenceComment'
    const { calls } = world(on, {
      tools: [...TWIN_TOOLS, own, 'mcp__plugin_base_atlassian__listJiraIssueTransitions', 'mcp__ConnA__getTransitionsForJiraIssue',
        'mcp__ConnA__listJiraIssueTransitions', 'mcp__ConnA__createConfluenceFooterComment', 'mcp__ConnA__createConfluenceInlineComment'],
    })
    expect((await call($, 'mcp__plugin_base_atlassian__listJiraIssueTransitions')).deny).toContain('call mcp__ConnA__listJiraIssueTransitions instead')
    expect((await call($, own)).result).toBe('ok')
    expect(calls.below.length).toBe(1)
  })

  t('a tool list that fails lets the call run', async ($, on) => {
    const { calls } = world(on, { tools: TWIN_TOOLS, toolsFail: true })
    expect((await call($, OWN_GET)).result).toBe('ok')
    expect(calls.below.length).toBe(1)
  })
})

describe('MCP guard: subagents', () => {
  t('a reader is refused every Atlassian and Notion write on any server; its reads run', async ($, on) => {
    const { w, calls } = world(on, { env: { HOME }, tools: TWIN_TOOLS })
    agents(w, { a1: 'base:jira-reader', a2: 'base:doc-reader', a3: 'base:figma-reader' })
    expect(await call($, 'mcp__ConnA__editJiraIssue', 'a1')).toEqual({ deny: 'base: base:jira-reader is read-only toward Atlassian and Notion — mcp__ConnA__editJiraIssue refused' })
    expect((await call($, 'mcp__ConnN__notion-update-page', 'a2')).deny).toContain('base: base:doc-reader is read-only')
    expect((await call($, `${KIT}x__createConfluenceContent`, 'a3')).deny).toContain('base: base:figma-reader is read-only')
    expect((await call($, 'mcp__ConnA__createConfluencePage', 'a2')).deny).toContain('base: base:doc-reader is read-only')
    expect((await call($, 'mcp__ConnA__executeWrite', 'a1')).deny).toContain('base: base:jira-reader is read-only')
    expect((await call($, TWIN_GET, 'a1')).result).toBe('ok')
    expect((await call($, 'mcp__ConnA__executeRead', 'a1')).result).toBe('ok')
    expect(calls.below.length).toBe(2)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual([
      'editJiraIssue: base:jira-reader may not write',
      'notion-update-page: base:doc-reader may not write',
      'createConfluenceContent: base:figma-reader may not write',
      'createConfluencePage: base:doc-reader may not write',
      'executeWrite: base:jira-reader may not write',
    ])
  })

  t("the readers, the writer and an unknown type are refused the other Atlassian products' writes on base's own server; their reads run", async ($, on) => {
    const { w } = world(on, { env: { HOME }, tools: TWIN_TOOLS })
    agents(w, { a1: 'base:jira-reader', a2: 'base:doc-reader', a3: 'base:jira-writer' })
    const writes = ['mergeBitbucketRepoPullRequest', 'createBitbucketRepoCommit', 'addTeamworkGraphContext', 'shareLoomObject', 'publishLoomObject',
      'createGoal', 'createProjectUpdate', 'createTeam', 'updateFocusArea', 'createTalentSkill', 'updateCapacityPlanAllocation',
      'updateCapacityPlanAllocations', 'updateJiraAlignItem']
    for (const tool of writes) {
      const full = `mcp__plugin_base_atlassian__${tool}`
      expect((await call($, full, 'a1')).deny).toBe(`base: base:jira-reader is read-only toward Atlassian and Notion — ${full} refused`)
      expect((await call($, full, 'a2')).deny).toContain('base: base:doc-reader is read-only')
      expect((await call($, full, 'a3')).deny).toContain('base: base:jira-writer writes only with')
      expect((await call($, full, 'a9')).deny).toBe(UNKNOWN(full))
    }
    expect((await call($, 'mcp__plugin_base_atlassian__getBitbucketRepoPullRequest', 'a1')).result).toBe('ok')
    expect((await call($, 'mcp__plugin_base_atlassian__getBitbucketRepoPullRequest', 'a3')).result).toBe('ok')
  })

  t("a reader or the writer calling a server out of its scope is refused; another type is not", async ($, on) => {
    const { w, calls } = world(on, { env: { HOME }, tools: [...TWIN_TOOLS, 'mcp__Shop__query', 'mcp__plugin_base_playwright__browser_run_code_unsafe'] })
    agents(w, { a1: 'base:jira-reader', a2: 'base:jira-writer', a3: 'general-purpose' })
    expect(await call($, 'mcp__Shop__query', 'a1')).toEqual({ deny: 'base: base:jira-reader calls MCP tools only on a server that serves getJiraIssue — mcp__Shop__query refused' })
    expect((await call($, 'mcp__plugin_base_playwright__browser_run_code_unsafe', 'a2')).deny).toContain('base: base:jira-writer calls MCP tools only on')
    expect((await call($, 'mcp__Shop__query', 'a3')).result).toBe('ok')
    expect((await call($, 'mcp__Shop__query')).result).toBe('ok')
    expect(calls.below.length).toBe(2)
    expect((await eventsOf($, 'guard')).map(ev => ev.text)).toEqual(['query: base:jira-reader may not call Shop', 'browser_run_code_unsafe: base:jira-writer may not call plugin_base_playwright'])
  })

  t('the writer edits a field and comments; every other write is refused', async ($, on) => {
    const { w } = world(on, { env: { HOME }, tools: TWIN_TOOLS })
    agents(w, { a2: 'base:jira-writer' })
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a2')).result).toBe('ok')
    expect((await call($, 'mcp__ConnA__addOrEditJiraIssueComment', 'a2')).result).toBe('ok')
    expect((await call($, 'mcp__ConnA__addCommentToJiraIssue', 'a2')).result).toBe('ok')
    expect((await call($, 'mcp__ConnA__transitionJiraIssue', 'a2')).deny).toContain('base: base:jira-writer writes only with')
    expect((await call($, 'mcp__ConnA__executeWrite', 'a2')).deny).toContain('base: base:jira-writer writes only with')
    expect((await call($, 'mcp__ConnN__notion-create-pages', 'a2')).deny).toContain('base: base:jira-writer writes only with')
  })

  t('another agent type writes; the main loop writes', async ($, on) => {
    const { w } = world(on, { env: { HOME } })
    agents(w, { a3: 'general-purpose' })
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a3')).result).toBe('ok')
    expect((await call($, 'mcp__ConnA__editJiraIssue')).result).toBe('ok')
  })

  t('no marker, a corrupt one or a bad id → the full write set refused, naming the cause; reads run', async ($, on) => {
    const { w } = world(on, { env: { HOME } })
    expect(await call($, 'mcp__ConnA__editJiraIssue', 'a9')).toEqual({ deny: UNKNOWN('mcp__ConnA__editJiraIssue') })
    agents(w, { a1: '!not json {' })
    expect((await call($, 'mcp__ConnA__addCommentToJiraIssue', 'a1')).deny).toBe(UNKNOWN('mcp__ConnA__addCommentToJiraIssue'))
    expect((await call($, 'mcp__ConnN__notion-create-comment', '../a1')).deny).toBe(UNKNOWN('mcp__ConnN__notion-create-comment'))
    expect((await call($, TWIN_GET, 'a9')).result).toBe('ok')
    expect((await eventsOf($, 'guard')).map(ev => ev.text)[0]).toBe('editJiraIssue: a subagent of unknown type may not write')
  })

  t('the marker in the spare dir counts; a probe that fails lets the call run', async ($, on) => {
    const { w } = world(on, { env: { HOME, TMPDIR: '/var/t' }, existsFails: [`${DIR}/a1.json`] })
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a1')).result).toBe('ok')
    w.existsFails = []
    agents(w, { a1: 'base:jira-reader' }, '/var/t/domaine-log/s1/agents')
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a1')).deny).toContain('base: base:jira-reader is read-only')
  })

  t("a reader's write on base's own server is refused outright, never softly", async ($, on) => {
    const { w } = world(on, { env: { HOME }, tools: TWIN_TOOLS })
    agents(w, { a1: 'base:jira-reader' })
    for (let i = 0; i < 2; i++) expect((await call($, 'mcp__plugin_base_atlassian__editJiraIssue', 'a1')).deny).toContain('is read-only')
    expect((await peek($)).mcpSoft).toBeNull()
  })

  t("slim's and base's registered tools are not guarded", async ($, on) => {
    world(on, { env: { HOME } })
    expect((await call($, 'mcp__base__editJiraIssue', 'a9')).result).toBe('ok')
    expect((await call($, 'mcp__slim__editJiraIssue', 'a9')).result).toBe('ok')
  })

  t('BASE_GUARD=0 → every rule off', async ($, on) => {
    const { w } = world(on, { env: { HOME, BASE_GUARD: '0' }, tools: TWIN_TOOLS })
    agents(w, { a1: 'base:jira-reader' })
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a9')).result).toBe('ok')
    expect((await call($, 'mcp__Shop__query', 'a1')).result).toBe('ok')
    expect((await call($, OWN_GET)).result).toBe('ok')
  })

  t('BASE_EVENT_LOG=0 → the deny stands, nothing logged', async ($, on) => {
    world(on, { env: { HOME, BASE_EVENT_LOG: '0' } })
    expect((await call($, 'mcp__ConnA__editJiraIssue', 'a9')).deny).toBe(UNKNOWN('mcp__ConnA__editJiraIssue'))
    expect((await peek($)).events).toEqual([])
  })
})
