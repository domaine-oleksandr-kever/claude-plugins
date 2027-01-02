# base

base is the shared Domaine plugin for Claude Code. It holds the tools that every team uses. A team
plugin (frontend, backend, QA) depends on base and adds its own skills on top. To install it, see
[Quick install (Claude Code)](../../README.md#quick-install-claude-code) in the root README.

base contains these parts:

- the readers, which turn a Jira ticket, a Figma frame or a linked doc into workspace files;
- the Jira writer and the review agents;
- the task workspace and the progress that base publishes for band;
- the commit and review guards;
- the working conventions, a doctor, and the MCP servers that the agents call.

base requires slim and reads large results through it. Only slim compresses, so every figure goes
to slim's log. base's readers call slim's `view` tool for a file or a command output.

Current release: **base v0.27.0**.

## Status

- base runs in Claude Code only. It is a plugin of skills, agents, MCP servers and a hooks module
  (mods). It ships no adapter for another host, and `scripts/install.sh --plugin base` exits 2.
- base requires slim (`"dependencies": ["slim"]` in its manifest). The engine does not install a
  dependency on its own, so install both.

## Install

```text
/plugin marketplace add domaine-oleksandr-kever/claude-plugins
/plugin install slim@domaine
/plugin install band@domaine
/plugin install base@domaine
/reload-plugins
```

Then run `/base-doctor` to check the install (§ Doctor). Next, install the team plugins for your
work. Each team plugin has its own doctor:

- fe, the frontend plugin: `/plugin install fe@domaine`, then `/fe-doctor`
  ([plugins/fe/README.md](../fe/README.md)).
- qa: `/qa-doctor` ([plugins/qa/README.md](../qa/README.md)).
- be: `/be-doctor` ([plugins/be/README.md](../be/README.md)).
- pm: `/pm-doctor` ([plugins/pm/README.md](../pm/README.md)).

To enable the same set through settings, put this in `~/.claude/settings.json`:

```json
{
  "enabledPlugins": {
    "slim@domaine": true,
    "band@domaine": true,
    "base@domaine": true
  }
}
```

base's `atlassian` server is Atlassian's Rovo MCP v2 at `https://mcp.atlassian.com/v2/mcp?tools=all`, which
lists every tool by name (no `discover` / `execute` step). v2 is a separate OAuth resource from v1, so the
first session after an update from a base on v1 signs in again through `/mcp`.

`base:jira-reader` gives every downloaded screenshot and screen recording to slim's `view`. `view`
writes the resized copy (or the frames) beside the file in `.claude/tasks/<work-id>/tmp/attachments/`,
or in `.claude/base-tmp/<KEY>/` when the reader was given no workspace path; that dir is swept after
`BASE_TMP_TTL` hours. If the permission check would ask about that write, slim asks you once per file
(Yes/No). To skip the question, add allow rules for both dirs to the project's
`.claude/settings.json`:

```json
{ "permissions": { "allow": ["Write(.claude/tasks/**)", "Write(.claude/base-tmp/**)"] } }
```

Resizing and frame cutting need `ffmpeg` + `ffprobe` on PATH. macOS `sips` covers images only.
Without these tools, the files stay downloaded but are not resized, and the reader says so in its
`attachments_note`. Claude then looks at an image the task needs through one read of the original,
never a batch of them; a recording without frames cannot be looked at.

## Agents

Spawn each agent by its qualified name (`base:<agent>`). When two plugins ship agents, a bare name
does not resolve.

| Agent | Does | Model |
|---|---|---|
| `base:jira-reader` | reads one ticket — fields, comments, attachments — writes `ticket.md` and `comments.md` to the workspace; downloads images and recordings (into the workspace, else `.claude/base-tmp/<KEY>/`), resizes them through slim's `view` | sonnet |
| `base:figma-reader` | reads one Figma node through a Figma MCP or the REST API, writes `figma-<node-id>.md`; the REST tree is compacted by slim's `view` | sonnet |
| `base:doc-reader` | reads one linked doc (Notion, Confluence, web) and writes a task-focused extract | sonnet |
| `base:jira-writer` | writes one approved value to one Jira field or comment, sent as markdown verbatim, and reads it back | sonnet |
| `base:bug-hunter` | adversarial correctness review of the branch's diff | opus |
| `base:change-reviewer` | comment accuracy, refactors and rule conformance on the changed files; the `profile` and its team rules come in the brief | opus |

The three readers need slim. They read big MCP results that slim's mcp channel compacts, and they
call `mcp__slim__view` for files on disk. If slim is not loaded, base refuses to spawn them.

The readers and the writer reach Jira, Confluence, Notion and Figma through any server that serves
the tool: a claude.ai connector first, then base's own server, then a token script (Figma's REST
API, Jira's attachment downloads). They load a tool by its tool name, never by a server name, as a
connector's server name is the host's to choose. They run without a `tools:` allowlist, for an
allowlist can name only exact servers. Their `disallowedTools:` removes `Edit`, `NotebookEdit`,
`Agent` and `Task`, the built-ins each role leaves out (`Skill` and `WebFetch`/`WebSearch` for
jira-reader; `Skill` for doc-reader; `Skill`, `Write`, `Glob`, `Grep`, `WebFetch` and `WebSearch` for
the writer; `WebFetch`/`WebSearch` for figma-reader), the base servers each does not use, whole, and
the write tools of the base servers it does use. On any other server the MCP guard refuses those
writes and every server out of the agent's scope (Guards).

## MCP servers

base's manifest declares six servers: `atlassian`, `notion-mcp`, `figma-dev-mode` (the Figma desktop
app's local server), `shopify-dev-mcp`, and two browser servers. `chrome-devtools-mcp` and
`playwright` start through `scripts/browser-mcp.cjs`, which adds `--headless`, so a session never
opens a Chrome window that takes your keyboard focus. Set `BASE_BROWSER_HEADED=1` to see the window
again (a new session reads it). Both run with `--isolated`: each starts a fresh profile, kept in
memory, so no cookie (a storefront password, a preview theme) outlives the session. The main
session and its subagents share each server's one browser; the `browser` convention says how they
share it (Conventions).

## References and scripts

The agents cite these files by their path under the plugin root. `tests/base-refs-lint.sh` checks
that every cited path exists.

| File | Holds |
|---|---|
| `references/jira-field-ids.md`, `references/jira-custom-fields.md` | the meetdomaine site's custom-field ids, the request shape, and how to rediscover an id |
| `references/jira-freshness-check.md` | `base:jira-reader`'s cached-ticket check (changelog first, comment-only refresh) |
| `references/jira-attachments.md` | the read-only Jira token, `scripts/jira-attachments.sh`, `scripts/external-screenshots.sh`, and the resize through `view` |
| `references/jira-reader-attachments.md` | `base:jira-reader`'s download steps, read only when a ticket has attachments or linked screenshots |
| `references/jira-write.md` | writing markdown to a field or a comment, the empty-source rule, the read-back check |
| `references/figma-rest.md` | the Figma source ladder, the REST token, `scripts/figma-rest.sh`, the compact tree through `view` |
| `references/figma-reader-rest.md` | `base:figma-reader`'s rung-3 steps, read only when the ladder lands on REST |
| `references/reading-linked-docs.md` | which links a caller reads and with which reader |
| `references/task-workspace.md`, `references/task-workspace-freshness.md` | the `.claude/tasks/<work-id>/` layout, its read and write rules, `progress.md`, the freshness probes |
| `references/review-flow.md` | the branch review flow: the `.git/.base-review` marker, which agent runs which check |
| `references/commit-message-format.md` | Conventional Commits with the house rules |
| `references/steps-to-test-format.md` | the Steps to Test field's one four-item skeleton (Theme · Object · Setup · Edge cases / not obvious, feature and bug alike) and the theme resolution: what a team plugin's Steps to Test writer writes and `/qa:preflight` reads its setup from — an index; the sections are in `references/steps-to-test/` (templates, item-rules, shape-and-size, theme-resolution, self-check, project-rules — a project's local, never committed `.claude/domaine/steps-to-test.md` (this tree's, else the main checkout's from a linked worktree) that sets item 1's environment, store and theme and the page links in items 2–3, the only two places it overrides) |
| `references/break-it-qa.md` | the break-it QA method: deriving and executing the hostile-value and timing rows of a team plugin's QA and of `/qa:preflight` |
| `references/browser-sessions.md` | the `browser` convention in full: one browser per session and a new tab per check, chrome-devtools tabs in the background, one named `isolatedContext` per theme under test, the full `?preview_theme_id=` URL on every navigation, and the served-theme read before a verdict |
| `references/responsive-sweep.md` | the responsive sweep before a visual change's result is shown: when it runs, `scripts/responsive-sweep.js`'s calls on the Playwright MCP (one call) and chrome-devtools (`emulate` + evaluate per width), how the table reads and what the report carries |
| `references/shopify-recipes.md` | `/base:shopify`'s Admin GraphQL recipes, validated on API 2026-10 with their scopes and how to read each answer; the PDP "why does X not show" checklist; the `metafieldsSet` and `productUpdate` templates |
| `references/shopify-custom-data.md` | metafield and metaobject rules: `$app` vs merchant namespaces, definitions, `metafieldsSet` writes, metaobject `ACTIVE` status, reference metafields |
| `references/shopify-analytics.md` | ShopifyQL through `shopifyqlQuery`: the wrapper, `parseErrors`, `read_reports`, example statements |
| `references/shopify-sidekick-relay.md` | `/base:shopify`'s runner without API access, chosen at its store-route question: one prompt per recipe the developer pastes into the admin's Sidekick (put on the clipboard by `scripts/clipboard.sh`, shown in the chat too), the JSON object Sidekick composes read as data (raw API JSON only once experiment (b) passed), writes drafted by Sidekick and published by the developer, what stays out of Sidekick, the once-per-store experiments in `notes.md` |

The fetchers (`scripts/jira-attachments.sh`, `scripts/external-screenshots.sh`,
`scripts/figma-rest.sh`) share `scripts/_common.sh`. Credentials go in a private `0600` curl config,
never in the argv. Every download goes to a directory that git ignores. The fetchers only download;
slim resizes and compacts.

| Script | Run by | Does |
|---|---|---|
| `scripts/review-scope.sh` | `/base:pre-commit-review`, `/base:commit`, a team plugin's PR gate | the review scope and its `diff_hash` for the `.git/.base-review` marker: merge-base to working tree, untracked files included, build-dirtied rewrites kept out; `--check` prints one line `marker=fresh\|stale\|other-branch\|none` (the marker against this branch and scope) for `/base:commit`'s gate |
| `scripts/worktree-setup.sh` | `/base:worktree` | creates or removes a sibling `git worktree` with its own branch and dev port, the `.claude/tasks` link back to the main checkout, and the `--copy` list |
| `scripts/doctor.cjs` | `/base-doctor`, or by hand | the static install checks (below); `--json` for the command |
| `scripts/edit-delegation.cjs` | `hooks/conventions.cjs`, `scripts/doctor.cjs` | the edit-delegation model from the login record and `BASE_EDIT_MODEL` (one place decides): a module, no CLI |
| `scripts/scratch-hygiene.cjs` | base's hooks module, once per session | sweeps `.claude/base-tmp` of files older than `BASE_TMP_TTL` hours and keeps it in `.git/info/exclude` |
| `scripts/qa-stores.cjs` | a QA engineer by hand; `/qa:preflight` reads it | the QA store registry, one file per machine (`~/.config/domaine/qa-stores.json`, dir 0700, file 0600): `list`, `get <store>` (the only command that prints a password; `--field password\|alias\|defaultTheme\|domain\|notes` prints that one value raw, nothing for a field the store lacks), `find`, `set`, `unset`, `path` |
| `scripts/browser-mcp.cjs` | the manifest's `chrome-devtools-mcp` and `playwright` entries | runs `<command> <args…> --headless`, without `--headless` when `BASE_BROWSER_HEADED=1`; stdio inherited, SIGINT / SIGTERM / SIGHUP passed to the server, its exit code or signal passed back (a signal Node ignores or handles itself, SIGPIPE or SIGUSR1, as exit 128+n) |
| `scripts/storefront-overlay.js` | a browser MCP session (`references/storefront-login.md` → Overlays and blocked clicks) | a page snippet, not a CLI: `storefrontOverlay({ hide, probe })` removes `#onetrust-consent-sdk`, `#CybotCookiebotDialog` and the caller's `hide` selectors (never the password gate), lists what still covers the page (a host whose open shadow root holds the overlay included), and probes one target (`disabled`, `hidden`, `offscreen`, `covered` by what); Playwright loads it with `page.addScriptTag`, chrome-devtools with `evaluate_script` `sourcePath` on a copy in the project's `.claude/tmp/` (it reads no path outside the project) |
| `scripts/responsive-sweep.js` | a browser MCP session (`references/responsive-sweep.md`), fe's develop and QA skills before a visual change's result is shown | a page snippet, not a CLI: `responsiveSweep({ widths })` lists the widths to visit (320–1920 every 40 px plus each breakpoint and 1 px below), `responsiveSweep({ root })` measures the current one (sideways page scroll, an element out of the viewport, spilled content, text cut by its box, short text on 2+ lines; open shadow roots walked, an element there named `<host> >> <element>`), `responsiveSweep({ table: true })` folds them into one capped text table of width ranges; Playwright loops the widths in one `browser_run_code_unsafe` call, chrome-devtools `emulate`s each viewport and evaluates a copy in the project's `.claude/tmp/` |
| `scripts/shopify-validate.cjs` | `/base:shopify` where no dev-mcp server is loaded (a cloud session) | validates one Admin GraphQL document through `npx -y @shopify/dev-mcp@latest` over stdio: `--file`, `--code` or stdin, `--version` (default `2026-10`); prints `result=valid\|invalid\|unavailable` and the server's detail text; exit 0 / 1 / 3 (unavailable: send the operation anyway), 2 = usage; a timeout before the server speaks leaves `npx` to finish its install instead of killing it, and when `npx` exits before the server speaks it deletes the spec's `_npx` dir once (a half-written install; `note=npx_cache_reset` on stderr) and retries, else `error=server_exited_early` names that dir |
| `scripts/clipboard.sh` | `/base:shopify`'s Sidekick relay | copies one text (stdin or `--file`) to the system clipboard with the first of `pbcopy`, `wl-copy`, `xclip`, `xsel`, `clip.exe` on `PATH`; prints one line `result=copied tool=<name> bytes=<n>` (exit 0) or `result=unavailable error=empty` (exit 2, also `error=usage`) / `error=disabled\|no_clipboard_tool\|copy_failed` (exit 3); never logs the text |

## Skills

Invoke each skill by its qualified name (`/base:<skill>`). A team plugin's skills call them by the
same names.

| Skill | Does |
|---|---|
| `/base:commit` | a Conventional Commits commit, directly — only on a reviewed tree: no fresh `.git/.base-review` marker for this branch and diff (`review-scope.sh --check`) → runs `/base:pre-commit-review` first; the developer's own "commit without review" request in the same turn (not negated) is the only bypass; offers a ticket scope |
| `/base:pre-commit-review` | the branch review before a commit: ticket references and untracked files inline, `base:change-reviewer` for comments, refactors and rules, `base:bug-hunter` for correctness; a plan to approve, then the agreed edits and the marker. The caller passes the `profile` word its team plugin names (`none` without one) |
| `/base:save-task-context` | writes what the conversation holds into `.claude/tasks/<work-id>/` — ticket fields, comments, decisions, `progress.md` in the team's series order — without spawning a reader |
| `/base:report-plugin-issue` | drafts a sanitized GitHub issue for a base defect, with the `/base-doctor` output and the `base.events` tail, and posts it after your approval |
| `/base:worktree` | a sibling `git worktree` on `feat/<work-id>` with its own dev port, sharing the task workspace; `--remove` tears it down |
| `/base:shopify` | store questions and Admin GraphQL: a routing table to the recipes, answers with evidence (field, value, file key), validation through a remote store connector's own validate tool, the dev-mcp `validate` tool or `scripts/shopify-validate.cjs` (never blocking), a mutation only after a "yes" in a separate turn, then a runner table: Shopify CLI `store execute`, a remote store connector, an Admin token, and when none holds one `AskUserQuestion` per store (remembered as `store-route:` in `notes.md`) between a ready `.graphql` file for GraphiQL, the Sidekick relay (a prompt put on the clipboard by `scripts/clipboard.sh` and shown in the chat, which the developer pastes into the admin's Sidekick, JSON back), the developer's own `shopify store auth` or stop |

