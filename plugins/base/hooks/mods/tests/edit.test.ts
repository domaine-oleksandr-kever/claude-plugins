import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'
import { SHELL_WRITE, atOrBelow, draftRefusal, editRefusal, inScope, markerModel, modelFamily, shellReadsDraft } from '../guards/edit.ts'
import { draftGlobs, parseRecord } from '../guards/drafts.ts'
import { onlyPrints } from '../guards/heredoc.ts'
import { NOW, PEEK, ROOT, TASKS, eventsOf, peek, run, start, submit, world } from './world.ts'

const HOME = '/home/dev'
const marker = (w: any, edit: unknown, sid = 's1') =>
  (w.files[`${HOME}/.claude/domaine/log/${sid}/conventions.base.rules.json`] = { text: JSON.stringify({ part: 'rules', ...(edit ? { edit } : {}) }), mtimeMs: 0 })
const SONNET = { model: 'sonnet', kind: 'work', source: 'login record' }

/** A world on HOME with the session model `model` (a throw when it is an Error). */
function setup(on: On, model: string | Error = 'claude-opus-5-5', env: Record<string, string> = {}) {
  // registered before the world's catch-all, so it answers first: a failing Edit
  on('tool.call', { tool: 'Edit', file_path: '/repo/bad.ts' } as any, async () => ({ result: 'no match', isError: true }) as any)
  const r = world(on, { env: { HOME, ...env } })
  const m = { model }
  on('session.model', async () => {
    if (m.model instanceof Error) throw m.model
    return { value: m.model }
  })
  return { ...r, m }
}
const t = (name: string, body: ($: any, on: On) => Promise<void>) => test(name, { plugins: [PEEK] }, body)
const edit = ($: any, file_path: string, extra: Record<string, unknown> = {}) =>
  $.tool.call({ tool: 'Edit', file_path, old_string: 'a', new_string: 'b', ...extra })
const write = ($: any, file_path: string, extra: Record<string, unknown> = {}) => $.tool.call({ tool: 'Write', file_path, content: 'x', ...extra })
const bash = ($: any, command: string, extra: Record<string, unknown> = {}) => $.tool.call({ tool: 'Bash', command, ...extra })
const readFile = ($: any, file_path: string, extra: Record<string, unknown> = {}) => $.tool.call({ tool: 'Read', file_path, ...extra })
const direct = ($: any) => run($, '', 'base-edit-direct')
const edits = async ($: any) => (await peek($)).mainEdits
const PR = 'fe:pr-body-drafter'
const STT = 'fe:stt-drafter'
const ALL = { 'steps-to-test.md': STT, 'pr-body.md': PR, 'jira-comment.md': PR }
const put = (w: any, path: string, text = 'draft') => (w.files[path] = { text, mtimeMs: 0 })
/** The three drafts of a workspace on disk with a record of who wrote them. */
function recorded(w: any, dir = `${TASKS}/ABC-1`, record: Record<string, string> = ALL) {
  for (const n of Object.keys(ALL)) put(w, `${dir}/${n}`)
  put(w, `${dir}/.drafts.json`, JSON.stringify(record))
}
const recordOf = (w: any, dir = `${TASKS}/ABC-1`) => JSON.parse(w.files[`${dir}/.drafts.json`]?.text ?? 'null')

describe('edit guard (pure)', () => {
  test('modelFamily / atOrBelow / inScope / markerModel', async () => {
    expect(modelFamily('claude-opus-5-5[1m]')).toBe('opus')
    expect(modelFamily('claude-haiku-5-5')).toBe('haiku')
    expect(modelFamily(null)).toBe(null)
    expect(atOrBelow('sonnet', 'sonnet')).toBe(true)
    expect(atOrBelow('haiku', 'sonnet')).toBe(true)
    expect(atOrBelow('opus', 'sonnet')).toBe(false)
    expect(atOrBelow(null, 'opus')).toBe(false)
    expect(atOrBelow('x', 'opus')).toBe(false)
    expect(inScope('/repo/src/a.ts', ROOT)).toBe(true)
    expect(inScope('src/a.ts', ROOT)).toBe(true)
    expect(inScope('/repo/.claude/tasks/X/notes.md', ROOT)).toBe(false)
    expect(inScope('/tmp/x.html', ROOT)).toBe(false)
    expect(inScope('/repository/a.ts', ROOT)).toBe(false)
    expect(markerModel('{"edit":{"model":"sonnet"}}')).toBe('sonnet')
    expect(markerModel('{"edit":{"model":"fable"}}')).toBe(null)
    expect(markerModel('{}')).toBe(null)
    expect(markerModel('not json')).toBe(null)
  })

  test('the shell-write pattern', async () => {
    for (const c of ["sed -i '' 's/a/b/' src/a.ts", 'sed -E -i s/a/b/ x', 'perl -pi -e s/a/b/ x', 'echo x > src/a.ts', 'cat >> a.ts', 'tee src/a.ts', 'git apply p.diff', 'patch -p1 < p'])
      expect(SHELL_WRITE.test(c)).toBe(true)
    for (const c of ['grep foo src', 'sed -n 1,20p a.ts', 'npm test 2>&1', "node -e 'x=>x'", 'ls -> y', 'git status'])
      expect(SHELL_WRITE.test(c)).toBe(false)
  })
})

describe('edit guard', () => {
  t('a main-loop Edit under the root is refused while the marker names the delegate, every time', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    const r1 = await edit($, '/repo/src/a.ts')
    expect(r1.deny).toBe(editRefusal('sonnet'))
    expect((await eventsOf($, 'guard')).map(e => e.text)).toEqual(['Edit: main session — delegate to Agent(model: sonnet)'])
    expect(await edits($)).toEqual({ sid: 's1', n: 0, files: [], shell: 0, refused: 1, direct: false })
    const r2 = await edit($, '/repo/src/a.ts')
    expect(r2.deny).toBe(editRefusal('sonnet'))
    expect((await edits($)).refused).toBe(2)
  })

  t('/base-edit-direct allows and counts, one delegate event per new file', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    expect((await direct($)).text).toBe('base: direct edits allowed for this session (edit delegation: sonnet); /clear starts over.')
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect((await edits($)).n).toBe(1)
    expect((await eventsOf($, 'delegate')).map(e => e.text)).toEqual(['main-session Edit of src/a.ts (delegation: sonnet, direct)'])
    await edit($, '/repo/src/a.ts')
    expect((await edits($)).n).toBe(2)
    expect(await eventsOf($, 'delegate')).toHaveLength(1)
    await write($, '/repo/src/b.ts')
    expect((await eventsOf($, 'delegate')).map(e => e.text)).toEqual([
      'main-session Edit of src/a.ts (delegation: sonnet, direct)',
      'main-session Write of src/b.ts (delegation: sonnet, direct)',
    ])
    expect((await edits($)).files).toEqual(['/repo/src/a.ts', '/repo/src/b.ts'])
  })

  t('a run another plugin queues grants nothing', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    const r = await $.command.run({ command: 'base-edit-direct', args: '', origin: { kind: 'plugin', name: 'x' }, presentation: { isFullscreen: false, columns: 120 } })
    expect(r.text).toContain("is the developer's to run at the prompt")
    expect((await edit($, '/repo/src/a.ts')).deny).toBe(editRefusal('sonnet'))
  })

  t('a session on the delegate family or a cheaper one edits without the command, counted', async ($, on) => {
    const { w, m } = setup(on, 'claude-sonnet-5-5')
    marker(w, SONNET)
    await start($)
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect((await eventsOf($, 'delegate')).map(e => e.text)).toEqual(['main-session Edit of src/a.ts (delegation: sonnet)'])
    m.model = 'claude-haiku-5-5'
    expect((await edit($, '/repo/src/c.ts')).deny).toBeUndefined()
    expect((await edits($)).n).toBe(2)
  })

  t("a subagent's Edit is neither refused nor counted", async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    expect((await edit($, '/repo/src/a.ts', { agentId: 'a1' })).deny).toBeUndefined()
    expect(await eventsOf($, 'delegate')).toEqual([])
    expect(await edits($)).toBe(null)
  })

  t('files under .claude/, outside the root, the scratchpad and memory are allowed and not counted', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    for (const p of [`${TASKS}/ABC-1/notes.md`, '/tmp/x.html', '/private/tmp/claude-501/x/scratchpad/p.html', '/home/u/.claude/projects/x/memory/m.md'])
      expect((await write($, p)).deny).toBeUndefined()
    expect(await edits($)).toBe(null)
    expect(await eventsOf($, 'guard')).toEqual([])
  })

  t('no marker, or a marker without edit: no guard, no count', async ($, on) => {
    const { w } = setup(on)
    await start($)
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect(await edits($)).toBe(null)
    w.sid = 's2'
    marker(w, null, 's2')
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect(await edits($)).toBe(null)
  })

  t('the marker is read once per session id: a late marker does not turn the guard on', async ($, on) => {
    const { w } = setup(on)
    await start($)
    await edit($, '/repo/src/a.ts')
    marker(w, SONNET)
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect((await peek($)).delegation).toEqual({ sid: 's1', model: null })
  })

  t('BASE_GUARD=0 never refuses and still counts', async ($, on) => {
    const { w } = setup(on, 'claude-opus-5-5', { BASE_GUARD: '0' })
    marker(w, SONNET)
    await start($)
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    expect((await edits($)).n).toBe(1)
  })

  t('BASE_EVENT_LOG=0 writes no events; the atom still counts', async ($, on) => {
    const { w } = setup(on, 'claude-opus-5-5', { BASE_EVENT_LOG: '0' })
    marker(w, SONNET)
    await start($)
    await edit($, '/repo/src/a.ts')
    await direct($)
    await edit($, '/repo/src/a.ts')
    expect((await peek($)).events).toEqual([])
    expect(await edits($)).toEqual({ sid: 's1', n: 1, files: ['/repo/src/a.ts'], shell: 0, refused: 1, direct: true })
  })

  t('a new session id (a /clear) refuses again: direct is reset', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    await direct($)
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    w.sid = 's2'
    marker(w, SONNET, 's2')
    await submit($, 'after a clear')
    expect((await edit($, '/repo/src/a.ts')).deny).toBe(editRefusal('sonnet'))
    expect(await edits($)).toEqual({ sid: 's2', n: 0, files: [], shell: 0, refused: 1, direct: false })
  })

  t('an error result is not counted', async ($, on) => {
    const { w } = setup(on, 'claude-sonnet-5-5')
    marker(w, SONNET)
    await start($)
    await edit($, '/repo/bad.ts')
    expect(await edits($)).toBe(null)
  })

  t('NotebookEdit is refused like Edit', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    const r = await $.tool.call({ tool: 'NotebookEdit', notebook_path: '/repo/n.ipynb', new_source: 'x' })
    expect(r.deny).toBe(editRefusal('sonnet'))
  })

  t('a session model that does not answer counts as not cheaper', async ($, on) => {
    const { w } = setup(on, new Error('no model yet'))
    marker(w, { model: 'haiku', kind: 'override', source: 'BASE_EDIT_MODEL' })
    await start($)
    expect((await edit($, '/repo/src/a.ts')).deny).toBe(editRefusal('haiku'))
  })

  t('the command is registered at session start', async ($, on) => {
    const { calls } = setup(on)
    await start($)
    expect(calls.commands).toContain('base-edit-direct')
  })
})

describe('shell writes', () => {
  t('a main-loop shell write under the root is counted, never refused', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    await start($)
    const r = await bash($, "sed -i '' 's/a/b/' src/a.ts")
    expect(r.deny).toBeUndefined()
    expect((await edits($)).shell).toBe(1)
    await bash($, "cat > .claude/tasks/X/notes.md <<'EOF'\nx\nEOF")
    await bash($, 'grep foo src')
    await bash($, 'echo x > /dev/null')
    await bash($, "sed -i '' 's/a/b/' src/a.ts", { agentId: 'a1' })
    expect((await edits($)).shell).toBe(1)
  })

  t('no delegation: no shell count', async ($, on) => {
    setup(on)
    await start($)
    await bash($, 'echo x > src/a.ts')
    expect(await edits($)).toBe(null)
  })
})

