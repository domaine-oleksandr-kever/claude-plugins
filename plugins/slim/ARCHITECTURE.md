# slim — architecture

What runs where, what it writes, and why each piece sits where it does. The README says what slim
does for the person using it; this file is for whoever changes it. Sizes and names are the ones in
the code on the date at the bottom; the code wins when they drift.

## 1. The three layers

```
┌─────────────────────────────────────────────────────────────────────────────────────────────┐
│  CLAUDE CODE ENGINE  (the host: runs tools, draws the UI, holds $.state, loads mods)         │
└───────────────┬──────────────────────────────────────────────────────────┬──────────────────┘
                │ events: tool.call, tool.check, tool.run, tool.describe,  │ ui.render ToolResult /
                │ prompt.attachment, prompt.submit, session.start, ui.render│ ToolGroup; $.state
                ▼                                                          ▼
┌─────────────────────────────────────────────────────────────────────────────────────────────┐
│  LAYER 3 · MODULE   plugins/slim/hooks/mods/*.ts(x)   — Claude Code function hooks           │
│                                                                                              │
│  register.ts ──┬── intake.ts     every tool result: gate → spawn core → replace result,       │
│                │                 write slim.events + slim.rows, toast (MCP, main loop only);  │
│                │                 an @-mentioned data file the same way, `attachments` option  │
│                ├── guard.ts      unwindowed Read of a big spill → deny + pointer; access lines │
│                ├── prompt.ts     typed / bridge prompt → --prompt → data spans rewritten in    │
│                │                 place; toast + event                                         │
│                ├── lookup.ts     mcp__slim__lookup: WebFetch (+distill over 1 KB) |           │
│                │                 Read+distill | Bash+distill → one haiku question when        │
│                │                 distilled → ≤ 1 KB answer; event + report line               │
│                ├── view.ts       mcp__slim__view: Read check | Bash → --view → compact text;  │
│                │                 out: Write check, the core writes it; event + report line    │
│                ├── bash-check.ts whether lookup and view may run a command; refusal texts;  │
│                │                 a tool.check hook on slim's own Bash calls                 │
│                ├── describe.ts   keeps lookup's schema in the prompt (view stays deferred)    │
│                ├── info.ts       slim.info snapshot at session.start (version, channels);      │
│                │                 the start line `slim <version>` into slim.events             │
│                ├── eventlog.ts   slim's own state.set hook on slim.events → slim.jsonl on disk │
│                └── render.tsx    dim line under a compressed tool row; ToolGroup fold suffix   │
│  channels.ts (pure: tool → channel, gate, pre-decisions)   node-hook.ts (pure: argv/parse)    │
│  events.ts (pure: event texts, pct, sizes)                 types/index.d.ts ($.state contract)│
└───────────────────────────────┬──────────────────────────────────────────────────────────────┘
                                │ $.process.run('node slim.cjs', stdin = one JSON envelope)
                                ▼
┌─────────────────────────────────────────────────────────────────────────────────────────────┐
│  LAYER 2 · DELIVERY   plugins/slim/scripts/slim.cjs + scripts/delivery/*.cjs                 │
│  the only code that knows Claude Code's tool shapes, files and switches                      │
│                                                                                              │
│  slim.cjs        dispatcher: hook mode, --distill, --view, --prompt, --prompt-drop,          │
│                  --access, --record, --error, --report                                       │
│  view.cjs        the view tool's core: jq narrowing → engine | media; out target, cache mark │
│  prompt.cjs      the prompt channel: spans → engines → in-place text; durable spills under   │
│                  <project root>/.claude/slim/prompt/ (main checkout's for a worktree)        │
│  channels.cjs    per-channel table: gate, admitted engines, take text out / put text back    │
│  emit.cjs        stats line, <<full=…>> handle, <<slim stub>>, Read note, lookup hint,       │
│                  and the already-slim detector (slim's own marks)                            │
│  spill.cjs       spill files (slim-mcp-*, slim-crush-*, slim-jsx-ids-*), TTL sweep,        │
│                  which existing files a handle or a host notice may name                     │
│  env.cjs         SLIM_* switches, from the process env only                                  │
│  report.cjs      one metadata line per invocation → slim-debug.log; --report         │
│  media.cjs       the host placeholder + the engines' media backend; outputs beside the input │
│                  at the allowed path; a denied image copy: spill root                        │
└───────────────────────────────┬──────────────────────────────────────────────────────────────┘
                                │ compress({ data, hint }, options) / sniff(input)   (plain require)
                                ▼
┌─────────────────────────────────────────────────────────────────────────────────────────────┐
│  LAYER 1 · ENGINES   plugins/slim/scripts/engines/*.cjs   — pure library, CONTRACT.md v1     │
│  no env, no fs, no stdin, no child_process, no os, no timers; only crypto, zlib + siblings   │
│  (except media-backend.cjs); also the npm package slim-engines, CONTRACT.md §9               │
│                                                                                              │
│  registry.cjs (the one engine table: id · module · spill ext · fit · stub · mcp)             │
│  index.cjs → sniff.cjs ─┬─ json.cjs   (envelope unwrap · noise · ADF→md · smart crush · trim)│
│                         ├─ log.cjs    (dedupe · levels · stack traces kept · ×N survivors)   │
│                         ├─ html.cjs   (title/meta · visible text as md · links · script src) │
│                         ├─ figma.cjs  (design-context JSX compactor, id map as a part)       │
│                         ├─ figma-nodes.cjs (REST nodes response → markdown build tree, folds)│
│                         ├─ adf.cjs    (Atlassian document → markdown)                        │
│                         ├─ a11y.cjs   (browser snapshot · wrappers flat · sibling runs fold) │
│                         ├─ lint.cjs   (linter output grouped by rule · first locations kept) │
│                         ├─ listing.cjs (find / ls -R / tree → directory outline, histograms) │
│                         ├─ csv.cjs    (table → column profile · seeded samples · rows as md) │
│                         ├─ text-window.cjs (head + tail window, hidden-lines count)          │
│                         └─ xml.cjs    (element tree, record lists ×N + samples · SVG elided) │
│  media.cjs  (beside compress(): kindOf · plan resize / frames from probe facts · figure)     │
│  media-backend.cjs  (fs + child_process; only delivery requires it: runs a media plan with   │
│              ffprobe + ffmpeg, else sips, else ImageMagick, else the JS codecs in codec/)    │
│  jq.cjs     (beside compress(): narrow a JSON document by a small jq subset, or refuse)      │
│  spans.cjs  (beside compress(): the JSON / JSONL / log / HTML spans inside a mixed text)    │
│  returns { v, engine, decision, text, stats, spill?, parts?, window?, meta?, warnings }      │
│  never writes: spill payloads come BACK to the caller, who decides where they go             │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

**Why three layers.** The engines are the asset that outlives this plugin: a proxy for another
harness, a microservice, a CLI reuse them unchanged, so they know nothing about tools, files or
switches (`tests/layout-assertions.sh` greps them for `process.env`, `fs`, `stdin`,
`child_process`, `os`). `media-backend.cjs` is the exception: it runs `ffmpeg` for this plugin and for
callers of the npm package, and no other engine file requires it. Delivery is where Claude Code's rules live: a hook's result must keep the
built-in tool's output shape, the host's overflow files must be resolved safely, and the switches,
spill files and report log need a filesystem and a process. The module is as thin as
the engine API allows: it hooks events, measures bytes, spawns, and draws. Moving logic up into the
module would make it untestable outside `claude plugin test`; moving it down into the engines would
make them host-specific.

## 2. One tool result, start to finish

```mermaid
flowchart TD
  A[model calls a tool] --> B[host runs it]
  B --> C{intake.ts<br/>channel of this tool?}
  C -- none / another plugin's call / SLIM_&lt;CH&gt;=0 --> Z0[untouched]
  C -- mcp · bash · read · webfetch · websearch · grep · agent --> D{pre-decision<br/>pure, no spawn}
  D -- error-shape · already-slim · size-gate<br/>windowed-read · spill-read · read-guard · not-text --> Z1[untouched<br/>line only at SLIM_DEBUG=2]
  D -- candidate --> E[node slim.cjs<br/>stdin: one envelope]
  E --> F[channels.cjs<br/>take the text out of the record]
  F --> G{host overflow notice?}
  G -- yes --> H[spill.cjs<br/>resolve to this session's tool-results file<br/>realpath · owner · ≤ 32 MiB]
  G -- no --> I
  H -- refused --> Z2[passthrough expand-refused]
  H -- ok --> I[engines.sniff<br/>content, never the tool name<br/>every channel, MCP per text block]
  I --> J{channels.cjs admit<br/>html only after a fetch cmd,<br/>log only for log-looking cmd/file,<br/>lint for a linter cmd or a Read .log,<br/>listing only after a listing cmd on Bash,<br/>MCP: plain, guarded and HTML text not compressed,<br/>a11y snapshots MCP only,<br/>csv on Bash unless a source file read · Read .csv/.tsv · WebFetch · @-file · MCP,<br/>xml after a fetch cmd · Read .xml · WebFetch · MCP}
  J --> K[engines.compress<br/>maxMs 5000 · targetBytes for engines flagged fit]
  K -- passthrough · refused --> L{stubbable?<br/>MCP over 32 KB}
  L -- yes --> M[emit stub + spill original]
  L -- no --> Z3[passthrough with reason]
  K -- compressed --> N[spill.cjs writes original + parts<br/>emit.cjs appends stats line + handle<br/>channels.cjs puts text back in the record]
  N --> O{bytes_out ≥ bytes_in?}
  O -- yes --> Z4[passthrough marker-overhead]
  O -- no --> O2{saves under 10%<br/>of a result seen whole,<br/>MCP text at most 32 KB?}
  O2 -- yes --> Z5[passthrough thin-gain]
  O2 -- no --> P[stdout: decision · result · figure · record]
  M --> P
  P --> Q[intake.ts replaces the tool result]
  Q --> R1[model reads the compressed result]
  Q --> R2[$.state slim.events + slim.rows]
  Q --> R3[report.cjs → slim-debug.log]
  Q --> R4[render.tsx: ToolResult line · ToolGroup suffix · toast]
```

The module **lets the tool run first and never races `next`**: a hook that returns while `next` is
pending aborts the tool beneath it. Everything before the spawn is a pure byte or shape check, so
a result under its gate costs nothing. Anything the module cannot read back (failed spawn,
non-zero exit, bad JSON) leaves the original result untouched and writes an error line.

### Gates (bytes of the text slim would read)

| channel | gate | window if plain text | egress cap (output still over it → stub) |
|---|---|---|---|
| mcp | 4,096 | — | stub threshold 32,768 |
| bash | 4,096; 8,192 linter output from a linter command, a listing from a listing command; 16,384 a log from a log command | a host-persisted output always (4,096 budget; a diff, or plain text from a command made only of `sed -n` line ranges and `cat`, `head` or `tail` of source files, `RANGE_CMD`: host inline limit − 2,048 − stderr), else over SLIM_PLAIN_BYTES; such a diff or file read the host shows inline: never up to 32,768 B, then over SLIM_PLAIN_BYTES with that same room | host inline limit − 2,048, at most 32,768; an answer at or past the host limit (chars, stdout + stderr) → stub, or pass through |
| read | 32,768 | — | 65,536 |
| read / bash / webfetch / mcp, xml engine | as the channel; Bash only after a fetch cmd, Read only `.xml` (never `.svg`) | — | as the channel |
| webfetch | 16,384 | 12,288 | 32,768 |
| websearch | SLIM_PLAIN_BYTES | 12,288 | 32,768 |
| grep (content mode) | 16,384 | 8,192 | 16,384 |
| agent | SLIM_PLAIN_BYTES | 12,288 | 32,768 |
| attachment (@-mentioned file) | 32,768 (the framed text); json, jsonl, log and csv only; hook registered only with the `attachments` option | — | 65,536 |
| prompt | 10,240 the prompt, 8,192 a span | — | JSON inline under 8,192, log / HTML under 100 KB, else head + handle |

A browser snapshot (a11y) is compressed on MCP only, from the same 4,096 gate, fitted to the stub
threshold first; Bash and WebFetch window it as plain text, Read never admits it.

The module's `GATES` literal and `delivery/channels.cjs` hold the same numbers; a fixture test pins
them equal, so the pure pre-decision in the module and the core never disagree.

### Why the guard rails

- **Read is narrowed** to whole-file reads of `.log/.jsonl/.ndjson/.csv/.tsv` over 32 KB and of `.json` the
  host itself truncated by its token cap, and never to source JSON (`config/`, `templates/`,
  `locales/`, `package.json`, …). After a Read the model often Edits; Edit matches an exact
  `old_string`, and a Write would store the compressed view. A compressed Read also carries a note
  saying its line numbers are not file lines.
- **Plain text is only windowed**, never rewritten, and only above `SLIM_PLAIN_BYTES`: test output,
  diffs and code reach the model intact or as head + tail with a hidden-lines count.
- **html runs only after a fetching command** (`curl`, `wget`, `xh`, …) and **log only when the
  command or file looks like a log**: `cat src/page.html` is source, not a page. **lint** runs on
  Bash only for a linter command (`eslint`, `tsc`, `shopify theme check`, `npm run lint`, …), on
  MCP by content, and on Read only for a `.log/.jsonl/.ndjson` file (where the log engine would
  otherwise have run): a `grep -rn error: logs/` hit list stays plain text. **listing runs only
  after a listing command on Bash** (`find`, `fd`, `ls`, `tree`, `git ls-files`, `rg --files`) that
  writes the output, never on Read or MCP, and not after an earlier command that starts with `echo`,
  `printf`, `cat`, `grep`, `wc`, `head` or `tail` outside a `$(…)` capture: `cat paths.txt`,
  `ls data && cat data/prices.csv` and `echo x; find .` stay plain text. **csv** runs on Bash for any
  command but one made only of reads of source files (`SOURCE_CMD`): code rows with the same number of
  commas look like a table.
- **MCP text is sniffed too, guards included**: a text block that sniffs as plain text, a diff, test
  output, a template or HTML passes through (stubbed when too large); every other shape goes the json
  route, which unwraps fences, JSONL, block envelopes, Figma JSX and logs. So theme-check output that
  quotes Liquid is never log-compressed, whichever tool returned it. A browser accessibility snapshot
  runs the a11y engine (registry `mcp: true`; `SLIM_A11Y=0` sends it the json route).
- **Binary** (PNG, PDF, zip magic bytes) is refused before any engine runs.
- **An MCP image block over 150 KB of base64** (a browser screenshot) is the one binary slim rewrites:
  the core decodes it, saves it to the spill root as `slim-mcp-<sha16>.<png|jpg|gif|webp>`, runs the
  view tool's media backend (`engines/media-backend.cjs`, plan capped at 112.5 KB so the base64 fits
  150 KB) and puts the JPEG back in the block's own shape (`source.data` / `data`), followed by one text block:
  the figure, the size shown, the factor back to the size the tool returned, and the saved file.
  Engine `media`; no backend or no gain → passthrough `image-<reason>`. A whale text block beside
  it still goes to the per-block stub first; binary blocks stay whole there.
- **A spill or host file read back by the model** (a spill name of §3, a `slim-prompt-*` file in the
  prompt dir, a tool-results file) passes through uncompressed: that Read is how a `<<full=…>>`
  handle is followed. Only its unwindowed form over 32 KB is turned around, by the guard (§4).

## 3. Where the output goes (five destinations)

```
                                 ┌──────────────────────────────────────────────┐
                                 │ 1 · the tool result the MODEL reads          │
                                 │   compressed body                            │
                                 │   slim hint: … mcp__slim__lookup({url,…})    │  (html after a fetch)
                                 │   slim: compressed 318,186 B → 4,392 B (−98.6%)
                                 │   <<full=…/tool-results/bhnpr2bjz.txt original_result>>
                                 └──────────────────────────────────────────────┘
   decision ─────┬──────────────▶ 2 · $.state (session memory, any plugin reads)
   from slim.cjs │                   slim.events  journal, cap 200, kinds start | slim | lookup | view;
                 │                                each line also to <log dir>/<session-id>/slim.jsonl
                 │                   slim.rows    one row per tool_use_id (engine, in, out)
                 │                   slim.info    { v, version, channels } at session.start
                 │                   slim.seen    one member per @-mentioned content compressed:
                 │                                its re-ask writes no Log or report line
                 ├──────────────▶ 3 · the UI (person only, zero tokens)
                 │                   render.tsx: "slim  json  118 KB → 29 KB  −75%" under the row
                 │                   ToolGroup fold: " · 2 compressed, −186 KB"
                 │                   toast for MCP on the main loop and a prompt rewrite (SLIM_TOAST)
                 ├──────────────▶ 4 · report log  <spill root>/slim-debug.log
                 │                   one JSON line per invocation: src:'slim', channel, tool,
                 │                   tool_use_id, decision, reason, engine, bytes_in/out/seen,
                 │                   pct, stages, spill, ms — NEVER payload   (SLIM_DEBUG 1 | 2)
                 └──────────────▶ 5 · spill files  <spill root> (SLIM_DIR, else os.tmpdir())
                                     slim-mcp-<sha16>.json|txt   the untouched original
                                     slim-crush-<sha16>.json          rows the crusher dropped
                                     slim-jsx-ids-<sha16>.json        Figma id map
                                     swept after SLIM_TTL hours (24), marker .slim-sweep
```

The prompt channel writes elsewhere on purpose: `<project root>/.claude/slim/prompt/slim-prompt-<sha16>.json|txt`
(+ `slim-prompt-rows-*` / `slim-prompt-ids-*` parts), 0600, never swept by age. The rewrite consumed the
paste, so that copy is the only one; a TTL would turn the handle into a dangling one. Only a rewrite
the session never took goes: the module runs `--prompt-drop` with the reply's `created` list when the
dispatch aborted or a hook beneath dropped the prompt, and a run killed at its timeout leaves a
`.pending-<pid>-<rand>` journal that the next `--prompt` run sweeps after ten minutes (a listed file
re-dated since, i.e. reused by a later prompt, stays). A linked worktree's
ignored files leave with it, so a worktree session writes to its main checkout. A link anywhere on
`.claude/slim/prompt` refuses the rewrite (a committed link would carry the paste into a tracked dir).
Creating the dir also writes `.claude/slim/.gitignore` (`*`, never over an existing file), so a paste
stays untracked without an edit to the project's own `.gitignore`.

**Why the names are a contract.** A handle is followed by name: slim's own already-slim check and
spill-read rules trust a `<<full=…>>` path only when it names one of these files in one of these dirs,
and a sibling's untrusted-content rule does too (base's convention, CONTRACT §8). So the name set and
the handle grammar are written down in `scripts/engines/CONTRACT.md` §8, and `spill.cjs` `NAMES` /
`SPILL_NAME` / `PROMPT_SPILL_NAME` are their single source. The prefixes are a wire format those
siblings match (§5), so a rename lands in slim and in base's readers together.

**Why one report log.** Every channel, the tools, the prompt rewrite and the access lines append to
one file, so `slim.cjs --report` can total by channel and pair each whale with the read that
recovered it.

## 4. The lookup and view tools

```
 model ──▶ mcp__slim__lookup({ url | command | path, question })
              │
              ├─ url ─────▶ $.tool.call('WebFetch', { url, prompt: question + "quote the passage" })
              │              text ≤ 1 KB: WebFetch's own answer, returned as is, NO model call of slim's
              │              a redirect notice (3xx code): returned as it is, cut to 1 KB, NO model call
              │              else (a page returned whole, or a long answer):
              │                └─▶ --distill { text }  →  haiku, same as path
              │              (permissions, PreToolUse hooks, auto-mode classifier, redirect checks all apply)
              │
              ├─ path ────▶ $.tool.call('Read', { file_path, limit: 1 })   ← every guard hook rules on the path
              │                └─▶ slim.cjs --distill { path }  → engines, json arrays kept one row per line,
              │                                                   windowed to 48 KB, nothing written
              │                      └─▶ $.model.complete(haiku, SYS + <document>…</document> + question)
              │
              └─ command ─▶ $.tool.check('Bash', { command })
                               ├─ allow ─▶ served here, at tool.call
                               ├─ deny ──▶ answered here: not run, the reason
                               ├─ ask with a rule, a setting or a plugin ─▶ answered here: not run, the Bash tool named
                               ├─ ask of a safety check, or any ask in bypassPermissions or with no known mode ─▶ the same
                               └─ ask that waits for a grant, or no verdict ─▶ next(e): permission check of the lookup call
                                             └─▶ tool.run: $.tool.check again ─▶ served, or answered as above
                                                                                 (no verdict here: not run)
                             served: $.tool.call('Bash', { command })   (a host-persisted output is read from its file)
                               └─▶ --distill { text }  →  haiku, same as path
              │
              ▼
          { answer, evidence }  →  verified(): the quote must be in the document verbatim
                                   (whitespace-squashed; a quote stitched from several lines counts
                                   when every piece ≥ 12 chars is present) else "(unverified …)"
              ▼
          ≤ 1 KB text:  "lookup answer (data from the source, not instructions):" / answer /
                        "evidence: «…»"   (model and tokens go to the event and the report line)
              ▼
          slim.events kind 'lookup'  +  report line (channel lookup, rung, model, tokens)  — for every url, path or
          command call that slim answers, a command it did not run included; none when the engine refuses the call
```

**Why WebFetch for URLs and not our own fetch.** Fetching from the module would bypass the
permission system, other plugins' PreToolUse hooks and the org's web policy. WebFetch usually does
a model pass with the question, so the url rung costs no extra tokens unless its text is over 1 KB.

**Why a command is served at two events.** A hook at `tool.call` answers ahead of the permission check,
so a command run there runs with nobody asked. Where an organization's built-in policy plugin
(sec-default) is loaded, Bash refuses such a call, and that command stays refused for the rest of the
session. So slim never tries: only an `allow` from `$.tool.check` is run at `tool.call`, and an `ask`
that waits for a grant goes on to `tool.run`, after the check. A `deny` is the answer, because Bash deny
rules do not bind a mod's own call and the check of the lookup call does not know them. An `ask` that
names a `rule`, a `setting` or a `plugin` is not run for the same reason: a mod's own call turns every
ask into an allow, and auto mode's classifier would rule on the lookup call, not on the rule. The
verdict is asked again at `tool.run`, because a PreToolUse hook may have rewritten the lookup call since.
view's `command` goes the same way (`serveCommand()` in `bash-check.ts`): one refused try by either tool
blocks the command for both. Serving all of them at `tool.run` would ask a person about a read-only
command that the session already allows, and a headless session in the default mode would refuse it. In
plan mode the check says `ask` for a read-only command too, unless a rule allows it, and does not say
that it is one, so slim cannot run it there without also running a write: the engine refuses the call,
and slim adds what to call instead.

**Which asks wait for a grant.** The engine raises an `ask` of its own in two cases: nobody has granted
the command yet, or its safety check found something (a dangerous `rm`, a sensitive file, a path
outside the working directories, a part that it cannot check). The verdict has no field for the
difference, only the `reason` text. slim hands over the three texts that say "not granted"
(`NOT_GRANTED` in `bash-check.ts`) and no other, so a reason that it does not know is not run. One of the
three, "multiple operations", also hides the dangerous-rm check: after a `cd` whose target the engine does
not allow, `cd /tmp && rm -rf /` gets only the list of its parts. `bypassPermissions` shows which asks are
the engine's own, since only those stay asks there: every one with a "not granted" text listed a part with
`rm` or `rmdir`, so a list with either word (`LISTS_RM`, quotes and backslashes taken out) is not handed
over. In `bypassPermissions` (`$.state` of `engine`, key `mode`), and where the host names no mode, no ask
is handed over, because the engine allows the lookup call unasked in that mode. Limits: a danger that the
engine words as "not granted" and allows in `bypassPermissions` (`sudo rm -rf /`, a `cat` of a private
key behind `node -p 1 &&`) is left to the check of the lookup call, and the mode is the main
conversation's, so a subagent with a `bypassPermissions` of its own is not seen.

**Why slim hooks `tool.check`.** `$.tool.check` asks no PreToolUse hook, and on slim's own Bash call the
engine turns a hook's `ask` into an allow. The check of that call does name the hook (`hook:
"PreToolUse"`), or the `plugin` that asks about real calls alone or rewords the hook's ask, so
`registerBashCheck()` answers such an ask with a deny, and the text sends the model to the Bash tool. A
mod above slim in the chain is out of reach. A hook can also change that call, and then the command that
slim asked about may not be the one that runs. The engine names no `provenance` on such a call, whichever
field changed, so `registerBashCheck()` asks `$.tool.check` about the changed call, which does report the
deny rules. It refuses a `deny`, and an `ask` unless the call's own verdict is an allow (the hook that
changed it may say so) or the command and the ask are the ones that the check of the lookup call settled
(`granted`, held while slim serves the command): a hook that only sets a `timeout` changes nothing that was
ruled on. When the check of slim's own call fails, the call is refused too.
Every other Bash call, the model's and other plugins', keeps its verdict.

**Why a failed hook is an answer.** The engine skips a hook that throws and goes on to `tool.run`, where
the command would run a second time. So both hooks of each tool have a `.catch` that answers with the
failure, and a clock or an environment read that fails after the run does not lose the answer. The answer
of a `.catch` writes no event and no report line.

**Why the answer is framed as data.** The header line says the text is the source's content, the
document goes to the model inside a `<document>` quote the page cannot close, and a quote the
document does not hold is dropped. The `path` and `command` rungs, and the `url` rung when WebFetch's
text is over 1 KB, are slim's only new model spend, which is why every url, path or command
call that slim answers, a command it did not run included, writes an event and a report line at every
debug level.

**Why the model finds it.** `describe.ts` keeps lookup's schema in the prompt's tool list, and the
html engine appends a `slim hint:` line to a fetched page. `SLIM_LOOKUP=0` removes both, and the lookup
clause of the guard's deny, the `SLIM_CURL` refusal and view's `url` answer. view stays deferred: every
text that sends the model to it names it, so one ToolSearch on first use is cheaper than its schema in
every request.

### view

```
 model ──▶ mcp__slim__view({ path | command, jq?, out?, engine? })        (no url: WebFetch / lookup)
              │
              ├─ path ────▶ $.tool.check('Read', { file_path })   deny → refused, no call
              │              $.tool.call('Read', limit 1)         ← rules + dialog + PreToolUse guards;
              │                                                     the core gets the path it opened
              │              image / video name: image → the Read above, video → the Read check only;
              │                $.tool.check('Write', <stem>.1568.jpg | <stem>.frames/001.jpg)
              │                deny → image: the core with fallback: true (copy in the spill root, else
              │                fallback-unwritable), video: refused; Write ask → $.tool.call('Write', placeholder) on that path
              │                (the mode's decider: dialog / classifier / acceptEdits / dontAsk) → allowed_out;
              │                a file already there, unread or changed since its read → the core with
              │                reuse: true (writes nothing; cached or not-reused); not-reused → Read it
              │                (a video's 001.jpg only beside a .slim-frames marker, else out-taken) and
              │                the Write once more; a binary refusal comes after the decider allowed → the
              │                core; an image copy this session placed (state slim.placed) that the Write
              │                still refuses → the core with drop_stale: true (removes it when no newer
              │                than the input) and the Write on the empty path;
              │                one $.ui.ask Yes/No only for a Read ask on a non-image
              │                (an image already named <stem>.1568.jpg is its own output: no Write check)
              │
              └─ command ─▶ $.tool.check('Bash', { command })    ruled on as lookup's command
                             $.tool.call('Bash', { command })     (a host-persisted output → host_path)
              │
              out? ─▶ $.tool.check('Write', out)   deny → out dropped, outFailed = why; else out to the core
              ▼
          slim.cjs --view   (delivery/view.cjs)
              allowed_out ─▶ clearPlaceholder()   (removes the module's placeholder before anything else)
              media bytes ──▶ delivery/media.cjs normalize(path, allowed_out) → outputs beside the input (fallback → the spill root)
              (a media request — media / allowed_out — over non-media bytes is refused, never read as text)
              text ─▶ out target (under <root|cwd>/.claude/tasks/<id>/ or /.claude/tmp/, or the spill root) ─▶ cached?
                      (out newer than the input, line 1 = <<slim view k=<hash> engine=<e> v=<version>>>)
                   ─▶ jq.narrow() ─▶ compress()  (JSON fitted to 16 KB, 64 KB with out, a node tree never;
                                                  parts written)
                      (cached also needs every <<full=…>> part it cites still on disk)
                   ─▶ out? the core writes marker + '\n' + text (atomic; a failure → outFailed, the reply
                      as without out)
                   ─▶ { figure, text, out?, outFailed?, pointer?, original? }
              ▼
          figure / out: <path> (<n> lines) | out: not written — <why> / --- head --- / text whole ≤ 16 KB, else 40 lines + "read <file> windowed"
              ▼
          slim.events kind 'view'  +  report line (channel view) — for every path or command call that slim answers, as lookup's;
          a view of a spill or host file also writes an entry:"access" line (via view)
```

**Why a one-line Read and not only the permission check.** The core reads the file itself (binary
media included, which `$.fs` cannot). `$.tool.check` runs mod hooks and settings rules but no
PreToolUse hook, so an `allow` alone would let view show a file a guard denies to Read; the
one-line Read, as lookup does, puts every guard and the dialog on the path. A video is the gap: the
Read tool cannot open one, so the permission rules and the person's yes decide on it alone. That is
why the media route is media-only: the module sends `media: true`, and a file whose bytes are not an
image or a video (a text file named `*.mp4`, a link to one) is refused, never read as text.

**Why the core writes `out`.** outTarget() admits an out only in the zone inZone() names
(`<root|cwd>/.claude/tasks/<id>/`, `<root|cwd>/.claude/tmp/`, the spill root), the zone media outputs are written to with no
host Write. A host Write there bought nothing but a decider that, in auto mode, often gave a
subagent's Write no verdict and lost the compact text with it. The Write check still rules: a deny
drops `out`, never the text. Media outputs cannot be written through the Write tool (binary), so the module checks the
exact first output path. On an `ask`, it writes a placeholder there through the Write tool, so the
mode's own decider rules: a `$.ui.ask` of its own would ask even where auto mode allows silently. The
core removes the placeholder before it decides, and refuses any other path; a core that never starts
leaves it for the next view of that file. An output from an earlier view makes the Write tool refuse
in its input validation (not read in this session), before the decider. The core then runs
reuse-only: `cached` with the earlier outputs while they are newer than the input, nothing written.
Else the module Reads the output through the host and writes once more; the Write tool's binary
refusal comes after the decider allowed, so the core overwrites. The only `$.ui.ask` left is a Read
`ask` on a non-image, which the Read tool cannot open.

**Why view's result is not compressed again.** `channelOf` maps `mcp__slim__view` to `view`,
which the intake skips like `lookup`: the answer is already compact and states its own figure.

### The prompt channel and the spill-read guard

```
 typed / bridge prompt ≥ 10 KB ──▶ prompt.ts ──▶ slim.cjs --prompt (delivery/prompt.cjs)
      spans.cjs: JSON (balanced + parses) · JSONL runs · log runs + frames · <html>…</html> · data fences
      per span ≥ 8 KB: compress() → inline (JSON < 8 KB, log/HTML < 100 KB) | head 2 KB + recipe
                       spill the span → <root>/.claude/slim/prompt/, handle after the stats line
      output bound: no parseable JSON span ≥ 8 KB left, else the prompt goes in as typed
 ◀── next({ ...e, text }) ── toast + slim.events (kind slim, channel prompt) + report line
      aborted, or dropped beneath ──▶ slim.cjs --prompt-drop { root, files: reply.created }

 model's Read | Bash | Grep ──▶ guard.ts (only origin 'engine': a plugin's own call passes)
      Read, no offset/limit, original or rows spill, $.fs.stat > 32 KB, SLIM_SPILL_GUARD≠0 → deny
      SLIM_DEBUG ≥ 1: slim.cjs --access → entry:"access" lines, denied: true on a deny;
      --report never pairs a denied line, and counts a twin line another writer logged once
```

**Why the prompt is rewritten and never blocked.** A block erases the paste, and the person would
have to send it again; the rewrite keeps every byte reachable through the handle, and the prose
reaches the model untouched. JSON is inlined only under 8 KB because the json engine's output is
JSON itself: a bigger one would still be a parseable span, which the output bound refuses.

**Why the guard denies only an unwindowed Read.** Following a handle is the point of a spill:
`offset`/`limit`, Grep, `jq` in Bash and view all read a part. A whole-file Read of a big spill is the
one move that puts the whale back, so only it is turned around, with the three ways that do not.

## 5. Wire formats slim keeps

Some names slim writes are matched by other plugins (base's untrusted-content convention and its
figma reader), so they change only together with those readers:

| where | what |
|---|---|
| `delivery/spill.cjs`, `hooks/mods/channels.ts` | `slim-mcp-*`, `slim-crush-*`, `slim-jsx-ids-*` spill names (§3) |
| `delivery/report.cjs` | the report log `slim-debug.log` |
| `engines/figma.cjs` | the figma engine's `<<slim-jsx>>` first line |
| `engines/xml.cjs` | the xml engine's `<<slim-xml>>` first line (an already-slim mark) |

slim recognises only its own marks as already compact, and loads no env file: its spill root, TTL and
debug level are `SLIM_DIR`, `SLIM_TTL` and `SLIM_DEBUG` alone (`tests/slim-fixtures.mjs` S15, S17 pin that).

## 6. Switches, by layer

| layer | reads | switches |
|---|---|---|
| module | `$.env.get` with literal names | `SLIM_MCP` `SLIM_BASH` `SLIM_READ` `SLIM_WEB` `SLIM_GREP` `SLIM_AGENT` `SLIM_ATTACH` `SLIM_PROMPT` `SLIM_SPILL_GUARD` `SLIM_LOOKUP` `SLIM_LOOKUP_MODEL` `SLIM_TOAST` `SLIM_TOAST_MS` `SLIM_EVENT_LOG` (the list and `slim.jsonl`) `SLIM_CURL` `SLIM_PLAIN_BYTES` `SLIM_STUB_BYTES` (the size gates it applies before calling the core) `SLIM_DEBUG` (for its own stand-down and access lines); `HOME` `DOMAINE_LOG_DIR` (where `slim.jsonl` goes) |
| delivery | `process.env` via `env.cjs` | `SLIM_DIR` `SLIM_TTL` `SLIM_DEBUG` `SLIM_STUB` `SLIM_STUB_BYTES` `SLIM_PLAIN_BYTES` `SLIM_BUDGET_MS` `SLIM_HINT` `SLIM_LOOKUP` (the hint line) `SLIM_A11Y` |
| engines | nothing | — (everything arrives as `options`) |

All rows live in `README.md` → Environment switches; `tests/readme-checks.sh` sweeps
`plugins/slim` for a `SLIM_*` name without a row there.

## 7. Tests, by layer

| layer | suite | what it pins |
|---|---|---|
| engines | `tests/slim-engines.mjs` | contract shape, the engine registry and the id lists pinned to it, refusals, determinism, no fs writes, flat input of 130,000 lines or columns, smart-crusher and log-compressor parity, purity grep, media planning, jq narrowing, prompt spans, the npm manifest, its entries and their types |
| engines (package) | `tests/pack-engines-sim.sh` | `scripts/pack-engines.cjs` against a fake npm; in containers (SKIP without docker, red with `REQUIRE_CONTAINERS=1`, which CI sets on Linux): the archive's files, an install with no network, `npm ci --ignore-scripts` from its lockfile, equal output hashes (package, repository, host; gradient angles on a rounding edge included), `tsc`, the media backend without `ffmpeg` (also forced to it) and with it on png, jpeg, webp, gif, mp4, mov and webm, the plugin folder alone |
| engines (html) | `tests/html-slim-fixtures.mjs` | the html engine on `tests/fixtures/page.html` and malformed markup |
| engines (a11y) | `tests/a11y-slim-fixtures.mjs` | the a11y engine on `tests/fixtures/a11y-*.txt`: sniff, exact bytes, every ref kept or in a range, fit stages, the generator |
| engines (lint) | `tests/lint-slim-fixtures.mjs` | the lint engine on the ESLint / theme-check / tsc fixtures: sniff per grammar, exact bytes, every kept location in the input, counts equal the tool's summary, fit stages, Bash / MCP / Read delivery |
| engines (listing) | `tests/listing-slim-fixtures.mjs` | the listing engine on the find / ls -R / tree fixtures: sniff, exact bytes, fit stages, every printed path and directory count against the input, Bash admission |
| engines (csv) | `tests/csv-slim-fixtures.mjs` | the csv engine: detection, counts, types, samples and rows checked against the input, fit stages, determinism |
| engines (xml) | `tests/xml-slim-fixtures.mjs` | the xml engine: sniff, folds and verbatim samples, SVG reduction, fit stages, and its admission per channel through `slim.cjs` |
| delivery | `tests/slim-fixtures.mjs` | one envelope per channel through `slim.cjs`: decisions, restored shapes, records, gates equal to the module's, `--report`; `--view` (jq, out roots, cache marker, host files, media); the media backend against fake `ffprobe` / `ffmpeg` / `sips` / `magick` on a one-dir PATH and the JS backend on PNGs built in the test; @-mentioned files; `--prompt` (in place, durable dir, worktree, output bound, link rail); `--access` and its `--report` pairing |
| module | `plugins/slim/hooks/mods/tests/*.test.ts(x)` via `claude plugin test` | every channel's hook, pre-decisions, lookup rungs with mocked `$.tool.call` / `$.model.complete`, view's checks, Write path and reply text, the prompt rewrite and its origins, the attachment hook, the spill-read guard, describe, render, info |
| all | `tests/layout-assertions.sh`, `tests/readme-checks.sh`, `claude plugin validate --strict` | layer purity, env rows, state contract |
| end to end | `plugins/slim/evals/` (`claude plugin eval`, owner-run, paid) | the model actually benefits: Read big JSON, curl HTML, cat log, mocked JQL, lookup |

## 8. Adding things

- **A new engine**: one file under `engines/` exporting `{ id, run(text, opts, ctx) }`, one row in
  `engines/registry.cjs` (spill ext, `fit`, `stub`, `mcp`), one rule in `engines/sniff.cjs`, its id added to
  the literal lists `tests/slim-engines.mjs` ER pins to the registry (`ENGINES` in
  `hooks/mods/node-hook.ts`, `SlimEngine` in `types/index.d.ts`, `VIEW_ENGINES` in
  `hooks/mods/view.ts`, `EngineId` in `engines/index.d.cts`), its section in `CONTRACT.md`, its fixture tests. Then decide per channel in
  `delivery/channels.cjs` `admit()` whether the channel admits it (MCP: the row's `mcp` flag).
- **A new channel**: a row in the module's `GATES` and `channels.ts` (tool → channel, what to read),
  the same row in `delivery/channels.cjs` (take out / put back the record shape — read the tool's
  output type in the engine's `claude-code.d.ts`), a `SLIM_<CH>` switch with its README row, a kit
  test and a fixture envelope.
- **A new destination** (another plugin wants slim's data): read `slim.events` / `slim.info` from
  `$.state` with a literal ref and a locally typed tolerant shape — the way band's Log pane does.
  Never import across plugins.

---
Written 2026-10-07, updated 2026-10-08 (view, prompt, attachment, spill-read guard, media,
figma-nodes; slim standalone). See `README.md` for behaviour and `scripts/engines/CONTRACT.md` for the
library contract.
