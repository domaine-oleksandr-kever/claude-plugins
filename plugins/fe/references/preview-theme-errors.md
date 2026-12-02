# Preview-theme runner — reading a result, `error=` outcomes and page deep-links

Single home for reading a `create-preview-theme.sh` result — its workspace lines, its warnings,
its failures — and for building page deep-links, read on demand by every caller
(`/fe:preview-theme`, `/fe:create-pull-request`, the session-theme gate, `/fe:ship`'s phases).
Every HARD failure exits with one `error=` key. The one class Shopify hides from the CLI — a settings file rejected server-side on a push that exits 0 with a clean stderr — is
caught instead by `create`'s overlay read-back and surfaces as `overlay=partial` +
`warn=overlay_file_dropped` on a run that still exits 0; act on those warn lines (below), never
skim past them. Flow context (decision flow, drift blockquote, push-root mechanics) stays in
`<fe root>/skills/create-pull-request/reference/preview-theme.md`.

**Read one entry, not the file:** every entry is a `###` heading naming its keys, so
`awk -v k='<key>' '/^##/ { p = index($0, k) > 0 } p' <fe root>/references/preview-theme-errors.md`
prints the entries a key (`error=…`, `warn=…`, `overlay=…`) names, and nothing else.

## Reading a create/refresh result

Every caller handles a run's output this one way.

The `preview_url=` and `editor_url=` a run printed are quoted to the developer in the next reply
(deep-linked to the page under work, with the storefront password when there is one), not only
written to `notes.md` — fe's preview-link convention; the theme id alone is never the report.

### The workspace lines — `session-theme:` · `session-theme-pushed:`

- A `create` that returns a theme id this work stream will reuse → record it at once:
  `- <YYYY-MM-DD> session-theme: <id> (<name>) <preview_url>` (`<fe root>/references/session-theme.md`
  step 4 — the parts you were handed, nothing invented), then ` store=<s>` when the run had
  `--store <s>` and, last, ` brand=<b>` when it had `--brand <b>`; every later `refresh` of that id
  passes the same `--brand <b>`, and a `refresh` with no `--store` reads that `store=` itself.
- Every `create`/`refresh` onto the session theme appends `- <YYYY-MM-DD> session-theme-pushed: <sha> <id>`
  when it printed `pushed=<sha>`, and `- <YYYY-MM-DD> session-theme-pushed: - <id>` when it did not
  (uncommitted changes rode along). Handing the developer a dev-server start command for that id
  appends the `-` line too: the dev server uploads the working tree to that theme live.
- Every line naming the id carries a sha → `/fe:create-pull-request` may skip its refresh when no
  build input changed since the last one; any `-` line → it refreshes (a dev server handed over
  once may still be uploading, whatever later sha lines say).

### `built=skipped_no_package_json` + `warn=build_skipped_no_package_json`

(create & refresh, **exit 0**) → not a failure: the checkout has no `package.json`, here or in any parent up to the
repo root, so there was nothing to build and the working tree was pushed as it stands (a plain
theme repo). Report `built=` as it is; only if the repo really does need a build is the fix
`--build-script <name>` from a directory whose `package.json` defines it.

### `warn=build_dirtied=<path,…>`

(create & refresh, **exit 0**) → the theme was pushed, but the build rewrote those tracked files
in the working tree. Name them and offer `git checkout -- <path>` for each one the build owns (a
generated manifest, a compiled asset); never restore silently, and keep them out of the review
scope, the PR's Changes and any commit. With a task workspace, append
`- <YYYY-MM-DD> build-dirtied: <path> <path>` to its `notes.md` (the comma list space-separated, a
path with whitespace left out): base's `review-scope.sh` drops every such line's files since the
last bare one from the review scope; once the developer restores them all, append a bare
`- <YYYY-MM-DD> build-dirtied:` line so a later edit to those files is reviewed again. No
workspace → nothing is recorded.

A tracked file the build dirtied that `.gitignore` also matches is restored to HEAD on its own once
the push tree is assembled (the theme still gets the build's copy): it is named in
`restored=<path,…>` and not in `build_dirtied`.

### `css=<basename,…>`

(create & refresh, **exit 0**, only when a build ran) → the content-hashed stylesheets the build wrote
under `assets/`: the file names the preview must now serve. A page still loading an older name is
stale CSS (`<fe root>/references/theme-gotchas.md` → Preview themes).

### `overlay=partial` + `warn=overlay_file_dropped file=<f> [unknown_types=<t,…>]`

(create, **exit 0**) → NOT a reviewable preview — the affected pages 404 or show stale content; say so
instead of handing over the URL. Recover **per file on the surviving theme** as the hint says —
never delete/re-create, a re-create replays the drop. `unknown_types=` is best-effort; absent,
diff the file's section/block types against the branch by hand. Full-fidelity alternative: the
`settings_drift` duplication below.

### `overlay=unverified` + `warn=overlay_unverified`

(create, exit 0) → landed-or-not is unknown; do the spot-check the warn line names before offering the preview.

### `overlay=empty` + `warn=overlay_empty`

(create `--reuse`, exit 0) → nothing was overlaid and the reused theme keeps its previous settings — NOT a reviewable preview until a re-run overlays.
On a fresh create the same pull is `error=overlay_pull_failed` and the theme is deleted.

## `error=` outcomes

### `info` errors · `error=common_lib_not_found` · `error=session_lib_not_found`

(no `shopify.theme.toml`, missing `shopify`/`jq`, unparseable config, an
unresolvable environment block — `error=ambiguous_env` / `error=env_not_found`, below) → report
the line with the fix it names and take the manual path — never read the toml to "check".
`error=common_lib_not_found` / `error=session_lib_not_found` is the plugin install (a partial
copy of `scripts/` dropped `_shopify-common.sh` or `session-theme.sh`), not the project —
reinstall/update; nothing ran.

### `error=build_failed`

surface the build output and **stop**: fix the branch, don't enter
theme URLs by hand.

### `error=bad_build_script` / `error=build_script_missing`

nothing was built or pushed
and retrying the same value is pointless; the line names the rule. Don't invent a script name —
read `package.json` for its production build script, or ask the developer (`--no-build` only when
the repo is already built). A checkout with **no `package.json` at all** is `build_script_missing`
in two cases: `--build-script <name>` asked for a build that cannot be run (drop the flag and
re-run), or the line says **`./package.json is at <dir>`** — the run started in a subdirectory of
that project, whose build was never run, so `cd <dir>` and re-run from there.

### `error=no_node_modules`

`./package.json` lists dependencies but no `node_modules` is installed in the directory the line
names or above it, so the build would die in Node's resolver. Nothing was built or pushed, no
store call was made. Run `npm ci` in that directory (a git worktree made without
`/base:worktree` does not share the main checkout's `node_modules`), then re-run; the script
never installs.

### `error=not_a_theme_checkout`

the run started in the wrong directory: none of the theme
directories (`assets`, `layout`, `sections`, …) is there, so the push root would have been
empty — and a code push carries no `--nodelete`, so it would strip the theme it landed on.
Nothing was built or pushed, and no store call was made. `cd` to the theme repo root and re-run;
neither `--no-build` nor a `package.json` in the directory gets past it.

### `error=theme_limit`

re-run with `--reuse` when this run didn't; never delete a theme on
the store without the developer.
On a plain `create` it can read `error=theme_limit count=<n> store=<s>` — the push failed with no cause from the CLI while the store listed 100+ themes; it carries `cli_answer=`, `log=` and the stderr tail like `push_code_failed`, and any theme the run created is reaped the same way.
On `--duplicate-of` it reads `error=theme_limit count=<n>` — the duplicate was refused (or answered no id) while the store lists 100+ themes; `--reuse` does not apply there, so name the themes that could go.

### `error=settings_drift`

**don't retry**. The recovery is manual and the same for both modes:
the developer **duplicates the dev theme in the Shopify admin** (a server-side copy keeps every
setting, drifted or not) and **renames the copy to the `[ELC-…]` name** — why: the
drift blockquote in `<fe root>/skills/create-pull-request/reference/preview-theme.md`. Then
`/fe:create-pull-request` re-runs with `theme_name` + `theme_url` + `theme_admin_url` (it uses that
theme and skips auto-creation), while `/fe:preview-theme` just pushes code into it with
`refresh --theme <the new id>`. The preview URL is `…/?preview_theme_id=<the new id>`. The
script already reaped the theme this run created (`created_theme=` + `created_theme_deleted=yes`;
`=failed` → it is still on the store burning a slot); a `--reuse` target is never deleted — it
reports `theme=<id>`, `reused=true` and `mixed_state=` (this branch's code now sits on it with
unmatched settings), no `created_theme` key at all.

### `error=overlay_push_failed` / `error=overlay_pull_failed`

transient or auth (`cause=`
names it), so this one IS worth retrying — same reap / `mixed_state=` keys as `settings_drift`.
`overlay_pull_failed` also fires when the pull wrote no settings file at
all (`cause=` names the 0 *.json) — then retrying replays it: check that the toml's
`dev_theme_id` is a real theme with customizer content before re-running.

### `error=ambiguous_name` / `error=unusable_theme_id`

nothing was pushed; re-run
`refresh --theme <id>` naming the one theme you mean.

### `error=live_theme_write_refused`

nothing was pushed; never that theme. It guards pin-only
mode too — pinning the published theme would point `shopify theme dev` at the storefront.

### `error=cli_list_unreadable` / `error=live_role_unreadable`

nothing was pushed; do the
by-hand check the line names before any re-run. With no `theme=` on the line (a `create`
resolving `--name`) a blind re-run stacks a **duplicate same-named theme** — resolve the name by
hand, then `refresh --theme <id>`.

### `error=theme_not_found`

(`refresh`) → nothing was built and nothing was pushed:
`shopify theme list --json` answered, named themes with readable ids, and does not carry that
one — which is what a **deleted** preview theme looks like. Not an outage, so no flag lifts it —
a recorded `session-theme:` id and `--allow-unverified` both answer "the store did not answer",
not "the theme is gone". Confirm the id (a preview URL's `?preview_theme_id=…`), or make a fresh
preview with `create --name "<name>" --reuse [--brand <b>]` and hand the reviewer the new link (add
`--pin-toml` only when the lost id was the one pinned in `shopify.theme.toml`). Or the id lives
on **another store** (a brand with a store per region): a preview URL whose `*.myshopify.com`
host differs from the line's `store=` → re-run with `--store <that handle>`; with a bare id,
ask the developer whether it lives on another store (which handle) before offering `create`.
A `store=` followed by `($SHOPIFY_STORE …)` came from an export, not the toml — ask whether it
was meant for this project.

### Another store — `error=overlay_store_mismatch` · `error=pin_store_mismatch` · `auth=cli-session` · `hint=a Theme Access token is minted PER STORE` · `hint=no Theme Access token`

`--store` / `$SHOPIFY_STORE` naming a store other than the toml's — the toml's token, dev theme and
pin target all belong to the toml's store:

- **`error=overlay_store_mismatch`** (`create`, `--reuse` too) → nothing was built or pushed: the
  settings source is out of reach and a theme without settings has no templates. Refresh an
  existing preview theme on that store instead, copy a theme that lives there
  (`create --name <NAME> --duplicate-of <theme> [--brand <b>] --store <store>`, see **A copy of another
  theme**), or select the toml block that names it (`SHOPIFY_FLAG_ENVIRONMENT=<name>`).
- **`error=pin_store_mismatch`** (`pin`, `refresh --pin-toml`, `create --duplicate-of --pin-toml`) → nothing was written; drop the
  pin (record the id in `notes.md` only) or `--env` the block that names that store.
- **`auth=cli-session`** (after `store=`, any subcommand) → no Theme Access token resolved for
  that store (none exported as `SHOPIFY_CLI_THEME_TOKEN`; for the toml's own store, no
  `password =` either), so the run went out on the Shopify CLI's logged-in session. Not an
  error: a developer who logged in with `shopify auth login` pushes this way.
- **`hint=no Theme Access token for <store> and the Shopify CLI session cannot reach it …`**
  (with any `error=`) → the session is not logged in (the CLI cannot prompt without a terminal)
  or its account has no access to that store. The developer runs `shopify auth login` with an
  account that has access to that store (`shopify auth logout` first if the wrong account is
  logged in), or exports that store's own Theme Access password as `SHOPIFY_CLI_THEME_TOKEN`;
  then re-run. Never read or paste a token.
- **`hint=a Theme Access token is minted PER STORE …`** (with any `error=` — a push failure or a
  listing refusal) → the CLI rejected the token: it belongs to another store. The line names
  where the token came from and the fix — a developer action, like the one above.

### `error=dev_theme_not_found`

(`create`) → nothing was built and nothing was
pushed. Same evidence and same unliftability as `theme_not_found`, about the **overlay source**
instead of the target (`refresh` pushes code only and never checks it): the `theme =` id in `shopify.theme.toml` — the theme the customizer
settings are copied from — is not on the store. Every fix REWRITES `shopify.theme.toml` and
repoints every later preview's settings at a different theme, so it is the developer's call and
never a silent recovery: report the line, ask which theme is the new source, then `pin --theme
<ID>` (which vets it) or let them edit the toml, and re-run. An autonomous phase ESCALATEs — it
pins nothing. Before this check the code push landed
and only the settings pull failed, leaving the theme with this branch's code over whatever
settings it already had (`error=overlay_pull_failed` + `mixed_state=…`, still the backstop when
the listing could not answer).

### `error=refresh_unverifiable` / `error=reuse_unverifiable`

nothing was pushed or
created. The recorded-id exemption is an **id lookup across every workspace under the current
directory and the repo root, not provenance** — the gate in `<fe root>/references/session-theme.md` still
applies before an unattended refresh; a legacy workspace outside `.claude/tasks` is not scanned
(migrate it first); a `--reuse` name has no exemption at all. Re-run when the store answers.
`--allow-unverified` lifts these two refusals only — never the live-theme or dev-theme guards —
and is **never added unattended**.

### `error=dev_theme_write_refused`

nothing was pushed. Follow the hint, with two judgements
it cannot make: the `session-theme:` record is written only after the developer confirms the id
is this stream's theme (never to make the refusal go away), and `--allow-dev-theme` only on their
explicit say-so — `--allow-unverified` does not cover this refusal.

### The code push failed — `error=push_code_failed` · `error=push_code_failed_reuse` · `error=refresh_push_failed`

— `error=push_code_failed` (plain `create`),
`error=push_code_failed_reuse` (`create --reuse`), `error=refresh_push_failed` (`refresh`). Each
prints the real cause: `cli_answer=` (the first 300 chars of what the CLI answered on stdout, or
`empty`), `log=<path>` to the full `shopify` stderr plus its last 25 lines (usually a
rejected asset named a few lines above a ruby trace; the host's `<claude-code-hint … />` tag is
left out, and `(no error text on stderr)` says the CLI wrote nothing else), and `cause=throttled`
when the rate limit held. **Did anything land?** On the plain `create` the theme this run created is reaped
(`created_theme=` + `created_theme_deleted=yes`, or `=failed` → that theme is still on the store
burning a slot); **no `created_theme=` line at all** → the reap could not attribute a theme (an
unreadable fresh listing, or a concurrent run made the name ambiguous) — check
`shopify theme list` for a code-less `<name>` theme before re-running. On `--reuse` and on
`refresh` the target **pre-existed and may now carry partial
code** — say so, and tell the reviewer the preview is mid-update until a push succeeds. Fix the
named cause, then re-run the same command (a re-push is idempotent — it overwrites, it never
stacks). On `create --duplicate-of` the copy is kept and named (`theme=<id> — the duplicate is
kept…`): it still carries the source theme's code — re-push with `refresh --theme <id> --store
<store>` (same `--brand`) once the cause is fixed, never a second `--duplicate-of`.

### A copy of another theme — `error=duplicate_source_not_found` · `error=duplicate_failed` · `error=duplicate_timeout` · `error=duplicate_reuse_conflict` · `error=bad_brand` · `error=unknown_brand` · `error=brand_required`

`create --name <NAME> --duplicate-of <theme-id|name> [--brand <b>] --store <store>` — never run
`shopify theme duplicate`, the build, the push or a poll by hand; the script owns all four.

- **`error=duplicate_source_not_found`** → nothing was built or duplicated: the store's
  `theme list` does not carry that id or name (check the store — a brand has a store per region),
  or the listing gave no readable answer (the line says so; an auth `hint=` may follow) → re-run
  when the store answers. A name two themes share is `error=ambiguous_name` → pass the id.
- **`error=theme_limit count=<n>`** → a refusal or an answer without an id on a store that lists 100+ themes: the cap (see `error=theme_limit`); below 100 the same answer stays `error=duplicate_failed`.
- **`error=duplicate_failed`** → the build ran and nothing was pushed. Four shapes:
  `shopify theme duplicate` failed (`log=` + its last 25 lines; auth `hint=` lines as for a push);
  it **refused** the copy — the line quotes the CLI's message with `errors=` and `request_id=` when
  the CLI gave one and says no theme was created (`Maximum number of themes reached` → the store is
  at its theme cap: tell the developer which themes could go, never delete one yourself;
  `errors=none` → retry once, then report the `request_id=` if printed, except a message saying to use `shopify theme push` — the source
  is a development theme: pick an unpublished or live theme as `--duplicate-of` instead); it
  **answered with the source theme's own id** → report it to the developer, do not retry; or it answered something else without a theme id
  (`cli_answer=` + `log=`) — then a theme of that name may exist: check
  `shopify theme list --store <store>` before re-running.
- **`error=duplicate_timeout theme=<id>`** + `created_theme=<id>` → the copy exists but was not
  listed ready (present and not `processing`) within `FE_CPT_DUPLICATE_TIMEOUT` (300 s); a large
  theme can take longer. Nothing was pushed — a push while it processes is overwritten when the
  copy finishes. Wait, then run the resume command the line names (`refresh --theme <id> --store
  <store>`, same `--brand`); never re-run `--duplicate-of` (a second copy). A larger
  `FE_CPT_DUPLICATE_TIMEOUT` only helps the next copy.
- **`error=duplicate_reuse_conflict`** → `--duplicate-of` came with `--reuse`; nothing was built or
  pushed. A copy is always a new theme, so `--reuse` does not apply: re-run without it. To push the
  branch into a copy that already exists, `refresh --theme <id> --store <store>` instead.
- **`error=bad_brand`** → `--brand` takes a bare brand code (`[A-Za-z0-9_-]`); it is passed to the
  build as `BRAND` and nothing else. Nothing ran.
- **`error=unknown_brand brand=<b> known=<dir,…>`** → the project has `multi-brand/brands/` and
  `<b>` is not one of its directories (a ticket's short code such as `jm` instead of `jo-malone`).
  Re-run with a name from `known=`. Nothing ran. Without that directory the value goes through
  unchecked and the run prints `note=brand_unchecked`.
- **`error=brand_required known=<dir,…>`** (create & refresh) → the project has
  `multi-brand/brands/`, a build was due and no `--brand` came: the build would silently take its
  default brand onto this store. Nothing was built or pushed. Re-run with `--brand` = the
  `brand=` on the theme's `session-theme:` line; no such value → ask the developer which brand the
  store sells (a name from `known=`), never guess. `--no-build` needs no brand.

A successful run prints `duplicate_of=<source id>` (and `brand=` with `--brand`) and no `overlay=`
key: the settings came with the server-side copy.

### `error=ambiguous_env` / `error=env_not_found`

a config refusal on **every**
subcommand (`info`, `create`, `refresh`, `pin` alike), raised before anything is read from the
store: nothing was created, nothing was pushed, nothing was written. The toml's
`[environments.*]` blocks name different stores and none is named `dev`/`development`
(`ambiguous_env`), or the `--env` name is in no block (`env_not_found`, which lists the names
that are). Never guess one — ask the developer which environment their dev server (`npm run dev`
in a `foundation` checkout) uses, then take
the escape hatch the line itself names: `--env <name>` on `pin` and on `create`/`refresh
--pin-toml`, `SHOPIFY_FLAG_ENVIRONMENT=<name>` otherwise (and for `theme-json.sh` /
`shopify-admin-gql.sh`, whose own `--env` names a dotenv file).

### `error=invalid_dev_theme_id` / `error=invalid_store`

nothing ran; manual path, the
developer fixes the line the message names — never read the toml to "check". `pin` and `refresh` run
on such a dev theme id (only `create` and `info` read it): `pin --theme <id>` is the fix for
`invalid_dev_theme_id`.

### Session-theme pin outcomes — `error=theme_not_found` · `error=theme_unverifiable` · `error=pin_toml_failed` · `pin_error=` · `pin=failed` · `warn=pin_unvetted` · `warn=pin_env_mismatch`

`pin`, and `create` / `refresh` with `--pin-toml` (`<fe root>/references/session-theme.md`):

- **`error=theme_not_found`** → nothing was written; the line names the check. Same key as the
  `refresh` refusal above, on a **wider** trigger: any listing that parses raises it here, the
  theme-less `[]` shape refresh reads as an outage included, because a pin persists in the config
  and must not fail open.
- **`error=theme_unverifiable`** → nothing was written (a standalone `pin` never persists an
  unvetted id). Under the same outage `create --pin-toml` proceeds, `refresh --pin-toml` only for
  a recorded session theme or with `--allow-unverified`, `--reuse --pin-toml` only with
  `--allow-unverified` (else `refresh_unverifiable` / `reuse_unverifiable`, above), each flagging
  `warn=pin_unvetted` before the pin keys — a warning, not an error: the id was just pushed to.
- **`error=pin_toml_failed`** → nothing was written; the line names the fix.
- **`warn=pin_env_mismatch read_env=<block>`** → the pin landed in the `pin_env=` block, but the
  run read its store and token from `read_env=`: the id may sit in a block whose store never got
  the push. Tell the developer both block names and re-run with `--env <name>`.
- **`pin_error=ambiguous_env`** (never `error=`) → the read resolved but the pin would not: a
  file whose blocks all name ONE store is read in file order (`env=*`) and still refuses to be
  written, since which block `shopify theme dev` resolves is what a pin has to answer. The theme
  exists; `--env <name>` on the next run pins it.
- On `create` / `refresh` those failures are **non-fatal** and arrive as
  `pin=failed` + `pin_error=…` *after* a normal `theme_id=` line: the theme exists, only the
  config wasn't changed. Record the id, say the pin didn't land, and keep handing the
  developer the explicit `--theme <id>` form of the dev-server command
  (`<fe root>/references/session-theme.md` step 5 — `foundation`:
  `npm run dev -- --theme <id>`). A `pin_error=` naming a
  **non-numeric theme id** means the push reported a gid — the theme is real, the config was
  correctly left alone.
- **Restoring a pin by hand:** the superseded value sits on the `# theme = "…" #
  fe:superseded` line directly above the pinned one — the developer uncomments it and
  deletes the session line (an appended session line is tagged `# fe:session-theme` — just
  delete it). Same edit `worktree-theme.sh`'s unpin makes.

### `cause=throttled`

on any push failure → the rate limit held through the script's own retries
(the store+token limit is shared with a running `shopify theme dev`) — stop the competing
consumer, or wait, then re-run.

### Shopify rejections

— HTTP 422 or `userErrors` from `theme-json.sh` /
`shopify-admin-gql.sh`, or a push log naming a rejected file → pass the rejection text verbatim
to `search_docs_chunks` (Shopify Dev MCP); list every field error at once, not the first one;
never delete the change to make the error go away.

### The preview serves "Theme cannot be previewed because it's missing one of these required files"

(a ~124-character page) → the theme **exists but is empty or partly pushed** (a failed
push, a reap that printed `created_theme_deleted=failed`) — not deleted: a dead id renders the
published theme instead. A body under ~300 characters, or that phrase → treat it as not
deployed and re-push (`refresh --theme <id>`).

### Anything else — `unknown arg` · `error=usage` · `error=unknown_command` · `error=invalid_theme_id` · `error=theme_id_conflict` · `code push succeeded but could not parse theme id`

— the script also refuses uncoded, self-explaining states: a usage/argument
error (`unknown arg: <flag>`, `error=unknown_command cmd='<x>'` for a subcommand that is not
`info|create|refresh|pin`, `refresh requires --theme <id>` (a bare numeric `refresh <id>` is the same call; it and a different
`--theme` → `error=theme_id_conflict`), `create requires --name`) — each
names `--help`, which prints the call shape from the script itself, as does
`shopify-admin-gql.sh`'s `error=unknown_arg` — `error=invalid_theme_id`
(`--theme` takes a numeric id),
`code push succeeded but could not parse theme id from --json`. Nothing was pushed except in that
last one (the code IS on the theme — find its id in the admin and continue with `refresh`). Report
the line verbatim with the fix it names, fix the invocation, re-run. Never read the toml to "check".

## Page deep-links

Deep-links are the **default** form of the Preview row, not an on-request extra. Before
falling back to a bare home-page link, collect the surfaces the change was actually verified
on — **without being asked**: the workspace verification record (`notes.md` / `qa.md` test
URLs and the pages named next to screenshots), the develop/QA phases of this conversation,
an explicit `preview_path`. A path that record names is **not a guess** — use it. Then:

- **Preview** → `https://<store>/<path>?preview_theme_id=<id>` (append the path to the base `preview_url`).
  Carry every query param the feature needs to render (a market/locale switch like
  `&country=GB`, a variant selection) on **each storefront deep-link** — a link that lands on
  a page where the change is invisible is worse than no link. The Admin link never takes them.
- **Admin** → the theme editor on that template: the script's `editor_url` as printed (`https://admin.shopify.com/store/<handle>/themes/<id>/editor`) + `?previewPath=<url-encoded path>`, or `?template=<name>` when the developer names the template (e.g. `product`, `product.lipglass`). The bare `…/themes/<id>` admin page is never the link — it is not the editor.

Ask the developer **only** when no verification record names a path and the surface is
genuinely ambiguous — never guess a URL into the table.

**Several pages / several tickets:** one deep-link per surface in the Preview row, labelled by
surface (`[PLP](…) · [PDP](…) · [Cart](…)`, Admin last) — by ticket when a multi-ticket PR's
bugs live on different pages. Same preview theme ID throughout — only the path differs.
