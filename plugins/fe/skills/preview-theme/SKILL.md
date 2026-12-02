---
name: preview-theme
description: >
  Create or refresh an unpublished Shopify preview theme from the current branch. Use when asked to
  create / spin up / refresh / redeploy / rebuild a preview theme or push a fix to one; a bare theme
  id means refresh.
argument-hint: "[create|refresh] [theme-id|preview-url] [--name \"[TICKET] …\"] [--reuse] [--duplicate-of <theme>] [--brand <b>] [--no-build] [--store <handle>]"
arguments:
  - name: mode
    description: create | refresh. Omitted → auto-routing (see Route the mode).
  - name: theme_id
    description: Numeric id of an existing preview theme — implies refresh (a gid or a name is refused).
  - name: jira_keys
    description: Jira key(s)/numbers to derive the create name from (e.g. ELC-126, or "299 307 309"). Optional.
  - name: theme_name
    description: Explicit preview theme name — overrides derivation from jira_keys.
  - name: preview_path
    description: Storefront path to deep-link the preview to (e.g. /products/group-lipglass). Optional.
  - name: build_overrides
    description: --no-build (developer already built) / --build-script <name> (a package.json script other than `build`). Optional.
allowed-tools: Read, Glob, Grep, Bash(${CLAUDE_PLUGIN_ROOT}/scripts/create-preview-theme.sh*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/worktree-theme.sh*)
---

# Preview theme (create / refresh)

Both modes wrap `<fe root>/scripts/create-preview-theme.sh`. It is the same script `/fe:create-pull-request` uses — running this skill is a good way to
test the mechanics in isolation. **create** builds a named, **unpublished** theme = your branch's code (built
locally) + the dev theme's customizer settings. **refresh** redeploys the branch's code
into an existing preview **without touching its customizer settings** — everything except
`config/settings_data.json`, `templates/**/*.json`, and section groups `sections/*.json`
is pushed, so the content a reviewer configured stays put. Full contract:
`<fe root>/skills/create-pull-request/reference/preview-theme.md`. Every run's output — the
workspace lines, the `warn=`/`overlay=` verdicts, each `error=` and the page deep-link formulas —
is read per the errors reference, `<fe root>/references/preview-theme-errors.md`: its **Reading a
create/refresh result** section after every run, one key's entry when a run warns or fails (here:
Grep the key in its `##` headings with line numbers, then Read from that line to the next heading),
**Page deep-links** when a deep-link is needed — never the whole file.

When this checkout is a `git worktree` — or anything else already holds port 9292 — its dev
server has to start on the theme the workspace's `notes.md` records as `session-theme:` and
the port it records as `dev-port:` — the start command is the one
`<fe root>/references/session-theme.md` step 5 gives for this checkout's profile
(`foundation`, session line `fe project profile: foundation`: `npm run dev -- --theme <id> --port <N>`)
— otherwise it silently collides with the main checkout's server or overwrites the shared dev
theme. A worktree fresh from `/base:worktree` runs **In a worktree** below first.

> **Security:** the Theme Access token lives in `shopify.theme.toml`. **Never read that
> file** — the script consumes the token inside the `shopify` subprocess and never prints
> it. Pass nothing secret on the command line.

## Route the mode

- Explicit `create` / `refresh` → that mode.
- A bare **theme id** → **refresh** that theme.
- **Which store:** a preview URL (or store) the developer gives whose `*.myshopify.com` host is not
  the `store=` the script reports → add `--store <that handle>` to every call (brands often have a
  store per region; a custom-domain URL → ask which store; a theme id with no store named →
  `<fe root>/scripts/theme-json.sh locate <id>` prints its `store=`). There plain `create` is refused
  (`error=overlay_store_mismatch`) — refresh an existing theme, or make a NEW preview with
  `create --name "<name>" --duplicate-of <a theme on that store> --store <that handle>` (below). Never fall back to a raw
  `shopify theme push`.