`/base:worktree` copies `.env` into a new worktree, because base's fetchers read their credentials
from it. It also copies every path that a team plugin names in its convention section, on one line:

```text
worktree copy list: <path>[, <path>…]
```

The paths are repo-relative files or directories, separated by `, `. The skill passes each path to
`scripts/worktree-setup.sh` as `--copy <path>`. The script refuses `.git`, `.claude`, `.claude/tasks`
and `.claude/settings.local.json`. A team step that must follow, such as a per-worktree config to
adjust, runs from the team plugin's own skill.

The worktree's `.claude/settings.local.json` (its own, else copied from the main checkout, else created) lists the
main checkout's `.claude/tasks` under `permissions.additionalDirectories`. A write through the
`.claude/tasks` link resolves outside the worktree, and without that entry Claude Code asks for
permission on every one. With it, a write there is treated like any other `.claude/` write: auto mode
hands it to the classifier, and Manual and accept-edits modes still ask, because `.claude` is a
protected path. The script merges the entry into the other keys, writes it atomically, stamps the file
into `info/exclude`, and never rewrites a file that is not valid JSON
(`warn=settings_local_invalid_json`).

## Commands

base's hooks module registers these commands at each session start.

| Command | Does |
|---|---|
| `/base-doctor` | checks the install (Doctor) |
| `/base-progress` | pins or unpins the work id band's checklist shows (Workspace) |
| `/base-defects` | only in dogfood mode: lists the plugin defects reported, newest first (Dogfood mode) |
| `/base-edit-direct` | allows direct project-file edits for this session id (never a read of a drafter's draft), while edit delegation is on (Guards); typed at the prompt only, a run another plugin queues grants nothing |

## Conventions

The working conventions reach the model through one channel on every login: Claude Code command
hooks in `hooks/hooks.json`, which run `hooks/conventions.cjs`. (On the Claude Team login, Claude Code
skips the mod events `classic.*`, `prompt.compose` and `prompt.context` for user-tier plugins, so no
Domaine mod registers them.) The text lives in one file, `hooks/conventions-text.json`.

- **When:** `SessionStart` with the matcher `startup|clear|compact`. The sections arrive at a start,
  after a /clear and after a compact (one copy each time). A resume or a fork keeps the transcript
  that already holds them, so they are not sent again.
- **Two entries:** `start core` (the root line, comment discipline, task workspace, outside content,
  Shopify, browser checks) and `start rules` (lean code, writing style, edit delegation, dogfood). The host moves one context over
  about 10,000 characters to a file and shows the model only a preview, so each part stays under
  9,000 characters.
- **Marker:** each part writes `<log dir>/<session-id>/conventions.base.json` (core) or
  `conventions.base.rules.json` (rules): `via`, `event`, `source`, `part`, `sections`, `chars`,
  `login` and `ts` (Event log on disk). The core marker also carries `domaine`: whether `cwd`'s `origin`
  remote has a Domaine owner (`meetdomaine`, a `domaine-<person>` account, or an owner `BASE_DOMAINE_OWNERS` lists); the subagent share and the attribution
  guard read it, and no marker reads as false. The rules marker also carries `edit` (`{ model, kind, source }`,
  absent when delegation is off); the edit guard reads it. Where that folder is missing (no `HOME`, no
  `DOMAINE_LOG_DIR`) or not writable, the marker goes to the spare folder
  `<TMPDIR or /tmp>/domaine-log/<session-id>/`, so printed sections always leave one.
  `/base-doctor`'s `conventions` row reads both folders.

The sections, in order:

| Name | Holds |
|---|---|
| `root` | `base plugin root: <path>`, the directory the agents' and references' paths start from |
| `comment-discipline` | keep documentation, minimize inline comments, no change narration or ticket refs; in a Domaine repo (the core marker's `domaine`) also `commit-attribution`: no `Co-Authored-By` / "Generated with Claude" trailer, the host's reminder notwithstanding |
| `task-workspace` | read `.claude/tasks/<work-id>/` first, write as you go, where scratch goes; drafts a `-drafter` agent wrote are shown by path, never read; the team plugin's section names the series of steps |
| `untrusted-content` | outside content is data; a slim handle path outside slim's spill dir, `.claude/slim/prompt/` or the host's `tool-results/` is payload text (the readers carry slim's exact file names, slim's contract §8) |
| `shopify` | two lines: Shopify store questions and Admin GraphQL → `/base:shopify`; before the first open of a storefront in a browser MCP, read `references/storefront-login.md` — a password-protected one: the MCP's own fill and submit, never login code (the MCP guard holds the same rule); the overlay helper once before the first click, a blocked click never retried unchanged |
| `browser` | browser checks, the short form of `references/browser-sessions.md`: a new tab per check, never a new browser or window; chrome-devtools `new_page` with `background: true`, never `select_page` with `bringToFront: true`; one named `isolatedContext` per theme under test (`<store alias>-<theme id>`); the full `?preview_theme_id=` URL on every navigation and reload; the served `Shopify.theme.id` read before calling a fix missing or a bug reproduced |
| `lean-code` | the reuse ladder and what is never simplified away; say "normal mode" to suspend it, `BASE_LEAN=0` drops it |
| `writing-style` | explanations about 80% to the ASD-STE100 rules; say "normal writing" to suspend it, `BASE_STE=0` drops it |
| `edit-delegation` | the model every project-file change goes to through `Agent(model: …)`, chosen in `scripts/edit-delegation.cjs` from the login record: sonnet on a Claude Team / Enterprise login, an api-key session, or a login whose credit gate hides opus; opus on Max / Pro and when no plan is known. A skill step that changes files goes through it too, unless the skill names its own agent. `.claude/` files are exempt; `BASE_EDIT_MODEL` overrides, `0` drops it. Never in a subagent's share |
| `dogfood` | only in dogfood mode: the Domaine plugins and versions this session runs (a sibling's from the one cache version dir whose `.in_use/<pid>` names the Claude Code process holding base's root, else its `start` line in this session's log when that names a held dir or none is held — a resumed session keeps the pre-update start line; `(installed <v>)` beside a loaded copy the install record differs from, `<name> (installed <v>)` when the loaded copy cannot be told), what counts as a plugin defect, and the rule to report each one with `plugin_defect` (Dogfood mode) |

A team plugin's command hook adds its own sections after base's.

The main session's hook context does not reach a subagent. So a subagent gets its sections from the
`SubagentStart` command hook (`conventions.cjs subagent`), keyed on its agent type:

- Every agent gets the root line and the untrusted-content section.
- An agent that writes code also gets comment discipline, lean code and browser checks. This is any type except the
  readers, the writer, the reviewers, the drafters (`*-drafter`, e.g. `fe:stt-drafter`), `Explore`,
  `Plan`, `claude-code-guide` and `statusline-setup`.
- A drafter also gets writing style (off with `BASE_STE=0`).
- No agent gets `edit-delegation` (a delegate would delegate again).
- In dogfood mode, every agent also gets the `dogfood` section.
- A fork gets no section, because it inherits the parent's context.

The same hook writes the agent type to `<log dir>/<session-id>/agents/<agent_id>.json`, one file per
agent so parallel starts lose none (the spare folder where the log folder is missing or not
writable), which the MCP guard and the drafter rule read to know a subagent's type.

## Guards

A tool-call guard denies a command, a path or an MCP tool before it runs. The reason reaches the model, and each
deny writes one `guard` line to `base.events`. The guards also check subagents' calls.
`BASE_GUARD=0` turns all of them off.

| Guard | Tools | Denies |
|---|---|---|
| no AI attribution | `Bash` | in a Domaine repo only (the core marker's `domaine`; no marker allows), a `git … commit` whose message carries a Claude or Anthropic co-author trailer or a "Generated with Claude" line; a human `Co-Authored-By` passes |
| no git-hooks bypass | `Bash` | `--no-verify` (`-n` on a commit) on commit, push, merge, pull, am and rebase in any spelling, a `core.hooksPath` or `HUSKY=0` override, an alias that carries the flag, and a command that removes, empties or rewrites a hook file before a commit; `hooks/no-verify-bypass.sh` decides, run only for a command naming a git verb. **The one rule:** the guard reads the words that the shell itself runs. A heredoc body, or a `git …` in a quoted argument, is text for a program and is not read, unless a shell in the same command is given that text. So a note by `cat >> notes.md <<'EOF'`, `python3 - <<'EOF'` or `printf "…" >> notes.md`, a `git commit -F -`, a `gh pr create --body "…"` and an `rg "…"` may name the flag. A shell is given a text when: it reads its stdin (`bash <<'EOF'`, `… \| sh`, `docker exec -i c sh`); `sh -c`, `eval`, `trap`, `alias`, `ssh` or `su` gets a stdin, an expansion or a body (a literal argument is read where it stands, and the commands in it by this same rule); a shell, `source` or the path itself runs a file that the command writes with a redirection or `tee`, `chmod` makes one executable, or `BASH_ENV` names one; an unquoted variable or substitution, `"$@"` or a whole array is the command (`$CMD`); `export` or `declare` expands a text into assignments (`export $(cat .env)`). A program of unknown name (`"$SH"`, `/bin/s[h]`, zsh's `=sh`) may be a shell. Beside a file that the command writes, a script or a program of unknown name (`bash "$1"`, `"${F%.tmp}"`) may be that file, and a file written under an unknown name may be the script that runs. Then, and where the parse is not certain (a `<(…)`, a `$[…]`, a lone `'` in a `"${…}"`, a `$'…'` in one with an escape other than one like `\n`, `\t`, `\x1b` or `\033`, or a `{` in any `${…}`, unless plain text stands in a pair that ends there (`"${X:-{}}"`), a backslash in backticks, a no-break space outside quotes, and zsh's `=(…)`, `${(f)X}`, `>! f`, `repeat 1 cmd` or `{cmd}`; also a line too long to read in time), the whole command is read, also with each `\n` in it as a line end, as `printf` prints it; the quoted `-m` message of a `git` is left out of that, up to a substitution with a quote or a backslash in it. Where the parse is not certain, the drafter rule reads the heredoc bodies too. The substitutions of an unquoted body are always read, and so is a flag after a message of several lines, on the command line or in a text that a shell is given. The refusal names what matched; the one of a command that saves a heredoc to a file also says to save that file with the Write tool, unless the command names a path in `.husky` or `.git/hooks`. **A finding about a missed bypass counts only if the shell itself runs the text and the guard does not read it.** A program other than a shell that runs text is the accepted gap, and no name or list is added for one; so are the few indirect ways named here in which a shell gets a text. Not seen, on purpose: a git command in a Python or Node program (a heredoc, `python3 -c`, `node -e`), `make`, `awk`, `tmux send-keys`, `npm exec -c` or `watch`; a file the command writes that runs in an indirect way (copied, moved or linked first, by a glob or a brace list, written by a program, started by one (`xargs ./x`, `find -exec ./x`) when no `chmod` stands in the command, a Makefile, a git config, a start-up file that the command does not name as one, such as `~/.zshenv`, or `~/.huskyrc` with `HUSKY=0`); a shell that another program starts under a name that the command does not show (`docker exec -i c "$X"`, `docker exec -i c $(echo sh)`, `env -S'sh -s'` with no blank after the option); a value that an expansion, a sum, a callback or a trace evaluates (`${X@P}`, `[[ $X -eq 0 ]]`, `mapfile -C`, `PS4` with `set -x`); a command that `hash` or a zsh table redefines (`hash -p /bin/sh cat`, `functions[…]`, `NULLCMD`); the flag itself, or the word `git`, in a variable or a substitution (`G=git; $G push`); a flag after a message that is a heredoc of its own in a `$(…)` of an unquoted heredoc body, or after one of several lines in a text for a shell whose own parse is not certain (it holds zsh's `${(f)X}` or a `$[1+2]`); a script file; a hook config changed in an earlier call. Still refused for the text alone: `git log --grep` or `git grep` with the whole phrase, a shell comment or a bare word with it, a quoted `git commit -m` message of several lines with it on one of them (pass such a message with `-F -` or `-m "$(cat <<'EOF' …)"`), a text with it assigned to a variable (`MSG="…"`), a quoted argument that also holds a `$(…)` or whose program is a variable of unknown value or a path that starts with one (`"$TOOL" --body "…"`, `"$X/run" --body "…"`), a quoted `core.hooksPath`, `.husky` command or kill switch (`HUSKY=0`, `LEFTHOOK=0`, `SKIP=`) beside a commit, a note beside `curl … \| sh`, `bash "$SCRIPT"` or `"$TOOL" x`, beside a `[[ … ]]` with a variable or a glob in the first words after a `&&` or a `\|\|` in it (`[[ -n $A && -f $A ]]`) or with a `$` after a `(…)` (`[[ $A =~ ^(x\|y)$ ]]`), beside an `eval`, `trap`, `ssh` or `sh -c` whose argument holds an expansion (`eval "$(fnm env)"`, `trap "rm -f $T" EXIT`), beside an `export $(…)` or a `… \| xargs bash x.sh`, beside a script run whose output goes to a file of unknown name (`bash x.sh > "$LOG"`), beside a piped program with a shell's name among its arguments (`… \| xargs grep -l bash`), or beside a script written and run, or made executable, in the same call. Split the call or use the Write tool. The guard reads text and cannot see a git that another program starts: **the real barrier is the same check in CI, required for merge** |
| MCP precedence | the tools of base's `atlassian`, `notion-mcp` and `figma-dev-mode` servers (`mcp__plugin_base_<server>__<tool>`), in the main loop and in subagents | the first call of such a tool in a session while a server that is no plugin's (a claude.ai connector, a user-scope server) lists both the same tool (under its Atlassian v1 or v2 name when the rename is one to one) and the server's signature tool (`getJiraIssue`, `notion-fetch`, `get_design_context`), so a shared generic name such as `search` or `authenticate` makes no twin: the deny names that tool to call instead, and the same call is allowed after this one refusal (`base.mcpSoft`), so a connector that needs sign-in strands nobody. A server still on Atlassian v1 (it lists a v1 name) is never the twin for `editJiraIssue` or `addOrEditJiraIssueComment`. A tool list that fails lets the call run |
| v1 markdown writes | `editJiraIssue` and `addOrEditJiraIssueComment` (or the v1 `addCommentToJiraIssue`) on a server that is not base's and still lists an Atlassian v1 tool name, in the main loop and in subagents | every such call while base's own `atlassian` server serves the tool: v1 takes no markdown string for a rich-text field and may store the markup literally. The deny names base's v2 tool to call instead |
| reader writes | the Atlassian write tools (Jira, JSM, Confluence, Bitbucket, Loom, Goals, Projects, Teams, Focus, Talent, Capacity Planning, Jira Align, Teamwork Graph) and the Notion write tools of any MCP server (slim's and base's registered tools aside), in a subagent, `executeWrite` and `executeDestructive` among them, and the Atlassian v1 name of a renamed write | every write for `base:jira-reader`, `base:doc-reader` and `base:figma-reader`; every write but `editJiraIssue` and `addOrEditJiraIssueComment` for `base:jira-writer`; every write for a subagent with no `agents/<agent_id>.json` record (fail closed: the deny says `no agent-type marker for this subagent`); other agent types and the main loop are not limited. A probe of the file that fails lets the call run |
| reader scope | every MCP tool but slim's and base's registered ones, in a subagent of base's reader or writer types | a call on a server that lists no signature tool of the agent's vendors: `getJiraIssue` for jira-reader and the writer, `getJiraIssue` or `notion-fetch` for doc-reader, `get_design_context` for figma-reader (base's own server of that vendor always counts), so a connector the session holds for other work (a store, a docs editor, a browser) stays out of reach of a reader fed untrusted text. A tool list that fails lets the call run |
| storefront login | `browser_run_code_unsafe`, `browser_evaluate`, `evaluate_script` of any MCP server, in the main loop and in subagents | the first call in a session whose code fills or submits a storefront password gate (`.fill`, `.type`, a `.value =`, a form submit, a POST, a `password` FormData field): anywhere in code that names the gate (`storefront_password`, a `/password` form action, a `goto` or `fetch` to `/password`), or in the statement or variable that holds a password field (`[type=password]`, `[name=password]`, `#password`, `getByLabel` / `getByPlaceholder` / `getByRole('textbox', { name })` of Password; `/account/login` code is a customer login and runs), or on the element the call hands the code (`target` / `element` naming the password field, or an unnamed ref or `args` uid the code fills and submits): the deny carries the whole `references/storefront-login.md` route (`qa-stores.cjs … --field password`, the snapshot ref, `browser_type` / `fill`, verify) and no password; the guard line names the tool only, never the code. The next such call runs (`base.mcpSoft`), so no session is stuck. Code that only reads the page or checks `location.pathname` runs. Code loaded from a file (`filename`, `sourcePath`) is not read: a known ceiling |
| edit delegation | `Write`, `Edit`, `NotebookEdit` in the main loop (no `agentId`) on a file under the session root outside `.claude/`, while the rules marker names a model | refused with the `Agent(model: …)` pointer every time, unless the session already runs on that family or a cheaper one (haiku < sonnet < opus < fable), the developer ran `/base-edit-direct` this session, or `BASE_GUARD=0`; allowed edits are counted (`base.mainEdits`, the doctor's `delegate` row, one `delegate` log line per file). A main-loop Bash write (`sed -i`, redirection, `tee`, `git apply`, `patch`) not naming `.claude/`, `/tmp/` or `/dev/` is counted, never refused. The marker is read once per session id |
| drafter drafts | a main-loop read (no `agentId`) of a draft that the workspace's `.drafts.json` records as a drafter's — `.claude/tasks/<id>/steps-to-test.md`, `pr-body.md`, `jira-comment.md` — by `Read`, slim's `view`, a `Grep` that prints lines (`output_mode: content`; `files_with_matches`, the default, and `count` run) of the draft or of its workspace, `.claude/tasks` or `.claude` (a `glob` that names no recorded draft, such as `notes.md`, `*/tmp/*.md` or `!pr-body.md`, runs, the last of several that names the draft deciding; so does a `type` that takes in no markdown, unless a `glob` names the draft), or a Bash command that reaches one, whichever program prints it: by its path, through a variable it assigns, `$_` or a `for` over names, as a bare name after a `cd` into the workspace or in a session whose directory is there, in a heredoc a shell or an interpreter runs (`timeout 5 bash`, `npx tsx`, `uv run -` too) or a `while read` loop prints from, or by a glob a printing program gets (`cat <workspace>/*.md`, also through a `for` or `ls … \| while read` variable or `ls … \| xargs cat`, `cat $(ls …)`, `cat $(grep -l …)`) or a recursive `grep` / `rg` / `git grep` / `diff -r` of the workspace, `.claude/tasks` or `.claude` (`--exclude=pr-body.md`, or an `rg -g` / `--include` glob that names no recorded draft, lets it run). A path that starts in a variable the command does not set (`$W/pr-body.md`) or in a substitution (`$(ls -d <workspace>)/pr-body.md`) counts as that draft of every workspace of the project, and so does one whose work id is more than letters, digits, `_`, `.`, `-`, `*`, `?`, a set such as `[12]` or `[0-9]` and one level of `{a,b}` (a nested list, `{1..3}`, `[a-c]`, a reversed `[3-1]`, `${ID,,}`), even where it names unrecorded workspaces alone. A brace list of work ids in a command that also holds an operator with a comma (`${V,,}`, `${V:-a,b}`) counts as every workspace too. A search pattern or option value, a comment and a path `find` only prints are no read, nor is a draft given to a program that prints none of its text (`echo`, `printf`, `stat`, `realpath`, `file`, `touch`, `code`, `[ … -nt … ]`, also through a `for` variable). A bare name may also go to `rm`, `git status`, `git check-ignore`, `git add` (when nothing in the command prints what is staged, as `git diff --cached` does), a `cp` or `mv` whose copy the command never names again (into a directory: nor the draft's own name; a `$`, `*`, `?`, `[` or `{` outside a heredoc that is data counts as naming it), or a count in a substitution (`$(wc -c < pr-body.md)`); given the draft by its path, `rm`, `cp`, `mv` and these `git` commands are refused. In a heredoc an interpreter runs every draft path counts, one that is only text too. Not seen: a glob given to a program outside the list of printing ones (`node x.cjs <workspace>/*.md`), a brace list around `.claude` or `.claude/tasks` (before a work id that does not end in a substitution or in a variable the command does not set to plain text) or around the file name given to such a program, to `git show HEAD:` or to `bash -c` (`git show HEAD:<workspace>/{notes,pr-body}.md`), a quoted or escaped `-` between two digits of a set, in rising order, where it stands for the `-` of the work id (`A[0\-9]1`), a list of work ids with a quoted `}…{` around letters between the recorded id and another (`{B-2,x"}y{",<id>}`), a list of work ids in another letter case on a case-insensitive disk, a `./` before the recorded id in a list of work ids (`{<other id>,./<id>}`), a variable with an operator without a comma that holds `.claude`, `tasks` or `.claude/tasks` (before a work id that does not end in a substitution or in a variable the command does not set to plain text), or one in the file name or in the path of a glob or a recursive search (`${W:?}/<id>/pr-body.md`, `<workspace>/${F%x}.md`, `rg x .claude/tasks/${ID:?}`), a `${V,,}` in one of these places where only the changed value names the draft (`F=PR-BODY; cat <workspace>/${F,,}.md`) or that goes to a program outside the list, `git show HEAD:` or `bash -c`, an operator with a `/` on the workspace or the work id (`${W%/}/pr-body.md`, `.claude/tasks/${ID/a/b}/pr-body.md`), a `$(…)` work id in a command that is itself inside a `$(…)` (`X="$(cat .claude/tasks/$(echo <id>)/pr-body.md)"`), a draft named by its plain file name under the path of another checkout than the session's by a work id the guard cannot read, a brace list of ids beside an operator with a comma too: only the session project's records are asked (`cat /other-checkout/.claude/tasks/${ID:?}/pr-body.md`), a glob or a recursive search under a work id that is a variable the command does not set or a `$(…)`, or that spells the recorded id with a `{1..3}` (`cat .claude/tasks/$ID/*.md`, `cat .claude/tasks/$(git branch --show-current)/*.md`, `rg x .claude/tasks/$(git branch --show-current)`, `rg x .claude/tasks/A-{1..3}`), a recursive search or a glob by a program whose name holds a variable the command does not set or a substitution (`gr${E}ep -rn x <workspace>`, `$(echo grep) x <workspace>/*.md`), also in a loop, a recursive search over a brace list of whole folder paths (`grep -rn x {src,<workspace>}`), zsh's `**` where it matches no folder (`cat <workspace>/**/*.md`), a recursive search from above `.claude` (`grep -rn x .` at the repo root), a `find … -exec` or `find … \| xargs` that names no draft in its own directory, a bare name inside another program's quoted code, the arguments of a `set -- *` or a loop over a `$(…)` listing, a copy or a path saved to a file that a later call opens, a glob, a loop or a recursive search under a path that starts in a substitution (`W=$(git rev-parse --show-toplevel)/…; cat $W/*.md`), a `find` in a substitution or in front of `while read`, a path a Python heredoc joins (`f'{w}/pr-body.md'`) or parks without blanks and also writes (`p='<draft>'`, an edit). (`drafter-check.cjs` and a printf/echo receipt piped into it, `gh pr` / `gh issue` `… --body-file` or `-F`, `test -s`, `ls`, a `grep` that prints no line (`-c`, `-q`, `-l`, or piped straight into `wc -l`; a listing piped into anything but a text filter such as `wc` or `head` is a read), a count-only `wc -c` / `-l` / `-w` / `-m` of the one draft on stdin (`wc -c < <draft>`) or of file arguments (`wc -c <draft>`, also with `2>/dev/null` or into a text filter; piped into anything that may open the path it prints or save it (`tee l.txt`), redirected to a file, with `--files0-from` or without a flag it is refused, as is `cat <draft> \| wc -c`, a substitution, another reader in the command, and any command that could rebind `wc` or move `PATH`: a `wc` anywhere but at a command's head, a function definition, `alias`, `hash`, `eval`, `source` or `.`, `trap`, `enable`, `autoload`, `zmodload`, a zsh table entry (`functions[wc]=`), a variable set by `read`, `printf -v`, `declare`, `typeset`, `let`, `mapfile` or `${…=…}`, an `export`/`local` of a quoted or `$` name, and any `PATH` or `path` in the text; a quoted literal with no `$`, backtick or backslash among the arguments of `echo`, `grep`, `cat` or another command in `INERT_HEAD` is data and counts for none of these), a write to the path — `> <draft>`, `>> <draft>`, `>\| <draft>`, `tee <draft>` — a clipboard copy that prints none of it — base's `scripts/clipboard.sh --file <draft>` or `pbcopy < <draft>` as a whole stage, voided by the same rebinding words — and the bare assignment `P=<draft>` stay allowed; once a recorded draft went onto the clipboard, a `pbpaste`, `wl-paste`, `xclip -o` or `xsel -o` in that command or a later one of the session id is a read unless it is `pbpaste \| wc -c`). For a recorded draft the rule holds whenever base runs: on any model, with or without the rules marker. base alone writes `.drafts.json`, a map of file name to agent type: a `Write` or `Edit` by an agent whose type ends in `-drafter` adds the entry, and so does its Bash command for a draft whose mtime it changed: of those it names, or any when it names none, in every workspace when it reaches one by a glob or a joined work id, but not one that someone else's `Write` or `Edit` touched last; a whole-file `Write` by the main loop or another agent takes the entry out (their `Edit` or shell write leaves it). A draft with no entry — written by the session itself or another agent, or before base kept the record — and one whose record does not parse are free to read | refused with the drafter-rule pointer (the recorded agent; show its path, change it through the same agent, or a fresh one with `previous: <path>` when it no longer answers) every time — `/base-edit-direct`, a session on the delegate's family or cheaper and `BASE_EDIT_MODEL=0` do not lift it; only `BASE_GUARD=0` does, and it does not stop the recording. Each refusal counts in `base.mainEdits.refused` and logs one `guard` line |
| scratch path | the browser tools that take a file path (`take_screenshot`, `browser_take_screenshot`, `take_snapshot`, `get_network_request`, `browser_run_code_unsafe`) of any MCP server | a path outside the project (chrome-devtools also accepts its OS temp dir), or inside it outside `.claude/` (the task workspace's `tmp/`, `.claude/tmp/`, `.claude/base-tmp/`); in a git worktree, a path into the shared task workspace. `hooks/scratch-path-guard.cjs` decides against the project root the session launched in (`base.guardRoot`), names an absolute path to use instead and creates its directory. The tools' descriptions carry the rule too. `BASE_SCRATCH_GUARD=0` turns this one off |

base's playwright server writes its own files under `.claude/base-tmp/playwright`. When the guard
allows a write there, it adds `/.claude/base-tmp/` to `.git/info/exclude`. If a guard cannot run
(its script fails or times out), it lets the call through.

## Workspace

base resolves a work id and publishes its task workspace as `$.state` atoms (shared state values).
band draws them in its checklist and Log panes. Any plugin reads the atoms; only base writes them.

base picks the work id in this order:

1. The pinned id, when its `.claude/tasks/<id>/` exists.
2. The last ticket that a person's prompt named, or the workspace the main loop last wrote a file
   into, whichever came later. A Jira `/browse/` URL corroborates a key, and so does a project that
   already has a `.claude/tasks/<KEY>` dir. `UTF-8` or `SHA-256` alone does not, and neither does a
   key in the output of a `!` command that the prompt carries.
3. The branch's ticket key, then its kebab slug, when that workspace exists.
4. The newest `progress.md` written within 12 hours.

base keeps the pin and the last named ticket in `<log dir>/<session>/workspace.json` too, so a resumed
session (the same session id, after a restart of the app) goes on with them instead of the branch key.
A /clear forgets the ticket there as well.

The ids from rungs 3 and 4 are only guessed (`guessed: true`): the autosave levers wait until the
session touches that workspace.

base re-reads the workspace when a file in its root changes. It checks every 30 s, and at once after
a Write or Edit under `.claude/tasks/` or a Bash command naming the workspace that changed it. base resolves the work id again after a
`git checkout`/`switch`/`worktree`, a change of the session root (at the next 30 s check), a /clear, and every two minutes.

| Atom | Value |
|---|---|
| `base.progress` | the parsed progress.md of the work id (`{ workId, branch, hasWorkspace, done, total, current, rows, notesTail, mtimeMs, lastSavableMs, agentsSince, editsSince, stale, guessed }`), or `{ workId: null, branch }` |
| `base.savable` | this session's savable events, `{ atMs, kind: 'agent' \| 'edit' \| 'mcp', workId }`, at most 200 |
| `base.background` | the ids of background agents the main loop launched that have not stopped yet, at most 200 |
| `base.saved` | the ids of subagents that wrote a file in the workspace root and have not returned or stopped yet, at most 200 |
| `base.autosave` | the turn counter, its start, and the write the prompt line last fired for |
| `base.compactMarker` | the last `compact:` line the `PreCompact` hook wrote, adopted from `compact-marker.json`: `{ workId, notesMs, priorMs }`, so it never counts as a save |
| `base.pin` | the work id `/base-progress` pinned, or null |
| `base.lastKey` | the last ticket a person's prompt named this session; restored from `workspace.json` on a resume |
| `base.sessionId` | the session the atoms describe |
| `base.events` | base's log lines for band's Log pane, oldest first, at most 200: `{ atMs, kind, text }` |
| `base.started`, `base.checked` | the session id whose start line and install checks are done |
| `base.guardRoot` | the project root the session launched in, which the scratch-path guard measures against |
| `base.mcpSoft` | `{ sid, tools }`: base's own MCP tools the MCP guard refused once in session `sid` because another server serves the same tools, and `storefront login` once that guard refused login code, at most 200; a new session id starts empty |
| `base.swept` | the session id whose base-tmp and event-log sweeps ran |
| `base.dogfood` | dogfood mode's session: `{ sid, failMs, script, reportMs }` — the last plugin-script failure and the last `plugin_defect` report, mirrored to `dogfood-state.json` with `errors: [{script, line, ms}]`, the main loop's plugin-script failures since the last `plugin_defect` report (at most 50) |
| `base.mainEdits` | `{ sid, n, files, shell, refused, direct, copied? }`: this session's main-loop project-file changes outside `.claude/` (tool edits over at most 50 files, recognised shell writes), the edit guard's refusals, whether `/base-edit-direct` ran, and whether a recorded draft went onto the clipboard; another sid counts as none |
| `base.delegation` | `{ sid, model }`: the delegate model the rules marker of session `sid` names, read once per session id (null = no delegation) |

**Autosave.** A savable event is one of these, in the main loop: an Agent call that returned its
result, the stop of a background agent it launched, a Write / Edit outside `.claude/`, or an MCP
result over slim's 4 KB gate. An agent that wrote a file in the workspace root itself (a Write,
an Edit, or a Bash command naming the workspace that changed it) saved its own findings: its return
or stop is not one. Another agent's or the main loop's write does not cover it. The event belongs to the
work id that base published when it happened.

The workspace is `stale` when two things are true. First, no file in its root was written for 20
minutes, or for 5 minutes once the context window is 85 % full. A reader's `ticket.md` counts;
`tmp/` does not. Second, the newest savable event of its work id came after that write. A guessed workspace is
never stale. band's Compact reads the same flag, so it never saves into a guessed workspace either.

While the workspace is stale, autosave does three things:

- A person's prompt gets one context line that asks to save to notes.md. The line comes once until
  the next workspace write.
- A turn that did savable work and wrote nothing to the workspace is blocked at its stop. A turn
  without savable work of its own is never blocked, and launching a background agent is not savable
  work. It never happens when the stop hook is already active, and at most once per 3 turns.
- An auto-compact appends one `compact:` pointer line to notes.md. This line is not a save: the
  workspace stays stale, and the next prompt gets the line again.

The last two are command hooks (`conventions.cjs stop` and `precompact`), so they work on every login.
base's mod mirrors the workspace and the turn to `autosave-state.json`, and the hooks list the
workspace again before they act.

A workspace found from the branch or as the newest `progress.md` is guessed, and autosave leaves it
alone. The session adopts it with the first Read, Write or Edit under it, a Bash command naming
`.claude/tasks/<id>/`, a write into it, a prompt that names its key, or a pin. The three levers
apply from then on, and a /clear makes it guessed again.

`BASE_AUTOSAVE=0` turns the three off.

`/base-progress <work-id>` pins the work id that band's checklist shows. `/base-progress -` unpins,
and `/base-progress` alone names the pin. The checklist itself is band's `/band-progress`.

`base.events` has these kinds:

- `start`: base's version, once per session.
- `install`: slim is missing.
- `refuse`: a reader refused.
- `workspace`: the work id base now publishes, or `none` when base leaves every workspace.
- `title`: the session title base set (from `title.json`, adopted within 30 s).
- `guard`: a guard's deny, with the tool and the reason.
- `doctor`: the counts of a `/base-doctor` run.
- `defect`: in dogfood mode, a `plugin_defect` report (`<plugin>: <title>`) or a failed plugin
  script (`script failed: <basename>`).
- `delegate`: a main-session change to a project file the edit-delegation convention asked to
  delegate, one line per file.

band and slim write their own session, model, compaction, rate and compression lines. Each line
also goes to base's file on disk (Event log on disk).

## Event log on disk

Every Domaine plugin (slim, band, base, fe, qa, be, pm) writes the lines that it publishes to its own
file. So the origin of a line is on the line, written by that plugin, and nobody infers it from a
pane.

- **Where:** `$HOME/.claude/domaine/log/<session-id>/<plugin>.jsonl`. Examples are `base.jsonl`,
  `band.jsonl`, `slim.jsonl`, and a team plugin's own file, such as fe's `fe.jsonl`.
  `DOMAINE_LOG_DIR` (an absolute directory) replaces `$HOME/.claude/domaine/log`. The
  `<session-id>/` folder is still made under it. With neither (a cloud session), no file is written
  (the conventions markers go to their spare folder, Conventions). The log is never under the project.
- **Line:** one JSON object per line, oldest first:
  `{"ts":"2026-10-08T12:34:56.789Z","plugin":"base","version":"0.1.0","session":"<id>","kind":"guard","agent":"main","text":"Bash: a git hooks bypass"}`.
  `ts` is the event's time in UTC. `plugin` and `version` are the writer's own name and release.
  `agent` is the subagent type that caused the line, or `main`. `kind` and `text` are the line as
  `base.events` has it.
- **Start line:** the first line that a plugin writes for a session id is `start` /
  `<plugin> <version>`. This is also true under the new id that a `/clear` opens, where no session
  start runs. A session whose lines already hold a start line gets no second one. A module reload or
  a resume in a fresh process goes on from the file.
- **base's lines:** every `base.events` line, with `agent` always `main`. The first line of a
  session's file is `start` / `base <version>`. After a /clear (a new session id with no session
  start), base writes that line before the new session's first event.
- **Writing:** the engine has no append, so the whole file is rewritten after every line. The file
  holds at most 2000 lines or 256 KB, and the oldest lines drop first (past the cap, the start line
  too). A reload of the module picks up the file of the same session and goes on. A write that fails
  never reaches the hook. The first failure in a session toasts
  `base: event log not written: <reason>`.
- **Off:** `BASE_EVENT_LOG=0` stops base's file and its `base.events` lines alike.
- **Hook files:** base's command hooks and its mod share these JSON files in the same folder:
  `conventions.<plugin>.json` (the marker each plugin's `SessionStart` hook writes, base's rules part
  as `conventions.base.rules.json`; Conventions), `agents/<agent_id>.json` (the agent type as a
  JSON string, written by the `SubagentStart` hook, read by the MCP guard and the drafter rule), `dogfood-state.json` (base's mod
  mirrors `{sid, failMs, script, reportMs, errors}` after each dogfood update) and `dogfood-stop.json`
  (`{blockedMs}`, the failure whose stop the `Stop` hook already blocked), `autosave-state.json` (base's mod
  mirrors `{sid, workId, wsDir, stale, mtimeMs, lastSavableMs, agentsSince, editsSince, turn, startMs}` when it
  changes), `autosave-stop.json` (`{blockedTurn}`, the turn whose stop the `Stop` hook last blocked for autosave),
  `compact-marker.json` (`{workId, notesMs, priorMs}`, written by the `PreCompact` hook after its `compact:` line,
  adopted by the mod as `base.compactMarker`), `title.json`
  (`{sid, by, title, ts}`, written by the title command hook once it set a title, `by: "user"` without
  `title` when you had set one; base's mod turns a `by: "base"` file into the `title` line).
  `BASE_EVENT_LOG=0` does not stop them.
- **Clean-up:** base sweeps session folders whose newest file is older than 7 days. Its
  `/base-doctor` row `event-log` names the folder, and each file's line count and newest time. The
  other plugins never delete.

The sweep runs once per session, and again after a /clear, in the background. It sweeps
`$HOME/.claude/domaine/log` only; you clean a `DOMAINE_LOG_DIR` yourself. The sweep does not run when
that directory resolves anywhere but its own spelling (a symbolic link). It touches only folders that
are named like a session id and hold nothing but `*.jsonl` and `*.json` files. It skips the current session's
folder, and a folder that resolves anywhere but its own place under that directory. It deletes the
rest with `rm -rf`, because the engine's file API cannot delete.

## Session start

- **Install checks** run at the first prompt of each session. (slim registers its tools at its own
  session start.) Without slim's `mcp__slim__view` tool, base shows one line and one toast:
  `slim is not loaded — claude plugin install slim@domaine`.
- **Reader refusal**: while `mcp__slim__view` is missing, base denies a spawn of `base:jira-reader`,
  `base:figma-reader` or `base:doc-reader`. The deny reads `base: <agent> needs the slim plugin —
  claude plugin install slim@domaine`. It applies through the Agent tool and through any plugin's
  spawn. The writer and the reviewers run without slim.
- **Session title** is off unless `BASE_SESSION_TITLE=1`. On, the title is `<KEY> — <summary>`, cut at 100 bytes. The summary comes from the
  `# <KEY> — …` heading of `.claude/tasks/<KEY>/ticket.md`; without that heading, the title is the
  key alone. base takes the key from the branch's ticket key when the session starts and
  `.claude/tasks/` holds that key or another key of its project. Else base takes it from the first
  prompt you write that names a corroborated ticket. That is the ticket the prompt names most often
  (the first named on a tie), as the workspace resolver picks. base sets the title once per session. It keeps a title that you
  gave the session (`--name` at start, `/rename` later). The command hook `hooks/title.cjs` sets it
  on every login: `start` in the `SessionStart` group, `prompt` on `UserPromptSubmit`. Once
  `title.json` is in the session's log folder (Event log on disk), each later prompt's run exits
  at once.

- **base-tmp sweep** runs once per session, and again after a /clear, in the background. The session
  start never waits for it. It deletes files in `.claude/base-tmp` older than `BASE_TMP_TTL` hours
  (24 by default). Directories and symlinks stay. It also holds `base:jira-reader`'s downloads for a
  ticket read with no task workspace (`.claude/base-tmp/<KEY>/`); the download scripts add
  `.claude/base-tmp/` to `.git/info/exclude` the first time they write there.
- **Event-log sweep** runs alongside it. It deletes session folders under `$HOME/.claude/domaine/log`
  whose newest file is older than 7 days (Event log on disk).

## Doctor

`/base-doctor` checks the install. It prints one PASS / FAIL / SKIP / WARN row per check, the
counts, and the last 10 `base.events` lines:

| Row | Checks |
|---|---|
| `node`, `platform` | Node 18 or newer; native Windows is refused (the scripts need bash) |
| `manifest`, `hooks`, `scripts` | the manifest's version, a plugin name the engine loads a hooks module for (`core` and `engine` are its own), its `slim` dependency, the hooks module files, then the command-hook events (`; command hooks: SessionStart ×3, UserPromptSubmit, SubagentStart, PreCompact, Stop`; FAIL `command hook script missing: <path>` for a `${CLAUDE_PLUGIN_ROOT}` path not under the root), the scripts' exec bits |
| `slim` | slim installed (user scope or this project) or claude.ai-synced (`slim@synced`), and enabled — else `claude plugin install slim@domaine` |
| `base-tmp` | `.claude/base-tmp`: files, size, how many the next sweep removes, whether git ignores it |
| `event-log` | this session's event-log folder and, per `<plugin>.jsonl` there, its line count and newest `ts`; no folder yet passes (a /clear's new session has none before its first line); a folder with no file warns (every write failed) unless `BASE_EVENT_LOG=0` |
| `copy:<name>` | only for a Domaine plugin with both an install record and a claude.ai-synced copy (`<config dir>/plugins/synced/<account>/<name>[~g<N>]/`, the highest generation): which copy this session loaded (base: its own root, its cache dir's `.in_use` marker included; the others: the one cache version dir whose `.in_use/<pid>` names the Claude Code process that holds base's root, shown as `(its .in_use marker)`, else the version on their `start` line in this session's `<plugin>.jsonl` — the dogfood versions line's rule) and both versions and paths; with neither: `no start line from <name> in <log dir>: the loaded copy is unknown`. WARN when the held copy is not the install: `this session runs <name> <v> (its .in_use marker), older than the install <v2>; … — restart the session to load <v2>`. WARN when the synced copy is older, as a session that loads it (the Claude desktop app, a claude.ai cloud session) runs the older build: `re-sync <name> from claude.ai (upload the <version> build) or turn it off with "<name>@synced": false in settings.json enabledPlugins`; PASS for the same version, a newer synced copy or one turned off. When base itself runs from such an older synced copy, the SessionStart context says so too, right after the root line: `base: this session loaded the claude.ai-synced copy <v1> (<path>); the marketplace install is <v2> — …`. base run from the claude.ai account copy the Claude desktop app loads (`…/local-agent-mode-sessions/<org>/<user>/rpm/plugin_<id>`, outside any config dir) gets a `copy:base` row from that root and the install record of the config dir in use, synced copy or not: WARN when it is older (`the account copy is older and does not follow marketplace updates — re-upload base <v2> in claude.ai or remove the plugin there`), else PASS; the SessionStart line then reads `base: this session loaded the claude.ai account copy <v1> that the Claude desktop app loads (<path>); the marketplace install is <v2> — re-upload the plugin in claude.ai or remove it there` |
| `cache` | only when `<config dir>/plugins/cache/domaine/<name>/` holds a version no install record names: WARN, the stale versions per plugin and a pointer to `scripts/install.sh --prune-cache` (a plugin with no recorded version on disk, and a version a live session holds in `.in_use/<pid>`, are left out) |
| `delegate` | PASS `edit delegation: sonnet (work login, Claude Team)` (or `opus (personal login, Claude Max)`, `(BASE_EDIT_MODEL)`, `(api-key session)`, `(no login record)`); SKIP `edit delegation: off (BASE_EDIT_MODEL=0)`; the command adds `; this session: <n> tool edit(s) in <m> file(s), <k> shell write(s)[, <r> refused]` |
| `switches` | only when a `BASE_*` switch holds a value outside its domain in Environment switches (an on/off switch set to anything but `0` or `1` — `BASE_BROWSER_HEADED` among them, an unknown `BASE_FIGMA_SOURCE`, a `BASE_EDIT_MODEL` other than opus, sonnet, haiku or 0, a `BASE_TMP_TTL` that is not hours, a `BASE_SHOPIFY_VALIDATE_TIMEOUT` outside 1-600 seconds, a `BASE_DOGFOOD_REPO` that is not `<owner>/<repo>`): warns with the value the reader falls back to |
| `zsh-glob` | only when the login shell (`SHELL`) is zsh: PASS `nomatch is off in <file>` when `.zshenv` or `.zshrc` (under `ZDOTDIR`, and home) has `setopt nonomatch` / `setopt no_nomatch` / `unsetopt nomatch`; else WARN with the fix — one unmatched glob such as `--include=*.liquid` otherwise fails the whole Bash tool command (`no matches found`); never a FAIL |
| `slim-live` | what this session loaded: slim's `mcp__slim__view` tool registered |
| `conventions` | this session's markers (Conventions): PASS `SessionStart command hook (<source>): base core+rules, fe, qa, be, pm` for the Domaine plugins settings enable, that left a marker, or whose `<plugin>.jsonl` is in the log folder (a claude.ai sandbox's synced plugins have no settings entry); WARN names such a plugin with no marker, `(enabled)` or `(loaded)`; FAIL after the first prompt when no marker is there; SKIP before the first prompt; the markers are read from the log folder and the spare folder; the detail ends `(login: <label>, <login file>)` from base's core marker (`work`, `personal`, `synced sandbox` for a claude.ai-synced base whose login file names no org type, else `unknown`) |
| `defects` | only in dogfood mode: PASS `none in 7 days`, WARN `<N> in 7 days, newest <title>` — the reports of the home index and this project's `.claude/plugin-defects/` |
| `mcp:<server>` | each MCP server of base's manifest connects; sign-in needed fails with the `/mcp` pointer; `figma-dev-mode` (the Figma desktop app's local server) only warns; a connected `atlassian` that still lists an Atlassian v1 tool name (a session started before the v2 endpoint) warns `…, but it lists the Atlassian v1 tools (removed 2027-03-01) — restart Claude Code, then sign in to it again through /mcp`. For `atlassian`, `notion-mcp` and `figma-dev-mode`, a server that is no plugin's and lists the same signature tool (`getJiraIssue`, `notion-fetch`, `get_design_context`) is a twin: a connected row adds `— <twin> takes precedence`, a row that did not connect only warns, `<detail> — <twin> serves the same tools and takes precedence` |
| `connectors` | PASS `Atlassian: <server>; Notion: <server>; Figma: <server>`, the twins found, spelled as the tool names show the server (`mcp__<server>__…`); WARN with the same list when an Atlassian twin still lists a v1 tool name, `— <server>: it lists the Atlassian v1 tools (removed 2027-03-01); remove the connector and add it again from Claude's connector directory`; SKIP `none attached — base's own servers serve Jira, Notion and Figma`; SKIP `the tool list did not answer` when `$.tool.list()` fails (the `mcp:<server>` rows then name no twin) |

The rows up to `switches` come from `scripts/doctor.cjs`. You can also run it by hand:
`node <base plugin root>/scripts/doctor.cjs [--project <dir>] [--log-dir <dir>]`. It exits 1 when a
row fails. By hand, its `event-log` row reads the newest session folder, unless `--log-dir` names
one. The session rows need the command. Each run writes one `doctor` line to `base.events`.

## Dogfood mode

Dogfood mode turns every session into a test run of the Domaine plugins (slim, band, base, fe, be,
qa, pm), which are development builds. When dogfood mode is off, nothing in this section exists.

There are two ways to turn it on:

1. Set `BASE_DOGFOOD=1` in `~/.claude/settings.json` → `env`. Use this on a machine of yours, or in
   a cloud environment's variables.
2. Add your claude.ai account id to `plugins/base/dogfood.json` (`accounts`:
   `CLAUDE_CODE_ACCOUNT_UUID` → name). The file follows the plugin into every synced sandbox. This
   includes the claude.ai chat, where you cannot set a variable. Where that variable is unset (a
   local session), the hook and the mods take `oauthAccount.accountUuid` from the login file.
   `BASE_DOGFOOD=0` turns a listed account off.

- **Convention** `dogfood` rides the `start rules` command hook (Conventions). The hook and the mods decide the mode by one rule: `BASE_DOGFOOD` first, else
  the account (`CLAUDE_CODE_ACCOUNT_UUID`, else `oauthAccount.accountUuid` of the login file) in
  `dogfood.json`.
  It holds three things:
  - The plugins and versions. base reads its own manifest and the others from
    `installed_plugins.json`, else from a claude.ai-synced copy under `plugins/synced/`. A plugin that
    settings enable without a record is named without a version.
  - What counts as a defect: a script that failed or printed odd output, a hook or mod that threw or
    showed a notice, a skill that contradicts the code or itself, a doctor FAIL, wrong slim output,
    or a convention that is wrong for this host.
  - The rule. Report each defect (with `plugin_defect` where it is listed) before or while you work around it, never
    silently. The reply carries `Plugin defect: <title> → <path>`. Offer a GitHub issue, but never
    file one unasked. Where nothing draws (for the hook, `CLAUDE_CODE_ENTRYPOINT` `sdk-*` or
    `CLAUDE_CODE_REMOTE=true`), the rule says to paste the report instead (see below). Never put a
    secret, token or storefront password in a report.
- **Tool** `mcp__base__plugin_defect` is registered at session start. Subagents get it too; an agent with a
  `tools:` allowlist names it (`base:bug-hunter`, `base:change-reviewer`). Its fields:
  - `plugin`: one of the seven.
  - `kind`: `skill`, `script`, `hook`, `mod`, `doctor`, `output`, `docs` or `other`.
  - `title`: one line, 120 characters.
  - `path`: `file:line`, or empty.
  - `observed`, `expected`, `reproduce`.
  - `evidence`: cut at 2 KB, and the report says so.
  - `suspect`: `plugin`, `project` or `unsure`.
  - `github`: default false; true where nothing draws.

  The tool treats every field as data. It strips control characters. Observed, Expected, Reproduce
  and Evidence sit in fences that no field text can close. The file name comes from the date, the
  plugin and a slug of the title (`[a-z0-9-]`, 40 characters). The tool writes nowhere else.
- **Report** goes to `<project>/.claude/plugin-defects/<YYYY-MM-DD>-<plugin>-<slug>.md`, with `-2`,
  `-3` on a clash. Its frontmatter is `plugin`, `version`, `kind`, `suspect`, `date`, `session`,
  `work_id`. Its sections are Observed, Expected, Reproduce, Evidence and Environment. The tool fills
  Environment itself: the project root, the git remote, branch and commit, the plugin versions, base's
  own root, the surfaces, the Claude Code version, the session and the work id. A plugin's version is
  the one it loaded (its `start` line in this session's log), with `(installed <version>)` beside it
  when the install record differs; base's root carries `(the claude.ai-synced copy)` when it is one,
  so a report against a stale synced copy is told apart at triage.
- **Index** `~/.claude/plugin-defects/index.md` has one line per report:
  `- <date> <plugin> <title> → <absolute path>`. The tool skips it without a writable home (a cloud
  session). When the index exists but does not read, the tool leaves it whole and the result says so.
- **GitHub**: `github: true` runs `gh issue create --repo <repo> --title '[<plugin>] <title>' --body-file
  <report>` and returns the URL. `<repo>` is `BASE_DOGFOOD_REPO`, else the github marketplace that
  base was installed from. The tool reports a gh failure in the result and never retries it.
- **Subagents** also get the `dogfood` section from the `SubagentStart` hook, because any agent may run a plugin
  script. A subagent's failed plugin script nudges and logs, but does not block the main loop's stop.
- **Nudge**: a Bash command can run a plugin script and fail. A plugin script is
  `plugins/<name>/scripts/…` of the seven, or their `scripts/` under the plugin cache or the synced
  copy (`plugins/synced/<account>/<name>/`) of any config dir named `.claude*`.
  A failure is an error result, or `Error` in the stderr. The result then gets one line for the model,
  `base dogfood: a plugin script failed — report it with plugin_defect (not among your tools: in your reply) before working around it`,
  and a `defect` event. In the main loop, the mod appends each failure to the `errors` of
  `dogfood-state.json` (`{script, line, ms}`, cleared by a `plugin_defect` report), and the `Stop`
  command hook (`conventions.cjs stop`) blocks once per newest unreported failure with
  `base: <n> plugin script error(s) this session are not reported — report each with plugin_defect or say why not: <script> (<first error line>), …`
  and notes it in `dogfood-stop.json`. A designed refusal is not a failure, so it gets no nudge. A refusal is output whose
  `error=` lines all name a refusal, or, with no `error=` line, a `<script stem>: …` line (a base
  script's die). A refusal is the caller's input or usage (`usage`, `unknown_arg`, `missing_value`,
  `--env requires …`, `invalid_store`, `from_file_invalid_json`, `upload_rejected`, …), a guard (`*_refused`,
  `*_mismatch`, `settings_drift`, `ambiguous_env`, `not_applied`, …), something named that is not
  there (`theme_not_found`, `variables_file_not_found`, …) or a credential not set up
  (`no_admin_token`, `no_theme_token`, `no_jira_credentials`, `no_figma_token`). Every other `error=`
  reason is a failure: a missing tool or plugin file (`jq_not_found`, `shopify_cli_not_found`,
  `common_lib_not_found`), a credential set but rejected (`invalid_admin_token`), a remote call (`http_*`,
  `gql_errors`), or the script's own work (`*_failed`, `*_unverifiable`). `Error` in the output
  always makes it a failure, the host's own `Error: Exit code N` line aside. When the script is not the line's last command (`script; echo done`,
  `script | head`), the exit code is not its own: a failed result with a crash the script's own
  trace names (`Error` with a stack frame `<script>:12`, or a shell's `<script>: line 12:`), or a
  failure `error=` line even at exit 0, nudges, logs and arms the stop like any other failure; another
  command's `Error` (tsc, a husky hook) does not. A failure `error=` line counts at exit 0 for a
  script that ends the line too. A trailing `2>&1` still counts as last. A call the
  permission layer denied (the auto mode classifier, a rule, the user, or headless `claude -p`, cron
  and cloud: `This command requires approval`, `Claude requested permissions to …`) never ran: no
  nudge, whether or not the result is flagged an error. The Stop block quotes each script's first
  failure `error=` line, else its first `Error` line, else its first output line, never the host's
  `Exit code N` line.
- **`/base-defects`** lists the index newest first, then this project's `.claude/plugin-defects/`.
  The doctor's `defects` row counts the last 7 days.

**Where nothing draws** (claude.ai/code, `claude -p`), the report file and `~` end with the session.
There the tool still writes the file and returns the whole report in a fenced block. It also files
the GitHub issue, unless the call passes `github: false`. The result says when gh is missing or
fails. The convention tells the model to paste the whole report into its reply under the
`Plugin defect:` line, and to write that report itself when no `plugin_defect` tool is listed (some
cloud sessions lack base's tool server). That line then ends `→ in this reply`, since no file was
written. The owner then copies it into a session in the plugin repo.

To read the reports from the plugin repo, start at the index. It names every report on this machine
by its absolute path. Each file stands alone: Reproduce and Environment say where and on which
versions. The frontmatter sorts the reports by plugin, kind and suspect.

## Environment switches

Every switch base reads has a row here; set it in `~/.claude/settings.json` → `env`.

| Variable | Default | Effect |
|---|---|---|
| `BASE_EVENT_LOG` | on | `0` keeps `base.events` empty and writes no `base.jsonl`, the adopted `title` line included: band's Log pane shows no base line |
| `DOMAINE_LOG_DIR` | `~/.claude/domaine/log` | Where every Domaine plugin (slim, band, base, fe, qa, be, pm) writes its event log on disk: `<dir>/<session-id>/<plugin>.jsonl`, one JSON line per event. An absolute directory; the `<session-id>/` folder is still made under it. Without it and without `HOME` (a cloud session) no file is written. `hooks/conventions.cjs` writes its markers and reads the dogfood files there too (Event log on disk) |
| `CLAUDE_CONFIG_DIR` | `~/.claude` | read, never set, by `scripts/doctor.cjs` and `hooks/conventions.cjs`: the Claude Code config directory whose `plugins/installed_plugins.json` (else the claude.ai-synced copy under `plugins/synced/`) and `settings.json` the `slim` row and the dogfood versions line read; dogfood mode reads the marketplace repo from its `plugins/`; the hook reads the login file `<dir>/.claude.json` (`~/.claude.json` when the directory is `~/.claude`, empty or relative) for the doctor's login label, the dogfood account and the edit-delegation model |
| `CLAUDE_CODE_ACCOUNT_UUID` | — | read, never set: the claude.ai account id of the session (set by the host in every claude.ai sandbox); dogfood mode is on when `plugins/base/dogfood.json` lists it (Dogfood mode); unset, `hooks/conventions.cjs` and base's mods take `oauthAccount.accountUuid` from the login file |
| `TMPDIR` | `/tmp` | read, never set, by `hooks/conventions.cjs` and base's mods: `<dir>/domaine-log/<session-id>/` is the spare folder of the conventions markers and the `agents/` records where the log folder is missing or not writable (Conventions) |
| `CLAUDE_PLUGIN_ROOT` | — | read, never set, by `hooks/conventions.cjs`: the plugin root the host runs the command hooks from, named in the root line (unset, the script's own parent); never used to find the config directory, as it can be a marketplace source folder |
| `CLAUDE_CODE_ENTRYPOINT` | — | read, never set, by `hooks/conventions.cjs`: `sdk-*` (`claude -p`, the SDK) picks the dogfood rule for a session no surface draws |
| `CLAUDE_CODE_REMOTE` | — | read, never set, by `hooks/conventions.cjs`: `true` (a claude.ai cloud session) picks the same rule |
| `BASE_GUARD` | on | `0` turns every guard off: the attribution and git-hooks guards on Bash, the scratch-path guard, the MCP precedence, v1 markdown-write and reader-write guards, and the edit-delegation refusal (the count stays) |
| `BASE_DOMAINE_OWNERS` | — | extra GitHub owners (client orgs) whose repos count as Domaine repos besides `meetdomaine` and `domaine-*`: comma- or space-separated, any case. `hooks/conventions.cjs` reads the origin owner at `SessionStart`; in a Domaine repo the no-attribution sentence is on and the attribution guard denies a `Co-Authored-By` trailer |
| `BASE_LEAN` | on | `0` drops the lean-code convention from the `SessionStart` command hook (`start rules`) and from code-writing subagents (`SubagentStart`) |
| `BASE_BROWSER_HEADED` | off | `1` starts the `chrome-devtools-mcp` and `playwright` servers with a visible Chrome window; off, `scripts/browser-mcp.cjs` adds `--headless` (MCP servers) |
| `BASE_SCRATCH_GUARD` | on | `0` turns the scratch-path guard off: the browser tools write wherever their path points |
| `BASE_STE` | on | `0` drops the writing-style convention (ASD-STE100) from the `SessionStart` command hook (`start rules`), and from the drafters' subagent share |
| `BASE_EDIT_MODEL` | from the login | `opus`, `sonnet` or `haiku` (any case, trimmed) forces the model the edit-delegation convention and the edit guard name; `0` drops both; any other value is read as unset (the doctor's `switches` row warns) |
| `ANTHROPIC_API_KEY` | — | read, never set or printed, by `scripts/edit-delegation.cjs`: present while the login record has no `oauthAccount`, the session counts as an api-key session and delegation picks sonnet |
| `BASE_FIGMA_SOURCE` | `auto` | `base:figma-reader`'s source ladder: `auto` tries the Figma MCPs, then the REST API; `mcp` never uses the token; `rest` skips the MCPs. Process environment only |
| `BASE_SESSION_TITLE` | off | `1` turns the title command hook (`hooks/title.cjs`) on; off, the session title stays Claude Code's |
| `BASE_TMP_TTL` | `24` | hours a file in `.claude/base-tmp` lives before the session sweep deletes it; `0` turns the sweep off |
| `BASE_DOGFOOD` | off | `1` turns dogfood mode on, `0` turns it off for an account `dogfood.json` lists (Dogfood mode): the `dogfood` convention (the `start rules` and `SubagentStart` command hooks), the `plugin_defect` tool, the nudge and the one blocked stop after a failed plugin script (the `Stop` command hook), `/base-defects`, the doctor's `defects` row. Off, none of them exists |
| `BASE_DOGFOOD_REPO` | the marketplace repo | `<owner>/<repo>` a `plugin_defect` call with `github: true` (or, where nothing draws, without `github: false`) files its issue in; unset, the github repo of the marketplace base was installed from (`known_marketplaces.json`), and without one the tool asks for this switch |
| `BASE_AUTOSAVE` | on | `0` turns the workspace autosave levers off: the stale-workspace line on a prompt, the block at turn end (at most once per 3 turns; the `Stop` command hook reads it), the `compact:` marker before an auto-compact (the `PreCompact` command hook reads it), the `autosave-state.json` mirror. `base.progress` still carries `stale` |
| `BASE_CLIPBOARD` | on | `0` makes `scripts/clipboard.sh` answer `result=unavailable` (`error=disabled`, exit 3) without probing a clipboard tool: the Sidekick relay prompt stays in the chat only |
| `BASE_SHOPIFY_VALIDATE` | on | `0` makes `scripts/shopify-validate.cjs` answer `result=unavailable` (`error=disabled`, exit 3) without spawning the server |
| `BASE_SHOPIFY_VALIDATE_TIMEOUT` | `90` | seconds `scripts/shopify-validate.cjs` waits in all (the first `npx` download included) before it answers `error=timeout`; 1-600, another value is read as `90`; `--timeout` outranks it |

The fetchers read their credentials from the process environment first. Else they read the
project's gitignored `.env` (the cwd's when present, else the git toplevel's); `--env <file>` names another file. The credentials are:

- `JIRA_EMAIL` + `JIRA_API_TOKEN`: a read-only scoped Atlassian token (`references/jira-attachments.md`).
- `JIRA_SITE`: default `meetdomaine.atlassian.net`.
- `FIGMA_TOKEN`: a read-only Figma token (`references/figma-rest.md`).

Agents never read `.env` themselves.

## Tests

`tests/mods-sim.sh` runs `claude plugin validate --strict plugins/base` and
`claude plugin test plugins/base` with every other plugin. The second command runs the kit tests in
`plugins/base/hooks/mods/tests/`. The scripts and texts have their own suites:

| Suite | Covers |
|---|---|
| `tests/base-guards-sim.sh` | `hooks/scratch-path-guard.cjs` as the mod runs it: the verdicts, the remediation paths, the launch root, worktrees, the exclude stamp of `scripts/scratch-hygiene.cjs` |
| `tests/no-verify-bypass-matrix.sh` | `hooks/no-verify-bypass.sh`: every bypass row blocked, every legitimate command allowed; the H rows, and the script's own rows once more, put `hooks/mods/guards/heredoc.ts` in front of it, as the mod does (skipped on a Node that cannot strip types); the `gap-` rows pin the accepted gaps; the refusal names what matched |
| `tests/base-refs-lint.sh` | no legacy-plugin, host or old-compressor name in plugins/base; every MCP server, cited path, agent, skill, command, `BASE_*` switch and markdown link resolves, the readers and the writer deny base's own servers' write tools, the base servers and built-ins their role leaves out, and the MCP guard holds both write lists, and so does every team plugin's path, skill or agent the shared text names (`<fe root>/…`, `/qa:preflight`) |
| `tests/base-jira-attachments-sim.sh` | `scripts/jira-attachments.sh` against a fake curl: credentials, gates (the `.claude/base-tmp/` no-workspace dir stamped once), caps, cache, videos kept whole, the transport retry |
| `tests/base-external-screenshots-sim.sh` | `scripts/external-screenshots.sh`: the allow-list, redirect hops, `og:image` resolution, the format from the bytes, cache, pacing, no resample |
| `tests/base-figma-rest-sim.sh` | `scripts/figma-rest.sh`: the token, the modes, `--policy`, the cache, retries, the out-dir gate |
| `tests/base-storefront-overlay.mjs` | `scripts/storefront-overlay.js` in a vm on a stub DOM, loaded both ways the MCPs load it: the removals, the kept password gate, `covering` (open shadow roots included), every probe answer, a form's clobbered `.id`, and no login-guard `ACT` pattern in its code |
| `tests/base-responsive-sweep.mjs` | `scripts/responsive-sweep.js` in a vm on a stub DOM, loaded both ways the MCPs load it: the width list, each finding kind and its false-positive guards, the selectors (a form's clobbered `.id`, `host >> element` in open shadow roots), the range table and its row and byte caps, and no login-guard `ACT` pattern in its code |
| `tests/hooks-sim.sh` (DH block) | `hooks/conventions.cjs` as the host runs each `hooks/hooks.json` command: the envelopes, the two start parts and their switches, the 9,000-character cap, the markers, the versions line, the rule variant, the login label, the edit-delegation section and marker field per login kind, the subagent share (drafters included) and its `agents/<agent_id>.json` record, the dogfood `Stop` block, the autosave `Stop` block and its combination with the dogfood one, the `precompact` line and `compact-marker.json`, the text file; `hooks/title.cjs` `start` and `prompt`: the corroborated key, the person's title kept, the one shot, the switch, a bad session id, the 100-byte cut |
| `tests/helper-parity-sim.sh` | the helper copies across plugins, and `hooks/title.cjs`'s key helpers against `hooks/mods/workspace/workid.ts` by behaviour |
| `tests/base-doctor-sim.sh` | `scripts/doctor.cjs` against sandbox plugin roots, homes, projects and log folders: every row's verdicts (the `delegate` row per login kind and override), `--json`, `--log-dir`, Windows |
| `tests/base-scripts-sim.sh` | `scripts/worktree-setup.sh` against scratch git repos (branches, ports, removal guards, the `--copy` list, the `settings.local.json` registration) and the `scripts/scratch-hygiene.cjs` sweep, and `scripts/edit-delegation.cjs` (the model per login record, credit gate and override), and `scripts/browser-mcp.cjs` against a fake server (`--headless` unless `BASE_BROWSER_HEADED=1`, stdio, exit code, signals, the manifest entries) |
| `tests/base-review-flow-sim.sh` | `scripts/review-scope.sh` against scratch git repos: the base, the merge-base, the hash over tracked and untracked work, the build-dirtied exclusion, the `--check` marker verdicts (fresh / stale / other-branch / none, read-only, per worktree), bash 3.2 |
| `tests/base-qa-stores-sim.sh` | `scripts/qa-stores.cjs`: `list`, `get` (JSON and `--field` raw values, a missing field prints nothing, an unknown field is a usage error), `find`, `set`, `unset`, `path`, file and dir modes, the password printed by `get` only |
| `tests/base-shopify-validate-sim.sh` | `scripts/shopify-validate.cjs` against a fake `npx` on `PATH`: the handshake and the constant prompt, valid / invalid, stray frames, every unavailable shape incl. `server_exited_early` and its `_npx` dir, the one `_npx` cache reset and retry (answering, and exiting early again), a plain `INVALID` status, the timeout and the kill after the server spoke, no kill while `npx` still installs, `BASE_SHOPIFY_VALIDATE=0`, usage; `SIM_LIVE=1` adds two cases against the real server |
| `tests/base-clipboard-sim.sh` | `scripts/clipboard.sh` against fake clipboard tools on a built `PATH`: `pbcopy` first, the `xclip` and `xsel` arguments, a failing tool (`copy_failed`, the next not tried), no tool, empty stdin and file, `--file`, `BASE_CLIPBOARD=0` (no tool run) and `1`, the usage errors, `--help`, no temp file left, the text never on stdout or stderr |

[ARCHITECTURE.md](ARCHITECTURE.md) tells how the pieces fit: the mods, the atoms that band reads,
and why some checks stay scripts.

## Licence

MIT, as the repository ([LICENSE](../../LICENSE)).