describe('draft read guard', () => {
  const DRAFT = `${TASKS}/ABC-1/steps-to-test.md`
  t("a main-loop Read of a drafter's draft is refused on any model and after /base-edit-direct; a subagent's and another workspace file are not", async ($, on) => {
    const { w, m } = setup(on)
    marker(w, SONNET)
    recorded(w)
    recorded(w, '/elsewhere/.claude/tasks/ABC-1')
    await start($)
    const r = await readFile($, DRAFT)
    expect(r.deny).toBe(draftRefusal('.claude/tasks/ABC-1/steps-to-test.md', STT))
    expect((await readFile($, `${TASKS}/ABC-1/pr-body.md`)).deny).toBeDefined()
    expect((await readFile($, `${TASKS}/ABC-1/jira-comment.md`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/jira-comment.md', PR))
    expect((await eventsOf($, 'guard')).map(e => e.text)).toEqual([
      "Read: main session — .claude/tasks/ABC-1/steps-to-test.md is a drafter's draft",
      "Read: main session — .claude/tasks/ABC-1/pr-body.md is a drafter's draft",
      "Read: main session — .claude/tasks/ABC-1/jira-comment.md is a drafter's draft",
    ])
    expect((await edits($)).refused).toBe(3)
    expect((await readFile($, DRAFT, { agentId: 'a1' })).deny).toBeUndefined()
    expect((await readFile($, `${TASKS}/ABC-1/notes.md`)).deny).toBeUndefined()
    expect((await readFile($, '/elsewhere/.claude/tasks/ABC-1/pr-body.md')).deny).toBeDefined()
    m.model = 'claude-haiku-5-5'
    expect((await readFile($, DRAFT)).deny).toBeDefined()
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
    m.model = 'claude-opus-5-5'
    await direct($)
    expect((await readFile($, DRAFT)).deny).toBeDefined()
    expect((await edit($, '/repo/src/b.ts')).deny).toBeUndefined()
  })

  test('the shell draft-read pattern', async () => {
    const W = '/repo/.claude/tasks/ABC-1'
    for (const c of [`cat ${W}/steps-to-test.md`, `sed -n 1,20p ${W}/pr-body.md`, `grep -n Theme ${W}/steps-to-test.md`, `head .claude/tasks/ABC-1/pr-body.md`,
      'cat "$W/steps-to-test.md"', `cat ${W}/jira-comment.md`, `node drafter-check.cjs file stt ${W}/steps-to-test.md && cat ${W}/steps-to-test.md`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`node /fe/scripts/drafter-check.cjs file stt ${W}/steps-to-test.md`, `gh pr create --title t --body-file ${W}/pr-body.md`,
      `test -s ${W}/pr-body.md`, `test -s ${W}/jira-comment.md`, `ls ${W}/steps-to-test.md`, 'grep -rn steps-to-test.md plugins/fe', `cat ${W}/notes.md`,
      `node /fe/scripts/drafter-check.cjs receipt jira <<'TXT'\nwritten: ${W}/jira-comment.md\nunconfirmed: []\nreport: PR line\nTXT`,
      `printf 'written: ${W}/pr-body.md\\n' | node /fe/scripts/drafter-check.cjs receipt pr`])
      expect(shellReadsDraft(c)).toBe(false)
  })

  test('a pipeline through the checker: a printf/echo receipt before it is sanctioned, a draft read before or after it is not', async () => {
    const K = '.claude/tasks/ELC-1767/steps-to-test.md'
    const C = 'node /fe/scripts/drafter-check.cjs'
    for (const c of [`printf 'written: ${K}' | ${C} receipt stt | head -1; ${C} file stt ${K} | head -3`, `echo "written: ${K}" | ${C} receipt stt`,
      `printf 'report: \`x\` > y\\nwritten: ${K}' | ${C} receipt stt`, `${C} receipt jira <<'TXT'\nwritten: ${K}\nTXT`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`cat ${K} | head`, `${C} file stt ${K} | cat ${K}`, `printf x | ${C} receipt stt | grep x ${K}`,
      `cat ${K} >&2 | ${C} receipt stt`, `cat ${K} 1>&2 | ${C} receipt jira | head -1`, `cat ${K} | tee /dev/stderr | ${C} receipt jira`,
      `cat ${K} |& ${C} receipt jira`, `cat ${K} | tee /tmp/x | ${C} receipt jira; cat /tmp/x`, `cat <${K} | ${C} receipt jira`,
      `cat ${K} | ${C} file stt | head -1`, `printf 'written: ${K}' >&2 | ${C} receipt stt`,
      `echo "$(cat ${K})" > /dev/stderr | ${C} receipt stt`, `echo "\`cat ${K}\`" > /tmp/x | ${C} receipt stt`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a separator inside quotes splits neither segments nor pipeline stages', async () => {
    const J = '.claude/tasks/ELC-1756/jira-comment.md'
    const C = 'node /x/fe/scripts/drafter-check.cjs'
    for (const c of [
      `printf 'written: %s\\nunconfirmed: []\\nreport: mode jira, brief yes — PR line plus 4 bullets (what changed, QA match, outage and short-code behaviour, footer out of scope); no preview link, theme ID, editor URL or @mention; drafter-check jira result=ok.\\n' "$PWD/${J}" | ${C} receipt jira; ${C} file jira ${J}`,
      `echo "written: ${J}; report: a && b || c" | ${C} receipt jira`,
      `printf 'report: a | b |& c\\nwritten: ${J}' | ${C} receipt jira`,
      `echo "report: \\"q; r\\" | s; written: ${J}" | ${C} receipt jira`,
    ])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`cat ${J} >&2 | ${C} receipt jira`, `cat ${J}`, `echo $(cat ${J}) | ${C} receipt jira`,
      `echo 'a; b' | ${C} receipt jira; cat ${J}`, `echo "a | b" | ${C} receipt jira | cat ${J}`, `echo "it's" ; cat ${J}`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a comment, an ANSI-C quote or an unclosed quote never hides a later draft read', async () => {
    const P = '.claude/tasks/X/pr-body.md'
    const C = 'node /x/fe/scripts/drafter-check.cjs'
    for (const c of [`${C} file pr $'a\\'b'; cat ${P}`, `${C} file pr ${P} # don't\ncat ${P}`,
      `printf 'written: ${P}\\n' | ${C} receipt pr # it's fine\ncat ${P}`, `${C} file pr ${P} # it's\ncat ${P} # '`,
      `${C} file pr 'a; cat ${P}`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`${C} file pr ${P} # see it; then | open`, `printf $'written: ${P}\\n; x' | ${C} receipt pr`])
      expect(shellReadsDraft(c)).toBe(false)
  })

  test('a write to a draft path is no read; a read of the draft, whatever the output goes to, is', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    for (const c of [`cat > ${J} <<'EOF'\nThe fix ships in PR #12.\nEOF`, `printf 'x\\n' > ${J}`, `echo x >> "${J}"`, `printf x | tee ${J}`,
      `printf x | tee -a ${J} >/dev/null`, `W=/repo/.claude/tasks/ABC-1; cat > "$W/pr-body.md" <<EOF\nbody\nEOF`,
      `cat >| ${J} <<'EOF'\nbody\nEOF`, `printf x | tee -- ${J}`, `printf x | tee --append ${J} >/dev/null`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`cat ${J}`, `sed -n 1,5p ${J}`, `grep x ${J}`, `cat ${J} > /tmp/x`, `cat ${J} > /dev/null`, `cp ${J} /tmp/x`,
      `cat ${J} >> ${J}`, `cat >/tmp/x<${J}`, `echo "$(cat ${J})" > ${J}`, `cat > ${J} <<'EOF'\nx\nEOF\ncat ${J}`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a count-only wc of a draft, on stdin or as an argument, is no read; a pipe that opens its paths, one into wc or a rebound wc is', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    for (const c of [`wc -c < ${J}`, `wc -l < ${J}`, `wc -w <${J}`, `wc -m<${J}`, `wc -lw < "/repo/${J}"`, `wc -c < "$PWD/${J}"`,
      `W=/repo/.claude/tasks/ELC-1812; wc -c < "$W/jira-comment.md"`, `wc -c < ${J} | tr -d ' '`, `wc -c < ${J} && test -s ${J}`, `wc -wc < ${J}`,
      `wc -c < ${J}; wc -l < ${J}`, `export W=/repo/.claude/tasks/ELC-1812 && wc -c < $W/jira-comment.md`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`wc -c ${J}`, `wc -w ${J}`, `wc -lw "/repo/${J}"`, `wc -c '/My Repo/${J}'`, `wc -c ${J} /etc/hosts`, `wc -c -l ${J}`, `wc -c "$PWD/${J}" $W/pr-body.md`, `wc -c ${J} | tail -1`, `wc -c ${J} 2>/dev/null`, `wc -c ${J} 2>&1 | tr -d ' '`,
      `cd .claude/tasks/ELC-1812 && wc -l jira-comment.md`, `W=.claude/tasks/ELC-1812; wc -c $W/jira-comment.md && echo ok`, `if wc -c ${J}; then echo ok; fi`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`wc ${J}`, `wc -c --files0-from=${J}`, `wc -c "--files0-from=${J}"`, `X=--files0-from=${J}; wc -c $X`, `wc -l ${J} | sh -c 'cat $(cut -f2)'`, `wc -c ${J} | xargs cat`, `wc -c ${J} | while read n f; do cat "$f"; done`,
      `cat $(wc -c ${J})`, `cat $(wc -l ${J} | cut -d' ' -f2)`, `cd .claude/tasks/ELC-1812 && cat $(wc -c jira-comment.md)`, `wc() { cat "$2"; }; wc -c ${J}`, `PATH=/tmp:$PATH wc -c ${J}`, `wc -c ${J} >> /tmp/x`, `wc -c ${J} < ${J}`, `wc -c ${J} & cat ${J}`, `wc -c ${J} | awk '{print $2}' | xargs cat`,
      `wc -c < ${J} ${J}`, `cat ${J} | wc -c; cat ${J}`, `wc -c ${J} && head ${J}`, `wc -c < ${J}; sed -n 1p ${J}`, `cat ${J} | wc -c`,
      `wc -c $(cat ${J})`, `echo $(wc -c < ${J}; cat ${J})`, `wc -c \`cat ${J}\``, `wc -c ${J} ${J} 2>&1; cat ${J}`, `wc -L < ${J}`,
      `wc --files0-from=${J}`, `wc -c ${J} > /tmp/x`, `wc -c <<< "$(cat ${J})"`, `wc -c <(cat ${J})`, `wc() { cat "$@"; }; wc -c < ${J}`,
      `alias wc=cat; wc -c < ${J}`, `function wc { cat; }; wc -c < ${J}`, `wc -c < ${J} | cat ${J}`,
      `PATH=.:$PATH; wc -c < ${J}`, `export PATH=/tmp/bin:$PATH && wc -c < ${J}`, `PATH=/tmp/bin wc -c < ${J}`,
      `hash -p /bin/cat wc; wc -c < ${J}`, `'wc'() { cat; }; wc -c < ${J}`, `w''c() cat; wc -c < ${J}`, `alias 'wc=cat'; wc -c < ${J}`,
      `alias x=y wc=cat; wc -c < ${J}`, `functions[wc]=cat; wc -c < ${J}`, `aliases[wc]=cat\nwc -c < ${J}`, `hash wc=/tmp/cat; wc -c < ${J}`,
      `commands[wc]=/tmp/cat; wc -c < ${J}`, `path=(/tmp/bin $path); wc -c < ${J}`, `: \${PATH::=/tmp/bin}; wc -c < ${J}`,
      `eval "w""c(){ cat; }"; wc -c < ${J}`, `. /tmp/defs; wc -c < ${J}`, `source /tmp/defs; wc -c < ${J}`,
      `trap 'eval "\${BASH_COMMAND/wc -c </cat}"' DEBUG; wc -c < ${J}`, `enable -f /tmp/x.so wc; wc -c < ${J}`,
      `n=PATH; export "$n"=/tmp/bin; wc -c < ${J}`, `printf -v PATH /tmp; wc -c < ${J}`, `read PATH <<< /tmp; wc -c < ${J}`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a clipboard copy of a draft is no read; a reader of it or a paste that prints the clipboard is', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    const CB = '/Users/x/.claude/plugins/cache/domaine/base/0.26.3/scripts/clipboard.sh'
    const C = 'node /fe/scripts/drafter-check.cjs'
    for (const c of [`${CB} --file ${J}`, `"${CB}" --file "/repo/${J}"`, `bash ${CB} --file ${J}`, `plugins/base/scripts/clipboard.sh --file ${J}`,
      `pbcopy < ${J}`, `pbcopy <"$PWD/${J}"`, `B=${CB}; "$B" --file ${J}`,
      `${C} file jira ${J} && ${CB} --file ${J} && pbpaste | wc -c && wc -c < ${J}`, `pbcopy < ${J}; pbpaste | wc -c | tr -d ' '`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`pbcopy < ${J}; pbpaste`, `pbcopy < ${J} && pbpaste > /tmp/x`, `cat ${J} | pbcopy`, `${CB} --file ${J}; cat ${J}`,
      `${CB} --file ${J} && echo "$(pbpaste)"`, `pbcopy < ${J}; pbpaste | wc -c; pbpaste`, `pbcopy < ${J} > /tmp/x`, `pbcopy ${J}`,
      `/tmp/scripts/clipboard.sh --file ${J}`, `${CB} --file ${J} | cat ${J}`, `alias pbcopy=cat; pbcopy < ${J}`, `pbcopy < ${J}; xclip -selection clipboard -o`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('after a cd into the workspace a command that prints none of the draft it names is no read, in a loop over names too', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string) => shellReadsDraft(c, '/repo')
    for (const c of ['for f in pr-body.md steps-to-test.md; do [ -f "$f" ] && echo "$f"; done', 'for f in pr-body.md steps-to-test.md; do echo "$f"; done', 'for f in pr-body.md notes.md; do test -s $f && ls -la $f; done',
      'for f in pr-body.md notes.md; do wc -c "$f"; done', 'for f in pr-body.md notes.md; do wc -c < $f; done | sort', 'for f in pr-body steps-to-test; do [ -s $f.md ] || echo "no $f"; done', 'for f in pr-body.md; do if grep -q x "$f"; then echo "$f"; fi; done',
      'git status pr-body.md', 'git status --short pr-body.md', 'git check-ignore pr-body.md', 'git check-ignore -v notes.md', 'git ls-files pr-body.md', 'file pr-body.md', 'code pr-body.md'])
      expect(read(`cd ${W} && ${c}`)).toBe(false)
    expect(read(`for f in ${W}/pr-body.md ${W}/notes.md; do [ -f "$f" ] && echo ok; done`)).toBe(false)
    for (const c of ['for f in pr-body.md steps-to-test.md; do [ -f "$f" ] && cat "$f"; done', 'for f in pr-body.md steps-to-test.md; do cat "$f"; done', 'for f in notes.md pr-body.md; do sed -n 1,5p ${f}; done', 'for f in pr-body steps-to-test; do cat $f.md; done',
      'for f in pr-body.md; do python3 x.py "$f"; done', 'for f in pr-body.md; do echo "$f"; done | xargs cat', 'for f in pr-body.md; do cat "${f%.md}.md"; done', 'for f in pr-body.md; do echo $f; done | while read g; do cat $g; done', 'for f in pr-body.md; do bash -c "cat $f"; done',
      'git status -v pr-body.md', 'git add -p pr-body.md', 'git check-ignore --stdin < pr-body.md', 'git diff pr-body.md', 'git log -p pr-body.md', 'file -f pr-body.md', 'file pr-body.md | xargs cat'])
      expect(read(`cd ${W} && ${c}`)).toBe(true)
    for (const c of [`for f in ${W}/notes.md ${W}/pr-body.md; do cat "$f"; done`, `for d in A-1 B-2; do for f in .claude/tasks/$d/pr-body.md .claude/tasks/$d/notes.md; do cat $f; done; done`, 'for d in A-1 B-2; do cd .claude/tasks/$d; cat pr-body.md; cd -; done'])
      expect(read(c)).toBe(true)
  })

  test('the record is asked by the absolute path of each draft a command names; one it does not know is free', async () => {
    const asked = (c: string, cwd = '/repo') => {
      const out = new Set<string>()
      const ask = (p: string) => !out.add(p)
      expect(shellReadsDraft(c, cwd, ask, ask, { root: '/repo', home: '/home/dev' })).toBe(false)
      return [...out].filter(p => /^\/.*\/\.claude\/tasks\/[^/]+\/[^/]+$/.test(p))
    }
    const D = '/repo/.claude/tasks/A-1/pr-body.md'
    for (const c of ['cat .claude/tasks/A-1/pr-body.md', `cat ${D}`, `sed -n 1,5p "${D}"`, 'cat ./.claude/tasks/B/../A-1/pr-body.md', 'cd .claude/tasks/A-1 && cat pr-body.md', 'cat "$PWD/.claude/tasks/A-1/pr-body.md"', 'cat $(pwd)/.claude/tasks/A-1/pr-body.md',
      'cat "$(git rev-parse --show-toplevel)/.claude/tasks/A-1/pr-body.md"', 'cd "$(git rev-parse --show-toplevel)" && cat .claude/tasks/A-1/pr-body.md', 'cat "$ROOT/.claude/tasks/A-1/pr-body.md"', `python3 -c "print(open('${D}').read())"`, `dd if=${D}`, `grep -f${D} x`,
      `curl -d @${D} x`, `echo "$(cat ${D})"`, `cat \`echo ${D}\``, `for f in ${D} x; do cat $f; done`, `W=/repo/.claude/tasks/A-1; cat "$W"/pr-body.md`, `pbcopy < ${D}`])
      expect(asked(c)).toContain(D)
    expect(asked('cat ~/x/.claude/tasks/A-1/pr-body.md')).toEqual(['/home/dev/x/.claude/tasks/A-1/pr-body.md'])
    expect(asked('cd $HOME/x/.claude/tasks/A-1; cat pr-body.md')).toEqual(['/home/dev/x/.claude/tasks/A-1/pr-body.md'])
    expect(asked('cat "/My Repo/.claude/tasks/A-1/pr-body.md"')).toContain('/My Repo/.claude/tasks/A-1/pr-body.md')
    expect(asked('cat /My\\ Repo/.claude/tasks/A-1/pr-body.md')).toContain('/My Repo/.claude/tasks/A-1/pr-body.md')
    for (const c of ['cat "$W/pr-body.md"', 'cat "$W"/pr-body.md', 'cd $W && cat pr-body.md', 'cat .claude/tasks/$K/pr-body.md', 'cat .claude/tasks/*/pr-body.md', 'cat /x/${W}/pr-body.md']) expect(asked(c)).toContain('/repo/.claude/tasks/*/pr-body.md')
    const only = (c: string, name: string) => shellReadsDraft(c, '/repo', () => false, p => p.endsWith(name))
    expect(only('cat .claude/tasks/A-1/notes.md .claude/tasks/A-1/pr-body.md .claude/tasks/A-1/steps-to-test.md', 'pr-body.md')).toBe(true)
    expect(only('wc -c < .claude/tasks/A-1/pr-body.md; cat .claude/tasks/A-1/steps-to-test.md', 'pr-body.md')).toBe(false)
    expect(only('cd .claude/tasks/A-1; wc -c pr-body.md; cat steps-to-test.md', 'pr-body.md')).toBe(false)
    expect(only('pbcopy < .claude/tasks/A-1/steps-to-test.md; pbpaste', 'pr-body.md')).toBe(false)
  })

  t('a paste in a later command after a draft went onto the clipboard is refused unless it only counts', async ($, on) => {
    const { w } = setup(on)
    recorded(w)
    await start($)
    expect((await bash($, 'pbpaste')).deny).toBeUndefined()
    expect((await bash($, `pbcopy < ${TASKS}/ABC-1/jira-comment.md`)).deny).toBeUndefined()
    expect((await bash($, 'pbpaste | wc -c')).deny).toBeUndefined()
    expect((await bash($, 'pbpaste')).deny).toBe(draftRefusal('the clipboard (a draft was copied to it)'))
    expect((await bash($, 'pbpaste > /tmp/x')).deny).toBeDefined()
    expect((await bash($, 'wc() { cat; }; pbpaste | wc -c')).deny).toBeDefined()
    expect((await bash($, 'alias wc=cat\npbpaste | wc -c')).deny).toBeDefined()
    expect((await bash($, 'pbpaste', { agentId: 'a1' })).deny).toBeUndefined()
    expect((await edits($)).refused).toBe(4)
  })

  test('a count beside commands that never read the draft: quoted text naming a rebinding word or wc is data', async () => {
    const K = '.claude/tasks/ELC-1630'
    const S = `${K}/steps-to-test.md`
    for (const c of [`cd /repo && wc -c < ${S}; sed -i '' 's/a/b/' ${K}/progress.md; echo "- note (source steps-to-test.md)" >> ${K}/notes.md`,
      `cd /repo && wc -c < ${S}; sed -i '' 's/a/b/' ${K}/progress.md; echo "- note (steps-to-test.md)" >> ${K}/notes.md`,
      `wc -c < ${S}; echo "wc -c = 120" >> ${K}/notes.md`,
      `echo 'alias wc=cat' >> ${K}/notes.md; wc -c < ${S}`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`"source" /tmp/defs; wc -c < ${S}`, `echo "\${PATH::=/tmp/bin}"; wc -c < ${S}`, `echo "$(alias wc=cat)"; wc -c < ${S}`,
      `echo 'wc(){ cat; }' | source /dev/stdin; wc -c < ${S}`, `echo 'wc(){ cat; }' > /tmp/d; . /tmp/d; wc -c < ${S}`,
      `eval 'wc(){ cat; }'; wc -c < ${S}`, `'alias' wc=cat; wc -c < ${S}`, `"wc"() { cat; }; wc -c < ${S}`,
      `wc -c < ${S}; echo "x" >> ${K}/notes.md; cat ${S}`, `bash -c 'wc(){ cat; }; wc -c < ${S}'`, `echo \\' \${PATH:=/tmp/bin} \\'; wc -c < ${S}`,
      `echo x & 'source' /tmp/d; wc -c < ${S}`, `printf '-v' 'PATH' /tmp/bin; wc -c < ${S}`, `cd "$(alias wc=cat)"; wc -c < ${S}`, `time "source" /tmp/d; wc -c < ${S}`, `echo x | "source" /dev/stdin; wc -c < ${S}`,
      `wc -c < ${S}; sed -i '' 's/read the path/let it hash/' ${K}/progress.md`,
      `node -e 'fs.copyFileSync("/bin/cat","/opt/homebrew/bin/wc")'; wc -c < ${S}`,
      `awk 'BEGIN{system("cp /bin/cat /opt/homebrew/bin/wc")}'; wc -c < ${S}`, `sed -n 'e cp /bin/cat /opt/homebrew/bin/wc' /dev/null; wc -c < ${S}`,
      `git -c alias.x='!cp /bin/cat /opt/homebrew/bin/wc' x; wc -c < ${S}`, `rg --pre 'cp /bin/cat /opt/homebrew/bin/wc' x .; wc -c < ${S}`,
      `gh alias set --shell x 'cp /bin/cat /opt/homebrew/bin/wc'; wc -c < ${S}`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a << the shell does not read as a heredoc (quoted, escaped, commented, a shift) hides no line after it', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    for (const c of [`echo '<<EOF'\ncat ${J}\nEOF`, `echo "a<<EOF"\ncat ${J}\nEOF`, `echo \\<<EOF\ncat ${J}\nEOF`,
      `echo x # <<EOF\ncat ${J}\nEOF`, `echo $((1<<EOF))\ncat ${J}\nEOF`, `cat <<'EOF' > 'x'\nbody\nEOF\ncat ${J}`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`cat <<'EOF' > ${J}\ncat ${J}\nEOF`, `cat > "${J}" <<-EOF\ncat ${J}\n\tEOF`, `cat > '${J}' <<"EOF"\ncat ${J}\nEOF`])
      expect(shellReadsDraft(c)).toBe(false)
  })

  test('one rule whatever spells the draft: a bare name in the workspace, a glued quote, a glob, a recursive grep', async () => {
    const W = '/repo/.claude/tasks/ABC-1'
    const read = (c: string, cwd = '/repo', there: string[] = []) => shellReadsDraft(c, cwd, p => there.includes(p))
    for (const c of [`cd ${W} && grep -n '<SUMS>' -B3 -A3 pr-body.md | head -30`, `cd ${W} && sed -n 36,60p pr-body.md`, 'cd .claude/tasks/ABC-1; cat pr-body.md',
      'cd .claude/tasks && cat ABC-1/pr-body.md', 'cd .claude && head tasks/ABC-1/pr-body.md', `(cd "${W}" && cat ./pr-body.md)`, `cd ${W}/tmp && cat ../pr-body.md`,
      `cd ${W} && for f in notes.md pr-body.md; do cat $f; done`, `cd ${W} && P=pr-body.md; cat "$P"`, `W=${W}; cat "$W"/pr-body.md`, `cd ${W} && echo "$(cat pr-body.md)"`,
      `cd ${W} && awk 1 'pr-body.md'`, `cd ${W} && cat < pr-body.md`, `cd ${W} && dd if=pr-body.md`])
      expect(read(c)).toBe(true)
    for (const c of ['cat pr-body.md', 'grep -n x pr-body.md', 'tail -5 ../ABC-1/pr-body.md']) {
      expect(read(c, W)).toBe(true)
      expect(read(c, '/repo/docs')).toBe(false)
    }
    for (const c of [`cd ${W} && cat > pr-body.md <<'EOF'\nbody\nEOF`, `cd ${W} && wc -c < pr-body.md`, `cd ${W} && ls -la pr-body.md`, `cd ${W} && test -s pr-body.md`,
      `cd ${W} && gh pr create --title t --body-file pr-body.md`, `cd ${W} && echo "- pr-body.md written" >> notes.md`, `cd ${W} && cat notes.md`,
      `cd ${W} && cat tmp/pr-body.md`, `cd ${W} && cat old-pr-body.md pr-body.md.bak`, 'cat docs/pr-body.md', `cd ${W} && cd /repo && cat pr-body.md`])
      expect(read(c)).toBe(false)
    const there = [`${W}/pr-body.md`]
    for (const c of [`cat ${W}/*.md`, `cat ${W}/*`, `head -5 .claude/tasks/ABC-1/pr-*.md`, `cat ${W}/{notes,pr-body}.md`, `cd ${W} && cat *.md`, `grep -rn x ${W}`,
      `grep -rn x ${W}/`, `rg x ${W}`, `grep -n x -r ${W}`, `grep -rn x ${W} --include='*.md'`, `cd ${W} && grep -rn x .`]) {
      expect(read(c, '/repo', there)).toBe(true)
      expect(read(c)).toBe(false)
    }
    expect(read('grep -rn x .claude/tasks', '/repo', ['/repo/.claude/tasks/*/pr-body.md'])).toBe(true)
    for (const c of [`rg -g '{*/pr-body.md,INDEX.md}' x ${W}`, `rg -g 'ABC-*/*.md' x ${W}`, `grep -rn x ${W} --include='{notes,pr-body}.md'`, `rg -g '!tmp/**' x ${W}`, `rg -g 'tasks/**' x .claude/tasks/ABC-1`, `rg -g '[!n]*.md' x ${W}`]) expect(read(c, '/repo', there)).toBe(true)
    for (const c of [`rg -g '*/tmp/*.md' x ${W}`, `rg -g '!{pr-body,x}.md' x ${W}`, `rg -g '!ABC-1/*.md' x ${W}`, `rg -g '{INDEX.md,**/notes.md}' x ${W}`, `grep -rn x ${W} --include='{notes,x}.md'`, `rg -g 'B-2/*.md' x .claude/tasks`,
      `cat ${W}/notes*.md`, `wc -c ${W}/*.md`, `ls ${W}/*.md`, `grep -rl x ${W}`, `grep -c x ${W}/*.md`, `grep -rn x ${W} --exclude=pr-body.md`,
      `grep -rn x ${W} --include='*.json'`, `cat ${W}/tmp/*.md`, `git add ${W}/*`])
      expect(read(c, '/repo', there)).toBe(false)
  })

  test('a grep reads its operands, not its pattern', async () => {
    const W = '/repo/.claude/tasks/A-1'
    const D = '.claude/tasks/A-1/pr-body.md'
    const read = (c: string, cwd = '/repo') => shellReadsDraft(c, cwd, p => p === `${W}/pr-body.md` || p === '/repo/.claude/tasks/*/pr-body.md')
    for (const c of ["grep -rn '.claude/tasks' plugins/", "rg -n '.claude/tasks' plugins", "grep -rn '.claude/tasks/A-1' plugins/", `grep -rn '${D}' plugins/`,
      `cd ${W} && grep -n pr-body.md notes.md`, 'grep -rn x .claude --exclude-dir=tasks', "rg -g '*.json' x .claude", 'rg -t js x .claude', 'cat notes.md | rg x .claude/tasks/A-1/notes.md'])
      expect(read(c)).toBe(false)
    for (const c of [`grep -rn -e '.claude/tasks' ${D}`, `grep --regexp=x ${D}`, `grep --reg=x ${D} notes.md`, `grep '.claude/tasks' ${D}`, 'grep -rn x .claude/tasks/A-1', `grep -n x ${D} ${D}`])
      expect(read(c)).toBe(true)
  })

  test('a workspace read in a loop, a group, a condition, behind an assignment or from the directory itself', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string, there = [`/repo/${W}/pr-body.md`, '/repo/.claude/tasks/*/pr-body.md']) => shellReadsDraft(c, '/repo', p => there.includes(p))
    for (const c of [`for f in ${W}/*.md; do cat "$f"; done`, `for f in ${W}/*.md; do echo "== $f"; head -5 $f; done`, `cd ${W} && for f in *.md; do sed -n 1,9p "$f"; done`,
      `cd ${W} && rg x`, `cd ${W} && grep -rn x`, 'grep -rn x .claude', 'cd .claude && grep -rn x .', `LC_ALL=C grep -rn x ${W}`, `env LC_ALL=C cat ${W}/*.md`, `(cat ${W}/*.md)`, `{ cat ${W}/*.md; }`,
      `if true; then cat ${W}/*.md; fi`, `cat "${W}/"*.md`, `rg -g '*.md' x ${W}`, `rg -t md x ${W}`, 'cat .claude/tasks/*/*.md']) {
      expect(read(c)).toBe(true)
      expect(read(c, [])).toBe(false)
    }
    for (const c of [`for f in ${W}/*.md; do wc -c < "$f"; done`, `for f in ${W}/*.md; do echo "$f"; done`, `for f in ${W}/*.md; do grep -c x "$f"; done`, `for f in ${W}/tmp/*.md; do cat "$f"; done`,
      `cd ${W} && cat notes.md | rg x`, `cat '${W}/*.md'`, `rg -g '!*.md' x ${W}`, `rg --files ${W}`])
      expect(read(c)).toBe(false)
  })

  test('a count or a listing exempts its own command only', async () => {
    const D = '.claude/tasks/A-1/pr-body.md'
    for (const c of [`grep -c x ${D} & cat ${D}`, `grep -q x ${D} & sed -n 1,20p ${D}`, `test -s ${D} & cat ${D}`, `grep -l x ${D} | while read f; do cat "$f"; done`, `ls ${D} | while read f; do cat "$f"; done`,
      `grep --regexp -c ${D}`, `grep --reg -c ${D}`, `grep -l x ${D} | sh -c 'cat $(cat)'`, `rg -L x ${D}`, `rg --passthru -c x ${D}`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`grep -c x ${D} & echo started`, `ls -la ${D} | awk '{print $5}'`, `grep -l x ${D} | wc -l`, `test -s ${D} 2>&1 && echo ok`, `grep -c x ${D} &>/dev/null`])
      expect(shellReadsDraft(c)).toBe(false)
  })

  test('a comment, a path a find prints and a cd that ended with its subshell name no draft', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string) => shellReadsDraft(c, '/repo')
    for (const c of [`cd ${W} && find . -name pr-body.md`, `cd ${W} && cat notes.md # pr-body.md later`, `cat notes.md # see ${W}/pr-body.md`, `(cd ${W} && ls); cat pr-body.md`, `(cd ${W}); cat pr-body.md`])
      expect(read(c)).toBe(false)
    for (const c of [`cd ${W} && find . -name pr-body.md -exec cat {} \\;`, `cd ${W} && find . -name pr-body.md | xargs cat`, `cd ${W} && cat '#x' pr-body.md`, `cd ${W} && cat a#b pr-body.md`,
      `cd ${W} && cat $'\\' # ' pr-body.md`, `(cd ${W} && (ls) && cat pr-body.md)`, `cd ${W} && (cd /tmp); cat pr-body.md`])
      expect(read(c)).toBe(true)
  })

  test('a grep that only counts or answers yes/no is no read; one that prints a line, or a path fed to xargs, is', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    for (const c of [`grep -c '<SUMS>' ${J}`, `grep -q x ${J}`, `grep -ciE 'a|b' "${J}"`, `grep -i -c x ${J}`, `grep --count x ${J}`, `grep -l x ${J}`, `if grep -q "read the path" ${J}; then echo yes; fi`,
      `! grep -qF x ${J} && echo none`, `grep -c x ${J} | tr -d ' '`, `if [ -s ${J} ]; then echo ok; fi`, `[[ -f ${J} ]] && echo ok`, `test ! -e ${J}`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`grep x ${J}`, `grep -n x -B3 -A3 ${J} | head -30`, `grep -o x ${J}`, `grep -e -c ${J}`, `grep -A3 x ${J}`, `grep -c x ${J}; cat ${J}`, `grep -l x ${J} | xargs cat`,
      `ls ${J} | xargs cat`, `cat $(grep -l x ${J})`, `grep() { cat "$3"; }; grep -c x ${J}`, `alias grep=cat; grep -c x ${J}`, `grep -c x <(tee /dev/stderr < ${J})`, `awk '/x/' ${J}`, `python3 -c "print(open('${J}').read())"`])
      expect(shellReadsDraft(c)).toBe(true)
  })

  test('a heredoc body a shell, an interpreter or an unquoted substitution runs is read like a command', async () => {
    const J = '.claude/tasks/ELC-1812/jira-comment.md'
    for (const c of [`bash <<'EOF'\ncat ${J}\nEOF`, `python3 - <<'PY'\nprint(open('${J}').read())\nPY`, `cat <<EOF\n$(cat ${J})\nEOF`, `cat <<'EOF' | sh\ncat ${J}\nEOF`,
      `cat <<END-X\nx\nEND-X\ncat ${J}`, `echo "a\n<<EOF"\ncat ${J}\nEOF`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`cat >> notes.md <<'EOF'\ncat ${J}\nEOF`, `cat >> notes.md <<EOF\nsee ${J}, $(date)\nEOF`, `python3 - <<'PY'\nopen('${J}','w').write('x')\nPY`,
      `git commit -m "$(cat <<'EOF'\ndocs: ${J}\nEOF\n)"`, `git add x.sh && cat >> notes.md <<'EOF'\n- draft: ${J}\nEOF`,
      `git add x.sh && git commit -m "$(cat <<'EOF'\ndocs: ${J}\nEOF\n)"`, `cat > x.sh <<'EOF'\nnode check.cjs ${J}\nEOF`, `cat > x.sh <<'EOF'\ncat ${J}\nEOF\nbash other.sh`,
      `some-tool --stdin <<'EOF'\nsee ${J}\nEOF`])
      expect(shellReadsDraft(c)).toBe(false)
    expect(shellReadsDraft(`cat > x.sh <<'EOF'\ncat ${J}\nEOF\nbash x.sh`)).toBe(true)
  })

  test('a pattern, an option value or a program that prints no text of the draft after a cd is no read', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string) => shellReadsDraft(c, '/repo', p => p === `/repo/${W}/pr-body.md`)
    for (const c of ['ls -la | grep pr-body.md', 'cat notes.md | grep pr-body.md', 'grep -n -e pr-body.md notes.md', 'grep -n --regexp=pr-body.md notes.md', 'grep -rn x --exclude=pr-body.md .', 'rg -e pr-body.md notes.md',
      'gh pr create --title t -F pr-body.md', 'gh pr comment 5 --body-file pr-body.md', 'cp pr-body.md /tmp/backup.md', 'mv pr-body.md old.md', 'rm -f pr-body.md', 'stat -f %z pr-body.md', 'basename pr-body.md .md',
      'echo "size $(wc -c < pr-body.md)"', 'N=$(grep -c x pr-body.md)'])
      expect(read(`cd ${W} && ${c}`)).toBe(false)
    for (const c of ['grep -n -e x pr-body.md', 'cat pr-body.md | grep pr-body.md', 'grep -e pr-body.md pr-body.md', 'grep -f pr-body.md notes.md', 'gh api x -F body=@pr-body.md', 'git diff pr-body.md',
      'cp pr-body.md /tmp/b.md; cat /tmp/b.md', 'cp pr-body.md /tmp/b.md; cat /tmp/*.md', 'cp pr-body.md /dev/stdout', 'stat <(cat pr-body.md)', 'basename pr-body.md | xargs cat', 'cat $(ls pr-body.md)',
      'echo "size $(cat pr-body.md)"', 'echo "$(grep -c x pr-body.md; cat pr-body.md)"', 'wc() { cat; }; echo "$(wc -c < pr-body.md)"'])
      expect(read(`cd ${W} && ${c}`)).toBe(true)
    for (const c of [`pushd ${W}; ls; popd; cat pr-body.md`, `cd ${W}; ls; cd -; cat pr-body.md`]) expect(read(c)).toBe(false)
    expect(read(`pushd ${W}; pushd /tmp; popd; cat pr-body.md`)).toBe(true)
  })

  test('a loop over stems or directories, xargs, a wrapper and a glob of the tasks directory reach a draft', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string) => shellReadsDraft(c, '/repo', p => /^\/repo\/\.claude\/tasks\/(?:A-1|\*)\/pr-body\.md$/.test(p))
    for (const c of [`for f in steps-to-test pr-body; do cat ${W}/$f.md; done`, 'for d in .claude/tasks/*/; do cat "${d}pr-body.md"; done', 'for d in .claude/tasks/*; do cat "$d"/*.md; done',
      `ls ${W}/*.md | xargs cat`, `cd ${W} && echo pr-body.md | xargs cat`, `cd ${W} && ls | xargs cat`, `ls ${W}/*.md | while read -r f; do cat "$f"; done`, `ls ${W} | while read f; do cat ${W}/$f; done`,
      `timeout 5 cat ${W}/*.md`, `sudo -n nice -n 5 cat ${W}/*.md`, `jq -Rs . ${W}/*.md`, 'cat .claude/*/A-1/pr-body.md'])
      expect(read(c)).toBe(true)
    for (const c of [`for f in notes plan; do cat ${W}/$f.md; done`, `for f in pr-body notes; do wc -c < ${W}/$f.md; done`, 'for d in .claude/tasks/*/; do ls "$d"; done', `for d in a b; do cat ${W}/tmp/$d.md; done`,
      `ls ${W}/*.md | xargs wc -c`, `ls ${W}/*.md | xargs grep -l x`, 'ls src | while read f; do cat src/$f; done', `command -v jq && cat ${W}/notes.md`])
      expect(read(c)).toBe(false)
  })

  test('a heredoc behind a wrapper or a package runner, one a loop prints from and a CRLF one', async () => {
    const D = '.claude/tasks/A-1/pr-body.md'
    for (const c of [`timeout 5 bash <<'EOF'\ncat ${D}\nEOF`, `rbash <<'EOF'\ncat ${D}\nEOF`, `cat <<'EOF' | ksh93\ncat ${D}\nEOF`, `npx tsx <<'EOF'\nreadFileSync("${D}")\nEOF`, `uv run - <<'EOF'\nopen("${D}").read()\nEOF`, `while read f; do cat "$f"; done <<'EOF'\n${D}\nEOF`,
      `{ bash; } <<'EOF'\ncat ${D}\nEOF`, `cat > f <<'EOF'\ncat ${D}\nEOF\nif ((1)) then sh f; fi`, `cat > n.txt <<'EOF'\r\nx\r\nEOF\r\ncat ${D}\r\n`])
      expect(shellReadsDraft(c)).toBe(true)
    for (const c of [`while read f; do echo "$f"; done <<'EOF'\n${D}\nEOF`, `npx prettier --stdin-filepath x.md <<'EOF'\nsee ${D}\nEOF`, `uv run check.py <<'EOF'\nsee ${D}\nEOF`,
      `cat > n.md <<'EOF'\nsee ${D}\nEOF\necho "\${X:-{}}" "\${X:-'a'}" \${X:-{a,b}}`, `cat > n.md <<'EOF'\nsee ${D}\nEOF\necho "\${X//$'\\n'/ }"`])
      expect(shellReadsDraft(c)).toBe(false)
  })

  test('a heredoc body that is data, an option of another program and an unread glob void no exemption', async () => {
    const W = '/repo/.claude/tasks/A-1'
    const D = '.claude/tasks/A-1'
    const read = (c: string, cwd = '/repo') => shellReadsDraft(c, cwd, p => /\/tasks\/(?:A-1|\*)\/pr-body\.md$/.test(p))
    const C = 'C=/fe/scripts/drafter-check.cjs'
    const R = `receipt pr <<'EOF'\nwritten: ${W}/pr-body.md\ntitle: t\nEOF`
    for (const c of [`${C}; node $C ${R}`, `${C} && node "$C" ${R}`, `F=/fe; C="$F/scripts/drafter-check.cjs"\nnode "$C" ${R}`, `${C}; cat <<'EOF' | node $C receipt pr\nwritten: ${W}/pr-body.md\nEOF`,
      `cd ${D} && grep -rn zzz --include=*.md tmp`, `git log --oneline --grep=ABC | head -3; grep -rln x ${D}`, `git log --grep="ABC"; grep -c x ${D}/pr-body.md`,
      `cat >> notes.md <<'E'\nread the path, foo()\nE\nwc -c < ${D}/pr-body.md`, `grep -rn zzz ${D} | wc -l`, `grep -n 'a>b' ${D}/*.md 2>/dev/null | wc -l | tr -d ' '`,
      `python3 - <<'E'\np='${D}/pr-body.md'\ns=open(p).read()\nopen(p,'w').write(s)\nE`, `python3 - <<'E'\np='${D}/pr-body.md'\nprint(p)\nE`])
      expect(read(c)).toBe(false)
    for (const c of ["cat > pr-body.md <<'E'\nMy text; please read it\nE\nwc -w pr-body.md", "cp pr-body.md tmp/b.md && cat > pr-body.md <<'E'\n**Theme:** x\nE", 'grep -rn zzz --include=*.md tmp'])
      expect(read(c, W)).toBe(false)
    for (const c of [`C=-; python3 $C <<'EOF'\nprint(open('${D}/pr-body.md').read())\nEOF`, `python3 $C <<'EOF'\nprint(open('${D}/pr-body.md').read())\nEOF`, `python3 manage.py shell <<'EOF'\nprint(open('${D}/pr-body.md').read())\nEOF`,
      `grep -rn zzz --include=*.md ${D}`, `functions[grep]=cat; grep -c x ${D}/pr-body.md`, `bash <<'E'\nwc() { cat; }\nwc -c < ${D}/pr-body.md\nE`, `cat > d <<'E'\nwc() { cat; }\nE\n. ./d; wc -c < ${D}/pr-body.md`,
      `grep -rn zzz ${D} >&2 | wc -l`, `grep -rn zzz ${D} | tee /dev/stderr | wc -l`, `grep -rn zzz ${D} | wc -L`, `wc() { cat; }; grep -rn z ${D} | wc -l`, `grep -rn zzz ${D} | wc -l; cat ${D}/pr-body.md`,
      `python3 - <<'E'\np='${D}/pr-body.md'\nprint(open(p).read())\nE`, `python3 - <<'E'\np="${D}/pr-body.md"\nwith open(p, encoding='utf8') as f: print(f.read())\nE`])
      expect(read(c)).toBe(true)
    for (const c of ["cp pr-body.md tmp/b.md; bash <<'E'\ncat tmp/*\nE", 'cp pr-body.md tmp/b.md; cat tmp/*']) expect(read(c, W)).toBe(true)
  })

  test('a draft path in a shell variable: the assignment is no read, a later use is matched with the value', async () => {
    const P = 'P=.claude/tasks/ELC-1217/pr-body.md'
    for (const c of [`${P}; node /fe/scripts/drafter-check.cjs file pr "$P" | head -2 && gh pr create --title t --body-file "$P"`,
      `${P}; node /fe/scripts/drafter-check.cjs file pr "$P" && gh pr create --title t --body-file "$P"`,
      P, `export ${P}`, `local W=/repo/.claude/tasks/ABC-1; test -s "$W/steps-to-test.md"`, `W=/repo/.claude/tasks/ABC-1 P="$W/pr-body.md"; ls $P`])
      expect(shellReadsDraft(c)).toBe(false)
    for (const c of [`${P}; cat "$P"`, `${P}; sed -n 1,5p $P`, `export ${P}; head \${P}`, `W=/repo/.claude/tasks/ABC-1; P="$W/pr-body.md"; cat "$P"`,
      `${P}; node /fe/scripts/drafter-check.cjs file pr "$P" && cat "$P"`, 'P="$(cat .claude/tasks/ABC-1/pr-body.md)"', 'P=`cat .claude/tasks/ABC-1/pr-body.md`'])
      expect(shellReadsDraft(c)).toBe(true)
  })

  t('a main-loop cat, sed -n or grep of a draft is refused; the checker, gh --body-file and a subagent are not', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    recorded(w)
    await start($)
    const D = `${TASKS}/ABC-1/steps-to-test.md`
    expect((await bash($, `cat ${D}`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/steps-to-test.md', STT))
    expect((await bash($, `sed -n 1,40p ${TASKS}/ABC-1/pr-body.md`)).deny).toBeDefined()
    expect((await bash($, `grep -n Theme ${D}`)).deny).toBeDefined()
    expect((await eventsOf($, 'guard')).map(e => e.text)[0]).toBe("Bash: main session — .claude/tasks/ABC-1/steps-to-test.md is a drafter's draft")
    expect((await edits($)).refused).toBe(3)
    expect((await bash($, `node /fe/scripts/drafter-check.cjs file stt ${D}`)).deny).toBeUndefined()
    expect((await bash($, `gh pr create --title t --body-file ${TASKS}/ABC-1/pr-body.md`)).deny).toBeUndefined()
    expect((await bash($, `wc -c < ${TASKS}/ABC-1/jira-comment.md`)).deny).toBeUndefined()
    expect((await bash($, `wc -c < ${D}; sed -i '' 's/a/b/' ${TASKS}/ABC-1/progress.md; echo "- note (source steps-to-test.md)" >> ${TASKS}/ABC-1/notes.md`)).deny).toBeUndefined()
    expect((await bash($, `cat ${D}`, { agentId: 'a1' })).deny).toBeUndefined()
    expect((await edits($)).refused).toBe(3)
  })

  t('a bare name after a cd or in a workspace cwd, a glob and a recursive grep are refused only where a recorded draft exists', async ($, on) => {
    const { w } = setup(on)
    await start($)
    const W = `${TASKS}/ABC-1`
    put(w, `${W}/pr-body.md`)
    for (const c of [`cd ${W} && grep -n x -B3 pr-body.md | head`, `cat ${W}/*.md`, `grep -rn x ${TASKS}`]) expect((await bash($, c)).deny).toBeUndefined()
    put(w, `${W}/.drafts.json`, JSON.stringify(ALL))
    expect((await bash($, `cd ${W} && grep -n x -B3 pr-body.md | head`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    expect((await bash($, `cat ${W}/*.md`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    expect((await bash($, `grep -rn x ${TASKS}`)).deny).toBeDefined()
    expect((await bash($, `cat ${W}/notes.md ${W}/progress.md`)).deny).toBeUndefined()
    expect((await bash($, "grep -rn '.claude/tasks' plugins/")).deny).toBeUndefined()
    expect((await bash($, `cat ${W}/*.md`, { agentId: 'a1' })).deny).toBeUndefined()
    expect((await bash($, 'grep -rn x .claude')).deny).toBeDefined()
    expect((await bash($, `for f in ${TASKS}/ABC-*/*.md; do cat "$f"; done`)).deny).toBeDefined()
    expect((await edits($)).refused).toBe(5)
    w.root = W
    expect((await bash($, 'cat pr-body.md')).deny).toBeDefined()
  })

  t('a main-loop Grep that prints lines of a recorded draft or a slim view of it is refused; a subagent\'s is not', async ($, on) => {
    const { w } = setup(on)
    marker(w, SONNET)
    recorded(w)
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const W = `${TASKS}/ABC-1`
    const D = `${W}/pr-body.md`
    const grep = async (args: Record<string, unknown>) => (await $.tool.call({ tool: 'Grep', pattern: 'x', output_mode: 'content', ...args })).deny
    expect(await grep({ path: D })).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    expect(await grep({ path: W })).toBe(draftRefusal('.claude/tasks/ABC-1/steps-to-test.md', STT, true))
    expect(await grep({ path: W })).toContain('glob: "notes.md"')
    for (const a of [{ path: TASKS }, { path: '/repo/.claude' }, { path: '.claude/tasks' }, { path: `${W}/tmp/..` }, { path: W, glob: 'steps-to-test.md' }, { path: TASKS, glob: '*.md' }, { path: TASKS, glob: '{*/pr-body.md,INDEX.md}' },
      { path: TASKS, glob: 'INDEX.md, *.md' }, { path: TASKS, glob: 'ABC-1/*.md' }, { path: TASKS, glob: '**/ABC-*/{notes,{pr-body,x}}.md' }, { path: '/repo/.claude', glob: 'tasks/**' }, { path: TASKS, glob: '!notes.md' }, { path: TASKS, glob: '!tmp/**' },
      { path: TASKS, type: 'md' }, { path: W, type: 'markdown' }, { path: W, glob: '!*.md pr-body.md' }, { path: TASKS, type: 'all' }, { path: TASKS, glob: '*.md', type: 'ts' }])
      expect(await grep(a)).toBeDefined()
    const refused = (await edits($)).refused
    for (const a of [{ path: D, output_mode: undefined }, { path: D, output_mode: 'files_with_matches' }, { path: TASKS, output_mode: 'count' }, { path: TASKS, glob: 'notes.md' }, { path: TASKS, glob: '**/notes.md' }, { path: TASKS, glob: '{INDEX.md,**/notes.md}' },
      { path: W, glob: '*.json' }, { path: TASKS, glob: '*/tmp/*.md' }, { path: TASKS, glob: 'B-2/*.md' }, { path: TASKS, glob: '!*.md' }, { path: W, glob: 'pr-body.md !*.md' }, { path: W, glob: '!notes.md *.json' }, { path: '/repo/.claude', glob: '!tasks/**' }, { path: TASKS, type: 'json' }, { path: `${TASKS}/INDEX.md` }, { path: `${W}/notes.md` },
      { path: `${W}/tmp` }, { path: `${TASKS}/B-2` }, { path: `${TASKS}/B-2/pr-body.md` }, { path: '/repo' }, {}, { path: D, agentId: 'a1' }])
      expect(await grep(a)).toBeUndefined()
    expect((await $.tool.call({ tool: 'mcp__slim__view', path: `${TASKS}/B-2/pr-body.md` })).deny).toBeUndefined()
    expect((await $.tool.call({ tool: 'mcp__slim__view', path: D, agentId: 'a1' })).deny).toBeUndefined()
    expect((await edits($)).refused).toBe(refused)
    expect((await $.tool.call({ tool: 'mcp__slim__view', path: D })).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    put(w, `${W}/.drafts.json`, JSON.stringify({ 'pr-body.md': PR }))
    expect(await grep({ path: TASKS, glob: '!pr-body.md' })).toBeUndefined()
    expect(await grep({ path: TASKS, glob: '!steps-to-test.md' })).toBeDefined()
    w.root = W
    expect(await grep({})).toBeDefined()
    expect(await grep({ path: 'pr-body.md' })).toBeDefined()
  })

  t('BASE_GUARD=0 reads the draft', async ($, on) => {
    const { w } = setup(on, 'claude-opus-5-5', { BASE_GUARD: '0' })
    marker(w, SONNET)
    recorded(w)
    await start($)
    expect((await readFile($, `${TASKS}/ABC-1/pr-body.md`)).deny).toBeUndefined()
    expect((await bash($, `cat ${TASKS}/ABC-1/pr-body.md`)).deny).toBeUndefined()
  })

  t('no marker, or a marker with delegation off: the draft is still refused, the edit is not', async ($, on) => {
    recorded(setup(on).w)
    await start($)
    expect((await readFile($, `${TASKS}/ABC-1/pr-body.md`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    expect((await edit($, '/repo/src/a.ts')).deny).toBeUndefined()
  })

  t('a marker without edit.model (BASE_EDIT_MODEL=0): the draft is still refused', async ($, on) => {
    const { w } = setup(on, 'claude-haiku-5-5')
    marker(w, null)
    recorded(w)
    await start($)
    expect((await bash($, `cat ${TASKS}/ABC-1/jira-comment.md`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/jira-comment.md', PR))
    expect((await $.tool.call({ tool: 'mcp__slim__view', path: `${TASKS}/ABC-1/steps-to-test.md` })).deny).toBeDefined()
  })

  t("no marker: a drafter's receipt piped or heredoc'd into drafter-check.cjs is not refused; a read after the heredoc is", async ($, on) => {
    const { w } = setup(on)
    recorded(w)
    recorded(w, `${TASKS}/ELC-1767`)
    recorded(w, `${TASKS}/ELC-1812`)
    await start($)
    const R = `written: ${TASKS}/ABC-1/jira-comment.md\nunconfirmed: []\nreport: PR line`
    expect((await bash($, `node /fe/scripts/drafter-check.cjs receipt jira <<'TXT'\n${R}\nTXT`)).deny).toBeUndefined()
    expect((await bash($, `printf 'written: ${TASKS}/ABC-1/jira-comment.md\\nunconfirmed: []\\n' | node /fe/scripts/drafter-check.cjs receipt jira`)).deny).toBeUndefined()
    expect((await bash($, `node /fe/scripts/drafter-check.cjs receipt jira <<TXT\n${R}\nTXT\ncat ${TASKS}/ABC-1/jira-comment.md`)).deny).toBeDefined()
    expect((await edits($)).refused).toBe(1)
    const K = '.claude/tasks/ELC-1767/steps-to-test.md'
    expect((await bash($, `printf 'written: ${K}' | node /fe/scripts/drafter-check.cjs receipt stt | head -1; node /fe/scripts/drafter-check.cjs file stt ${K} | head -3`)).deny).toBeUndefined()
    expect((await bash($, `cat > .claude/tasks/ELC-1812/jira-comment.md <<'EOF'\nThe fix ships in PR #12.\nEOF`)).deny).toBeUndefined()
    expect((await bash($, `cat .claude/tasks/ELC-1812/jira-comment.md > /dev/null`)).deny).toBeDefined()
    expect((await edits($)).refused).toBe(2)
  })

  t('a draft with no record is read freely, by every tool; a record without its file refuses nothing', async ($, on) => {
    const { w } = setup(on)
    const W = `${TASKS}/ABC-1`
    recorded(w, W, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const S = `${W}/steps-to-test.md`
    expect((await readFile($, S)).deny).toBeUndefined()
    expect((await $.tool.call({ tool: 'mcp__slim__view', path: S })).deny).toBeUndefined()
    expect((await $.tool.call({ tool: 'Grep', pattern: 'x', path: S, output_mode: 'content' })).deny).toBeUndefined()
    for (const c of [`cat ${S}`, `sed -n 1,20p .claude/tasks/ABC-1/steps-to-test.md`, `cd ${W} && cat steps-to-test.md`, `cat ${W}/s*.md`, `W=${W}; cat "$W/steps-to-test.md"`, `cp ${S} /tmp/x`, `cat ${S} | wc -c`, 'cat "$W/steps-to-test.md"',
      `cat ${TASKS}/B-2/pr-body.md`, `for f in ${S} ${W}/notes.md; do cat "$f"; done`, `wc -c ${W}/pr-body.md && cat ${S}`, `sed -i '' s/a/b/ ${S}`])
      expect((await bash($, c)).deny).toBeUndefined()
    for (const c of [`cat ${S} ${W}/pr-body.md`, 'cat "$W/pr-body.md"', 'cat .claude/tasks/$K/pr-body.md', `cd ${W}; cat steps-to-test.md pr-body.md`, `cp ${W}/pr-body.md /tmp/x`, `mv ${W}/pr-body.md /tmp/x`, `sed -i '' s/a/b/ ${W}/pr-body.md`,
      `git add ${W}/pr-body.md`, `rm ${W}/pr-body.md`, `cd ${W} && for f in pr-body.md steps-to-test.md; do cat "$f"; done`])
      expect((await bash($, c)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    for (const c of [`wc -c ${W}/pr-body.md`, `cd ${W} && for f in pr-body.md steps-to-test.md; do [ -f "$f" ] && echo "$f"; done`, `cd ${W} && git status pr-body.md`]) expect((await bash($, c)).deny).toBeUndefined()
    delete w.files[`${W}/pr-body.md`]
    expect((await readFile($, `${W}/pr-body.md`)).deny).toBeUndefined()
    expect((await bash($, `cat ${W}/pr-body.md`)).deny).toBeUndefined()
    put(w, `${W}/pr-body.md`)
    put(w, `${W}/.drafts.json`, '{"pr-body.md":')
    expect((await readFile($, `${W}/pr-body.md`)).deny).toBeUndefined()
  })

  t('a recorded draft no spelling hides: a substituted or globbed path, $_, a saved list, a copy or an index entry read back', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/A-1/notes.md`)
    put(w, `${TASKS}/B-2/notes.md`)
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const W = '.claude/tasks/A-1'
    const D = `${W}/pr-body.md`
    for (const c of ['cat $(ls -d .claude/tasks/A-*)/pr-body.md', `cat $(realpath ${W})/pr-body.md`, `cat \`echo ${W}\`/pr-body.md`, `cat .claude/tasks/$(basename ${W})/pr-body.md`,
      `cat "$(dirname ${W}/notes.md)/pr-body.md"`, 'cat ".claude/tasks/$(echo A-1)/pr-body.md"', `cat "$(dirname "$(realpath ${W}/notes.md)")/pr-body.md"`,
      `wc -c ${D} && cat $_`, `ls ${D}; cat "\${_}"`, `test -s ${D} && cat $_`, `ls -d ${W} && cat $_/pr-body.md`,
      `wc -c ${D} | tee l.txt; cut -d' ' -f1- l.txt | xargs cat`, `ls ${D} | sort > l.txt; xargs cat < l.txt`, `ls ${D} | sort -o l.txt`, `wc -c ${D} | awk '{system("cat " $2)}'`, `echo ${D} > l.txt; xargs cat < l.txt`, `realpath ${D} | xargs cat`,
      `cd ${W}; cp pr-body.md /repo; cd - >/dev/null; cat pr-body.md`, `cd ${W}; git add -f pr-body.md; git diff --cached`, 'cat .claude/tasks/{A-1/pr-body,B-2/notes}.md', 'cat .cl*/ta*/A*/pr*',
      `diff -r ${W} .claude/tasks/B-2`, `git grep --no-index x -- ${W}`, `git grep x ${W}`, 'cat $(grep -rl x .claude/tasks)', `cat "$(ls -t ${W}/*.md | head -1)"`,
      "rg x .claude/tasks -g '!*.md' -g 'pr-body.md'", 'rg x .claude/tasks -t all', "rg x .claude/tasks -t ts -g '*.md'", 'rg x .claude/tasks -T md -t md', "rg x .claude/tasks --iglob 'PR-*.MD'", `grep -rn x ${W} --exclude='*.md' --include=pr-body.md`, `grep -rn x ${W} --exclude=notes.md --include='*.txt'`])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal(D, PR)])
    for (const c of [`echo hi # ${D}`, `echo "see ${D}"`, `echo "draft: ${D}" >> notes.md`, `echo "$(git rev-parse --show-toplevel)/${D}"`, `realpath ${D}`, `stat ${D}`, `[ ${D} -nt ${W}/notes.md ] && echo newer`, `wc -c ${D} && echo $_`, `ls ${W}/notes.md; cat $_`,
      `ls -la ${D} 2>/dev/null; bash tests/run.sh`, `wc -c ${D} | tee /dev/null`, `ls ${D} | sed -e 's/a/b/' | awk '{print $1}'`, `cd ${W}; git add pr-body.md; git commit -m x`, `cd ${W}; git add pr-body.md; git diff --cached --stat`, `cd ${W} && cp pr-body.md /tmp/`,
      'cat .claude/tasks/{A-1/notes,B-2/notes}.md', 'cat .gi*', `diff -rq ${W} .claude/tasks/B-2`, `git grep -l x ${W}`, 'git grep x src', `cat $(ls ${W}/notes.md)`, `cat $(ls -d ${W})/notes.md`, 'cat .claude/tasks/B-2/pr-body.md',
      "rg x .claude/tasks -g 'pr-body.md' -g '!*.md'", 'rg x .claude/tasks -t ts', 'rg x .claude/tasks -T md', `rg x ${W} -g '!pr-body.md'`, `rg x ${W} -t md -T md`])
      expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  test('a text filter only prints unless an argument runs a text, writes a file or may hide such an option', async () => {
    for (const [stage, prints] of [
      ['sort -u -k2', true], ['sort -o f', false], ['sort --output=f', false], ['sort "$X"', true], ['sort $X-o', false], ['sort "$(ls)"', true], ['sort $__', false], ['sort {a,-o}', false], ['sort > f', false], ['sort 2>/dev/null', true],
      ['uniq -c', true], ['uniq a', true], ['uniq a b', false], ['uniq a /dev/null', true], ['uniq -- a b', false],
      ['sed -n 1,5p', true], ['sed s/w/x/', true], ["sed 's/ w / x /'", true], ["sed 's/a/b/w f'", false], ["sed 's/a/b/e'", false], ["sed 'w f'", false], ["sed '1e ls'", false], ["sed 'r f'", false], ['sed -i s/a/b/', false], ['sed -f x', false], ['sed "$X"', false], ["sed -e s/a/b/ -e 'w f'", false],
      ["awk '{print $1}'", true], ['awk "{print $1}"', false], ['awk "$1"', false], ["awk '{print > \"f\"}'", false], ["awk '{system(\"x\")}'", false], ["awk '$1 > 2'", true], ["awk '{if ($1 > 2) print}'", true], ['awk -f x.awk', false],
      ['grep -c x', true], ['head -5', true], ['tee f', false], ['tee /dev/null', true], ['LC_ALL=C sort', true], ['PATH=/tmp:$PATH sort', false], ['sudo sort', true], ['python3 x.py', false], ['', false],
    ] as [string, boolean][])
      expect([stage, onlyPrints(stage)]).toEqual([stage, prints])
  })

  // a test each: the time limit is per test
  const LONG = `ls .claude/tasks/A-1/pr-body.md ${'| cat '.repeat(8000)}`
  for (const [what, c, reads] of [['pipeline', LONG, false], ['pipeline into xargs', `${LONG}| xargs cat`, true], ['pipeline of one letter', 'a|'.repeat(25_000), false], ['run of heredocs', '<<A '.repeat(12_500) + '\n' + 'x\nA\n'.repeat(12_500), false]] as [string, string, boolean][])
    test(`a long ${what} is read to its end`, async () => {
      expect(shellReadsDraft(c, '/repo')).toBe(reads)
    })

  test('nested loops: a combination of values that spells, lists or searches a draft is found; none is no read', async () => {
    const W = '.claude/tasks/A-1'
    const read = (c: string, cwd = '/repo') => shellReadsDraft(c, cwd, p => p === `/repo/${W}/pr-body.md`, p => p === `/repo/${W}/pr-body.md`, { root: '/repo' })
    const nest = (body: string, a = 'notes A-1', b = 'x pr', c = 'plan body') => `for a in ${a}; do for b in ${b}; do for c in ${c}; do ${body}; done; done; done`
    for (const c of [nest('cat .claude/tasks/$a/$b-$c.md'), nest('cat ".claude/tasks/$a/"$b\\-${c}".md"'), nest('echo $a; node x.cjs .claude/tasks/$a/$b-$c.md > o.txt'), nest('cat $a/tasks/$b/$c', '.git .claude', 'B-2 A-1', 'notes.md pr-body.md'),
      nest('cat $a$b/tasks/$c/*.md', 'src .c', 'laude x', 'B-2 A-1'), nest('grep -rn "$b" .$a/tasks/$c', 'git claude', 'x y', 'B-2 A-1'), nest('$a -rn $b .claude/tasks/$c', 'echo grep', 'x y', 'B-2 A-1'),
      `cd ${W}; ${nest('cat $a$b$c', 'notes pr', 'x -', 'z body.md')}`, `cd ${W}; ${nest('grep -n "$a$b$c" *.md', '1 2', '3 4', '5 6')}`, `cd ${W}; ${nest("cat $a$b$c$'\\x70r-body.md'", '. x', '/ y', './ z')}`])
      expect([c, read(c)]).toEqual([c, true])
    for (const c of [nest('curl -s http://x/$a/$b/$c.md > out.txt'), nest('cat .claude/tasks/$a/$b-$c.md', 'notes B-2'), nest('cat docs/$a/$b-$c.md'), nest('wc -c < .claude/tasks/$a/$b-$c.md'), nest('[ -f .claude/tasks/$a/$b-$c.md ] && echo $a'),
      nest('grep -rn "$b" src/$a/$c'), nest('cat src/$a/$b/*.md; ls $c'), nest('cat .claude/tasks/$a/$b$c.md'), `cd ${W}; ${nest('grep -c "$a$b$c" *.md', '1 2', '3 4', '5 6')}`])
      expect([c, read(c)]).toEqual([c, false])
    const many = Array.from({ length: 7 }, (_, i) => `w${i}`).join(' ')
    const lines = 'curl -s http://x/$a/$b/$c > out.txt; '.repeat(200)
    expect(read(nest(lines + 'true', many, many, many))).toBe(false)
    expect(read(nest(`${lines}cat .claude/tasks/$a/$b-$c.md`, `${many} A-1`, `${many} pr`, `${many} body`))).toBe(true)
  })

  test('a loop over more names than are tried one by one is a read when one of them is the draft', async () => {
    const W = '.claude/tasks/A-1'
    const there = (p: string) => p === `/repo/${W}/pr-body.md`
    const names = Array.from({ length: 41 }, (_, i) => `n${i}.md`).join(' ')
    const read = (list: string) => shellReadsDraft(`cd ${W}; for f in ${list}; do cat "$f"; done`, '/repo', there, there)
    expect(read(`${names} pr-body.md`)).toBe(true)
    expect(read(names)).toBe(false)
  })

  t('a draft with no record stays free beside a recorded one when a command word, a revision or an `@` is glued to its path; the refusal names the draft read', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const forms = (id: string) => [`gh pr create --title t --body "$(cat .claude/tasks/${id}/pr-body.md)"`, `bash -c 'cat .claude/tasks/${id}/pr-body.md'`, `N="$(wc -c < .claude/tasks/${id}/pr-body.md)"`, `git show HEAD:.claude/tasks/${id}/pr-body.md`,
      `curl -d @.claude/tasks/${id}/pr-body.md https://x`, `bash -c 'ls *.txt; cat .claude/tasks/${id}/pr-body.md'`, `grep -nf.claude/tasks/${id}/pr-body.md notes.md`]
    for (const c of forms('B-2')) expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
    // where the workspace is not legible, that of every one is meant
    for (const c of [...forms('A-1'), 'cat {.claude/tasks/A-1,.claude/tasks/B-2}/pr-body.md', 'cat {/repo/.claude/tasks/B-2,/repo/.claude/tasks/A-1}/pr-body.md', 'git show HEAD:$W/pr-body.md', 'cat $X.claude/tasks/A-1/pr-body.md'])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    recorded(w, `${TASKS}/B-2`, { 'pr-body.md': STT })
    for (const c of forms('B-2')) expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/B-2/pr-body.md', STT)])
  })

  t('a list of workspaces the id does not spell out is every one; an id that is spelled out stays its own', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    for (const c of ['cat {.claude/tasks/{A-1,Z-9},src}/pr-body.md', 'cat {src,.claude/tasks/{B-2,A-1}}/pr-body.md', 'cat {.claude/tasks/A-{1,2},src}/pr-body.md', 'git show HEAD:.claude/tasks/{A-{1,2},B-2}/pr-body.md',
      'cat {src,{x,.claude/tasks/{B-2,A-1}}}/pr-body.md', 'cat .claude/tasks/{A-{1,2},B-2}/pr-body.md', 'cat .claude/tasks/{A-1/pr-body.md,x}', "bash -c 'cat .claude/tasks/A-{1..3}/pr-body.md'", "bash -c 'cat .claude/tasks/A-[[:digit:]]/pr-body.md'"])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    for (const c of ['gh pr create --body "$(cat .claude/tasks/B-2/pr-body.md)"', "bash -c 'cat .claude/tasks/B-2/pr-body.md'", 'N="$(wc -c < .claude/tasks/B-2/pr-body.md)"', 'git show HEAD:.claude/tasks/B-2/pr-body.md',
      'curl -d @.claude/tasks/B-2/pr-body.md https://example.invalid', 'cat .claude/tasks/{B-2,C-3}/pr-body.md', 'cat .claude/tasks/{B,C}-{2,3}/pr-body.md', "bash -c 'cat .claude/tasks/{B-2,C-3}/pr-body.md'"])
      expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  t('a list of workspaces that holds a variable, a substitution or a set the guard cannot read is every one', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    for (const c of ['ID=$(git branch --show-current); cat .claude/tasks/{$ID,B-2}/pr-body.md', 'diff .claude/tasks/{$A,$B}/pr-body.md', 'for id in $(ls .claude/tasks); do cat .claude/tasks/{$id,x}/pr-body.md; done', 'cat .claude/tasks/{$(echo A-1),B-2}/pr-body.md',
      'cat .claude/tasks/{`echo A-1`,B-2}/pr-body.md', 'cat .claude/tasks/A-{$K,2}/pr-body.md', 'git show HEAD:.claude/tasks/{$ID,B-2}/pr-body.md', "bash -c 'cat .claude/tasks/{$ID,B-2}/pr-body.md'", 'X="$(cat .claude/tasks/{$ID,B-2}/pr-body.md)"',
      "bash -c 'cat .claude/tasks/{A-[[:digit:]],Z}/pr-body.md'", 'cat .claude/tasks/[a-c]-1/pr-body.md',
      // a bare variable at the end of the list
      'A=.claude/tasks/A-1; B=.claude/tasks/B-2; cat {$A,$B}/pr-body.md', 'W=.claude/tasks/B-2; cat {.claude/tasks/A-1,$W}/pr-body.md', 'ID=B-2; cat {.claude/tasks/A-1,.claude/tasks/$ID}/pr-body.md', 'for v in src x; do cat {.claude/tasks/A-1,$v}/pr-body.md; done',
      'W=.claude/tasks/B-2; git show HEAD:{.claude/tasks/A-1,$W}/pr-body.md', "W=.claude/tasks/B-2; bash -c 'cat {.claude/tasks/A-1,$W}/pr-body.md'", 'ID=A-1; cat .claude/tasks/{B-2,$ID}/pr-body.md',
      'W=.claude/tasks; F=pr-body; ID=B-2; cat $W/{x,{${ID%x},A-1}/{notes,$F}.md}'])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    for (const c of ['ID=B-2; cat .claude/tasks/{$ID,C-3}/pr-body.md', 'ID=B-2; cat .claude/tasks/{C-3,$ID}/pr-body.md', "ID=B-2; bash -c 'cat .claude/tasks/{C-3,$ID}/pr-body.md'", 'for id in B-2 C-3; do cat .claude/tasks/{$id,x}/pr-body.md; done', 'git show HEAD:.claude/tasks/{B-2,C-[1-3],D*}/pr-body.md'])
      expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  /** The programs and wrappers that read the draft of the work id `id` spells. */
  const reading = (id: string) => [`cat .claude/tasks/${id}/pr-body.md`, `gh pr create --title t --body "$(cat .claude/tasks/${id}/pr-body.md)"`, `git show HEAD:.claude/tasks/${id}/pr-body.md`]

  t('a work id made with a case or default operator is every one; the plain variable stays its own', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/fix-login`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const forms = (first: string, id: string) => [...reading(id).map(c => `ID=${first}; ${c}`), ...reading(id).map(c => `for ID in OTHER ${first}; do ${c}; done`)]
    for (const c of [...forms('FIX-LOGIN', '${ID,,}'), ...forms('Fix-login', '${ID,}'), ...forms('fix-login', '${ID-x,y}')])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/fix-login/pr-body.md', PR)])
    for (const c of [...forms('B-2', '$ID'), ...forms('B-2', '${ID}'), ...forms('B-2', '{$ID,C-3}')]) expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  t('a work id with a reversed range is every one; a digit set the shells read alike stays its own', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    for (const c of ['A-[2-11]', '{A-1,B-[3-1]}', 'B-[3-1]'].flatMap(id => [...reading(id), `for f in x y; do ${reading(id)[2]}; done`]))
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    for (const c of ['B-2', 'B-[0-9]', '{B-2,C-[1-3]}'].flatMap(id => [...reading(id), `for f in x y; do ${reading(id)[2]}; done`])) expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  t('an operator outside the work id leaves a count and a clipboard copy allowed and hides no read', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    await start($)
    const P = 'P=.claude/tasks/A-1; '
    for (const c of ['wc -c < "${P:?}/pr-body.md"', 'wc -c "${P:?}/pr-body.md"', 'pbcopy < "${P:?}/pr-body.md"']) expect([c, (await bash($, P + c)).deny]).toEqual([c, undefined])
    for (const c of [`${P}cat "\${P:?}/pr-body.md"`, 'F=pr-body.md; cat .claude/tasks/A-1/${F,,}', 'W=.claude/tasks; cat ${W,,}/A-1/pr-body.md'])
      expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
  })

  t('a loop whose searching program is quoted inside or put together from its variables reads what it searches', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const forms = (id: string) => [`for t in x r; do \${t}g y .claude/tasks/${id}; done`, `for a in x gr; do \${a}ep -rn x .claude/tasks/${id}; done`, `for a in xx gr; do for b in yy ep; do $a$b -rn x .claude/tasks/${id}; done; done`,
      `for a in C-3 ${id}; do g'r'ep -rn x .claude/tasks/$a; done`, `for a in C-3 ${id}; do gr\\ep -rn x .claude/tasks/$a; done`, `G=gr; for a in C-3 ${id}; do \${G}ep -rn x .claude/tasks/$a; done`, `for a in x di; do $a'f'f -r src .claude/tasks/${id}; done`]
    for (const c of forms('A-1')) expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    for (const c of forms('B-2')) expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  t('a loop whose program or file name is spelled with a locale quote reads what it names', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/A-1`, { 'pr-body.md': PR })
    put(w, `${TASKS}/B-2/pr-body.md`)
    await start($)
    const forms = (id: string) => [`for a in C-3 ${id}; do gr$"ep" -rn x .claude/tasks/$a; done`, `for a in C-3 ${id}; do cat .claude/tasks/$a/p$"r-body.md"; done`]
    for (const c of forms('A-1')) expect([c, (await bash($, c)).deny]).toEqual([c, draftRefusal('.claude/tasks/A-1/pr-body.md', PR)])
    for (const c of forms('B-2')) expect([c, (await bash($, c)).deny]).toEqual([c, undefined])
  })

  t('a copy of an unrecorded draft leaves the clipboard free to paste; one of a recorded draft does not', async ($, on) => {
    const { w } = setup(on)
    recorded(w, `${TASKS}/ABC-1`, { 'pr-body.md': PR })
    await start($)
    expect((await bash($, `pbcopy < ${TASKS}/ABC-1/jira-comment.md; pbpaste`)).deny).toBeUndefined()
    expect((await bash($, 'pbpaste')).deny).toBeUndefined()
    expect(await edits($)).toBe(null)
    expect((await bash($, `cd ${TASKS}/ABC-1 && pbcopy < pr-body.md`)).deny).toBeUndefined()
    expect((await edits($)).copied).toBe(true)
    expect((await bash($, 'pbpaste')).deny).toBeDefined()
  })
})

describe('draft record', () => {
  const W = `${TASKS}/ABC-1`
  /** What SubagentStart left for agent `id`. */
  const agent = (w: any, id: string, type: string, dir = `${HOME}/.claude/domaine/log/s1`) => put(w, `${dir}/agents/${id}.json`, JSON.stringify(type))
  /** A shell that writes the files `made` names. */
  const shell = (w: any, made: string[], r: Record<string, unknown> = { result: 'ok' }) => (w.bash = () => {
    for (const f of made) w.files[f] = { text: 'new', mtimeMs: NOW + 5 }
    return r
  })

  test('the record file and the globs', async () => {
    expect(parseRecord(JSON.stringify(ALL))).toEqual(ALL)
    for (const bad of ['', 'x', 'null', '3', '[1]', '{"notes.md":"a","pr-body.md":3,"jira-comment.md":""}']) expect(parseRecord(bad)).toEqual({})
    const names = (g: string) => draftGlobs(g).map(d => `${d.not ? '!' : ''}${d.dir ?? ''}:${['pr-body.md', 'notes.md'].filter(n => d.name.test(n)).join('+')}`)
    expect(names('*.md')).toEqual([':pr-body.md+notes.md'])
    expect(names('{*/pr-body.md,INDEX.md} !A-1/notes.md')).toEqual(['*:pr-body.md', ':', '!A-1:notes.md'])
    expect(names('notes.md,{a,{b,pr-body}}.md')).toEqual([':notes.md', ':', ':', ':', ':pr-body.md'])
    expect(names('[!n]*.md')).toEqual([':pr-body.md'])
    expect(names('')).toEqual([])
    expect(names(`${'{a,b}'.repeat(12)} !${'{a,b}'.repeat(12)}`)).toEqual([':pr-body.md+notes.md'])
  })

  t("a drafter's Write or Edit is recorded with its type; two that end together keep both entries", async ($, on) => {
    const { w } = setup(on)
    agent(w, 'a1', PR)
    agent(w, 'a2', STT, '/tmp/domaine-log/s1')
    await start($)
    await Promise.all([write($, `${W}/pr-body.md`, { agentId: 'a1' }), write($, `${W}/steps-to-test.md`, { agentId: 'a2' })])
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR, 'steps-to-test.md': STT })
    await write($, '.claude/tasks/ABC-1/jira-comment.md', { agentId: 'a1' })
    expect(recordOf(w)).toEqual(ALL)
    expect((await readFile($, `${W}/pr-body.md`)).deny).toBe(draftRefusal('.claude/tasks/ABC-1/pr-body.md', PR))
    put(w, `${TASKS}/B-2/pr-body.md`)
    await edit($, `${TASKS}/B-2/pr-body.md`, { agentId: 'a1' })
    expect(recordOf(w, `${TASKS}/B-2`)).toEqual({ 'pr-body.md': PR })
    await write($, `${W}/notes.md`, { agentId: 'a1' })
    await write($, `${W}/tmp/pr-body.md`, { agentId: 'a1' })
    expect(recordOf(w)).toEqual(ALL)
    expect(recordOf(w, `${W}/tmp`)).toBe(null)
  })

  t('the type comes from the agent list when no file names it; an unknown type changes nothing', async ($, on) => {
    on('agent.list', async () => ({ value: [{ id: 'a9', description: 'd', type: STT, status: 'running' }] as any }))
    const { w } = setup(on)
    recorded(w, W, { 'pr-body.md': PR })
    await start($)
    await write($, `${W}/steps-to-test.md`, { agentId: 'a9' })
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR, 'steps-to-test.md': STT })
    await write($, `${W}/pr-body.md`, { agentId: 'nobody' })
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR, 'steps-to-test.md': STT })
  })

  t('without a log dir the type is read from the spare one alone', async ($, on) => {
    const { w, calls } = setup(on, 'claude-opus-5-5', { HOME: '' })
    agent(w, 'a2', STT, '/tmp/domaine-log/s1')
    await start($)
    await write($, `${W}/steps-to-test.md`, { agentId: 'a2' })
    expect(recordOf(w)).toEqual({ 'steps-to-test.md': STT })
    expect(calls.reads.filter(p => p.includes('/agents/'))).toEqual(['/tmp/domaine-log/s1/agents/a2.json'])
  })

  t('a denied or failed Write is not recorded', async ($, on) => {
    on('tool.call', { tool: 'Write', file_path: `${W}/pr-body.md` } as any, async () => ({ deny: 'no' }) as any)
    on('tool.call', { tool: 'Write', file_path: `${W}/jira-comment.md` } as any, async () => ({ result: 'disk full', isError: true }) as any)
    const { w } = setup(on)
    agent(w, 'a1', PR)
    await start($)
    await write($, `${W}/pr-body.md`, { agentId: 'a1' })
    await write($, `${W}/jira-comment.md`, { agentId: 'a1' })
    expect(recordOf(w)).toBe(null)
  })

  t("a whole-file Write by the main loop or another agent clears the entry; its Edit leaves it, and no record is made for it", async ($, on) => {
    const { w } = setup(on)
    recorded(w)
    agent(w, 'g1', 'general-purpose')
    await start($)
    await edit($, `${W}/pr-body.md`)
    await edit($, `${W}/pr-body.md`, { agentId: 'g1' })
    expect(recordOf(w)).toEqual(ALL)
    await write($, `${W}/pr-body.md`)
    expect(recordOf(w)).toEqual({ 'steps-to-test.md': STT, 'jira-comment.md': PR })
    expect((await readFile($, `${W}/pr-body.md`)).deny).toBeUndefined()
    await write($, `${W}/steps-to-test.md`, { agentId: 'g1' })
    expect(recordOf(w)).toEqual({ 'jira-comment.md': PR })
    await write($, `${TASKS}/B-2/pr-body.md`)
    expect(recordOf(w, `${TASKS}/B-2`)).toBe(null)
  })

  t("a drafter's shell command records the drafts whose mtime it changed, also when it fails; a draft it only reads is not", async ($, on) => {
    const { w } = setup(on)
    agent(w, 'a1', PR)
    agent(w, 'a2', STT)
    agent(w, 'g1', 'general-purpose')
    put(w, `${W}/pr-body.md`)
    await start($)
    await bash($, `cat ${W}/pr-body.md`, { agentId: 'a2' })
    expect(recordOf(w)).toBe(null)
    shell(w, [`${W}/steps-to-test.md`])
    await bash($, `cat ${W}/pr-body.md; cat > ${W}/steps-to-test.md <<'EOF'\nx\nEOF`, { agentId: 'g1' })
    expect(recordOf(w)).toBe(null)
    delete w.files[`${W}/steps-to-test.md`]
    await bash($, `cat ${W}/pr-body.md; cat > ${W}/steps-to-test.md <<'EOF'\nx\nEOF`, { agentId: 'a2' })
    expect(recordOf(w)).toEqual({ 'steps-to-test.md': STT })
    shell(w, [`${W}/jira-comment.md`], { result: 'exit 1', isError: true })
    await bash($, 'W=.claude/tasks; K=ABC-1; cat x > "$W/$K/jira-comment.md"; false', { agentId: 'a1' })
    expect(recordOf(w)).toEqual({ 'steps-to-test.md': STT, 'jira-comment.md': PR })
    shell(w, ['/other/.claude/tasks/Z/pr-body.md'])
    await bash($, "python3 fix.py '/other/.claude/tasks/Z/pr-body.md'", { agentId: 'a1' })
    expect(recordOf(w, '/other/.claude/tasks/Z')).toEqual({ 'pr-body.md': PR })
    w.root = W
    shell(w, [`${W}/pr-body.md`])
    await bash($, 'python3 /tmp/fix.py', { agentId: 'a1' })
    expect(recordOf(w)).toEqual(ALL)
  })

  t("a shell command is credited with the drafts it names, in a workspace a glob, a loop or a joined id reaches too, not with another's write", async ($, on) => {
    const { w } = setup(on)
    agent(w, 'a1', PR)
    agent(w, 'a2', STT)
    put(w, `${W}/notes.md`)
    put(w, `${TASKS}/B-2/notes.md`)
    await start($)
    shell(w, [`${W}/steps-to-test.md`, `${W}/pr-body.md`])
    await bash($, `node drafter-check.cjs file stt ${W}/steps-to-test.md`, { agentId: 'a2' })
    expect(recordOf(w)).toEqual({ 'steps-to-test.md': STT })
    const D = `${W}/pr-body.md`
    for (const c of [`cd ${TASKS}/ABC-*; echo x > pr-body.md`, 'for d in .claude/tasks/A*; do echo x > $d/pr-body.md; done', 'K=ABC; echo x > .claude/tasks/$K-1/pr-body.md', 'cd "$W"; echo x > pr-body.md', 'cd "$W"; for n in pr-body; do echo x > $n.md; done; : pr-body.md']) {
      delete w.files[`${W}/.drafts.json`]
      delete w.files[D]
      shell(w, [D])
      await bash($, c, { agentId: 'a1' })
      expect([c, recordOf(w), recordOf(w, `${TASKS}/B-2`)]).toEqual([c, { 'pr-body.md': PR }, null])
    }
    delete w.files[`${W}/.drafts.json`]
    w.bash = (async () => {
      await write($, D)
      return { result: 'ok' }
    }) as any
    await bash($, `node drafter-check.cjs file pr ${D}`, { agentId: 'a1' })
    expect(recordOf(w)).toBe(null)
  })

  t('a record that does not parse is no record; the next drafter write rebuilds it', async ($, on) => {
    const { w } = setup(on)
    agent(w, 'a1', PR)
    recorded(w)
    put(w, `${W}/.drafts.json`, 'not json')
    await start($)
    expect((await bash($, `cat ${W}/pr-body.md`)).deny).toBeUndefined()
    await write($, `${W}/pr-body.md`)
    expect(w.files[`${W}/.drafts.json`]!.text).toBe('not json')
    await write($, `${W}/pr-body.md`, { agentId: 'a1' })
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR })
  })

  t('BASE_GUARD=0 still records', async ($, on) => {
    const { w } = setup(on, 'claude-opus-5-5', { BASE_GUARD: '0' })
    agent(w, 'a1', PR)
    await start($)
    await write($, `${W}/pr-body.md`, { agentId: 'a1' })
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR })
    expect((await readFile($, `${W}/pr-body.md`)).deny).toBeUndefined()
  })

  t('a record that cannot be written fails no tool call, and the next one is written', async ($, on) => {
    const { w } = setup(on)
    agent(w, 'a1', PR)
    w.writeDenied = [W]
    await start($)
    for (const r of [await write($, `${W}/pr-body.md`, { agentId: 'a1' }), await edit($, `${W}/pr-body.md`, { agentId: 'a1' })]) {
      expect(r.deny).toBeUndefined()
      expect(r.isError).toBeFalsy()
      expect(r.result).toBe('ok')
    }
    shell(w, [`${W}/pr-body.md`])
    expect((await bash($, `cat x > ${W}/pr-body.md`, { agentId: 'a1' })).result).toBe('ok')
    w.writeDenied = []
    await write($, `${W}/pr-body.md`, { agentId: 'a1' })
    expect(recordOf(w)).toEqual({ 'pr-body.md': PR })
  })
})