- A copy of another store's theme: `create --name "<name>" --duplicate-of <theme> --store <store>
  [--brand <b>]` (brand = a directory name under multi-brand/brands/, e.g. jo-malone, never a
  ticket's short code), never with `--reuse`: a copy is always a new theme and the script refuses the
  pair (`error=duplicate_reuse_conflict`); a copy that exists already → refresh it. Never run
  duplicate / build / push / poll by hand, the script owns that.
- Neither: a preview-theme id for this ticket is already known (the workspace `notes.md`
  `session-theme: <id>` line **wins** — that is this work stream's theme, refresh it rather
  than creating a second one; then the conversation, the PR preview table, a preview URL's
  `?preview_theme_id=<id>`, an admin `/themes/<id>` URL) → **refresh** it; otherwise →
  **create**. The
  developer's wording wins over the default ("update/refresh/push the fix" → refresh —
  ask for the id if unknown, pointing at the sources above; never guess an id).
- The modes are NOT interchangeable: `create --reuse` re-overlays the dev theme's
  settings onto the existing theme; `refresh` preserves the theme's settings. When the
  reviewer may have configured content on the preview, refresh is the safe choice.

## Steps — create

1. **Detect.** Run `create-preview-theme.sh info`. **Success** → show the detected `store`,
   `dev_theme_id`, and `dev_theme_name` (and `brands=` when `info` prints it — step 4 then needs `--brand`). Any `error=` line → the errors reference's
   **`error=` outcomes**, and never read the toml yourself. (`create-preview-theme.sh --help`
   prints the full call shape from the script itself.) **The section is on that store?** For
   each section type the branch changes, `<fe root>/scripts/theme-json.sh where-used <type>`
   with the `--store` this run uses (the live theme's templates and section groups). `count=0`
   → ask the developer before step 4 — create anyway, or the store that has it: the preview
   would show nothing to review on this store.
   A block type: `theme-json.sh get --theme <live id> --file templates/<name>.json
   --strip-comments --out <tmp>/<name>.json` and `jq` it for `"type": "<type>"`.
2. **Decide the name.**
   - If `theme_name` was given, use it verbatim.
   - Else if `jira_keys` were given (or the branch or task workspace carries the key), derive
     it by swapping the `[DEV]`/role prefix of `dev_theme_name` for the key(s): one key →
     `[ELC-126] Kever | Domaine`; several → one bracket, prefix once, numbers slash-separated →
     `[ELC-299/307/309] Kever | Domaine`.
   - Else **ask** the developer for the name (or the ticket key(s) to derive it).
3. **Say it, don't ask it.** An unpublished preview of this branch is reversible: say in one
   line what runs (name, store, `--reuse` or `--duplicate-of`) and go on — the developer can still stop it. The
   only asks are step 1's `count=0`, step 2's underivable name, step 4's unclear brand, and a
   same-named theme no workspace records (`<fe root>/references/session-theme.md` step 2 →
   Same-named theme first, checked before step 4).
4. **Create.** Run `create-preview-theme.sh create --name "<name>" --reuse` (`--reuse` pushes
   into an existing same-named theme — the key and role name scope it to this ticket — instead
   of stacking a second one; drop it only when the developer asks for a separate theme). The
   copy of another store's theme (Route the mode) runs `create --name "<name>" --duplicate-of
   <theme> --store <store>` **without** `--reuse`.
   The repo has `multi-brand/brands/` (`info` prints `brands=`) → add `--brand <b>`. b is the `brand=` on
   this theme's `session-theme:` line, else ask the developer which brand the store sells (a name
   from `brands=`) — never guessed from the store handle or a ticket's short code. Without it the script refuses to build (`error=brand_required`). The script runs
   `npm run build`, pushes the built code (settings ignored), then overlays the dev
   theme's settings — pass `--no-build` if the developer already built, or
   `--build-script <name>` when the production build is a different `package.json` script —
   a script **name**, never a shell command (anything else is refused before any
   push). A checkout with no `package.json` (in it or any parent up to the repo root) takes
   neither flag — `--build-script` there is refused (`error=build_script_missing`) — the build
   is skipped (`built=skipped_no_package_json` + `warn=build_skipped_no_package_json`, exit 0)
   and the working tree is pushed as it stands. Dependencies never installed there
   (a fresh worktree) → `error=no_node_modules`, before any push: `npm ci`, then re-run. **Any `error=` line** → report it plainly,
   then follow its entry in the errors reference — it names whether anything was pushed,
   whether retrying is right, and the recovery. Don't improvise one. An exit-0 run is not
   always reviewable (`overlay=partial` / `empty` / `unverified`): the reading section says
   which. With `--reuse`, `error=reuse_unverifiable` / `error=dev_theme_write_refused` follow
   the same two consents as refresh step 3 (never add `--allow-unverified` /
   `--allow-dev-theme` on your own).
5. **Report.** Print the resulting `theme_id`, `preview_url`, `editor_url`, `reused`,
   `built`, and — when it isn't `verified` — the `overlay=` verdict with its warn lines;
   `warn=build_dirtied=` per the reading section (its `notes.md` line too). If a
   `preview_path` is known, also give the page-deep-linked preview and the editor-on-template
   link (**Page deep-links**); path or template unknown → **ask, never guess**. Opening the
   storefront yourself: `<base root>/references/storefront-login.md` and base's `browser` convention (`<base root>/references/browser-sessions.md`); stale CSS after a refresh,
   a templates-only push, local HTML in the Playwright sandbox:
   `<fe root>/references/theme-gotchas.md` → Preview themes.
6. **Record it as the work stream's session theme.** When a task workspace for this work-id
   exists, write the `session-theme:` (with ` store=<s>` after a `--store <s>` run, then ` brand=<b>` after a `--brand <b>` run) and
   `session-theme-pushed:` lines per the reading section — otherwise the next `/fe:ship` run, qa phase or PR run finds no line and creates a
   *second* theme for the same stream. Do **not** pass `--pin-toml` here: the pin rewrites the
   developer's `shopify.theme.toml` and is the session-theme offer's call
   (`<fe root>/references/session-theme.md`), not this skill's.

## Steps — refresh

1. **Identify the theme.** Need the target's numeric `theme_id` (see Route the mode for
   where to find it). Do not guess.
2. **Ask only for a theme that may not be this stream's.** This rebuilds and overwrites the
   theme's **code** (settings are preserved). The id is the workspace's `session-theme:` line
   (under `<fe root>/references/session-theme.md` step 1's provenance rule) or one the developer
   handed over for this refresh → say in one line which id gets the branch's code and go on.
   Any other source (a PR preview table, an id no workspace line records) → show the
   target id and `[ update / cancel ]`: it may be someone else's preview.
3. **Refresh.** Run `create-preview-theme.sh refresh --theme <id>` (add `--no-build` /
   `--build-script <name>` as above; with no `package.json` the build is skipped the same
   way; `--brand <b>` when the theme's `session-theme:` line ends in `brand=<b>`). Any `error=` line → report it plainly and follow its entry in the errors reference;
   don't read the toml yourself. Two refusals need a
   distinct developer consent each: `error=refresh_unverifiable` / `error=reuse_unverifiable`
   (the store listing was silent) → report; ask the developer before re-running with
   `--allow-unverified`. `error=dev_theme_write_refused` (the target is the shared dev theme) →
   if the developer confirms the id is this stream's session theme, do step 5 (record the
   `session-theme:` line) FIRST and re-run without any flag; only an explicit "overwrite the dev
   theme" gets `--allow-dev-theme`. `error=theme_not_found` is neither of those: the listing
   answered and does not carry the id — deleted, or on another store: with a preview URL whose host
   differs, re-run with `--store <host>`; with a bare id, ask the developer whether it lives on
   another store (which handle) and re-run with `--store <handle>` — only then offer a fresh `create`.
4. **Report.** Print the returned `theme_id`, `preview_url`, `editor_url`, and `built`, and
   handle `warn=build_dirtied=` as create's step 5 does. Remind the developer that customizer
   settings were intentionally left as-is.
5. **Record it.** With a task workspace for this work-id: no `session-theme:` line yet → append
   the refreshed id as create's step 6 does (only the parts the script returned — refresh hands
   back no name), **without** `--pin-toml`; the refreshed id is the recorded session theme →
   the `session-theme-pushed:` line per the reading section, `pushed=` or not.

## In a worktree

`/base:worktree` copies `shopify.theme.toml` from the main checkout (fe's `worktree copy list:`
line), so the copy still names the main checkout's session theme — two dev servers on one theme.
Before the first create, refresh or dev-server start in a new worktree:

1. **Run** `<fe root>/scripts/worktree-theme.sh <worktree-dir>` (the `worktree=` path
   `/base:worktree` printed; from inside the worktree, `.`). It unpins the copied config through
   `session-theme.sh`, so the worktree never inherits the source checkout's session theme, and
   prints the dev-server hand-off and the pin reminder. It is idempotent: the un-pin runs once per
   worktree, and a re-run reports `toml_unpinned=already` and never undoes a pin the worktree has
   since made for itself. `warn=toml_unpin_failed` → the copy still carries the source checkout's
   pin: relay the warn line; the next run retries.
2. **Relay** what it printed — the `next:` block: the dev-server line (`npm run dev -- --theme
   <session-theme-id> --port <N>` / `shopify theme dev --theme <session-theme-id> --port <N>`) and
   the pin reminder. The script already took the port from `--port` or the `dev-port:` line
   `/base:worktree` recorded in the workspace's `notes.md` — never look it up again; only
   `dev_port=unknown` (the line then reads `--port <dev-port>`) needs one from the developer. The
   worktree then gets its own session theme: the create flow above, or the session-theme offer
   (`<fe root>/references/session-theme.md`); fill that id into `<session-theme-id>` of the
   printed line, as it is — never re-derive the line — and append the
   `session-theme-pushed: - <id>` line (a dev server on it changes the theme).
3. `error=not_a_linked_worktree` → this is the main checkout, not a failure: its own session pin
   stays; skip this section and go on. Any other `error=<reason>` line on its stdout → report it
   plainly and stop; never edit the toml by hand to work around it, and never read it.
