#!/usr/bin/env bash
#
# create-preview-theme.sh — build an unpublished Shopify PREVIEW theme for fe's
# `create-pull-request` / `preview-theme` skills.
#
# MODEL: a preview = YOUR branch's CODE (built locally) + the dev theme's CUSTOMIZER
# SETTINGS. Code always comes from the local repo (so fixes in the branch show up);
# only the customizer content is copied from the configured dev theme. This avoids
# cloning stale/broken code that happens to live on the dev theme.
#
# "Settings" preserved from the dev theme (everything else is code, from the repo):
#   - config/settings_data.json      (theme settings)
#   - templates/**/*.json            (per-template section config)
#   - sections/*.json                (section groups: header/footer/etc.)
#
# WHY a script (not a subagent): deterministic, and the Theme Access token lives in
# shopify.theme.toml. This reads the token straight into the `shopify` subprocess so it
# NEVER enters Claude's context and is never printed. The calling skill must NOT read
# shopify.theme.toml itself.
#
# Config source (project root, or $TOML_PATH): shopify.theme.toml — from a subdirectory of the
# checkout the nearest one above the cwd is used (the other paths below stay cwd-relative)
#   - dev theme id : the UNCOMMENTED `theme = "..."` line, digits (commented variants ignored)
#   - store        : the UNCOMMENTED `store = "..."` line, a myshopify handle, full domain or https:// URL
#                    (`--store` / $SHOPIFY_STORE override it — see --store below)
#   - token        : `password = "..."`, else first shp*_… in the file, else $SHOPIFY_CLI_THEME_TOKEN
#                    (the repo's own credential wins — an env token exported for another project
#                    would authenticate this repo's pushes against that store), else none: the
#                    `shopify` CLI's own logged-in session (`shopify auth login`) authenticates,
#                    reported as `auth=cli-session` after the `store=` line
#   Values may be double-quoted, single-quoted or bare; a malformed store/theme id is a hard stop
#   (it would otherwise reach the CLI and target the wrong store, or orphan a created theme).
#   All three come out of ONE `[environments.*]` block (`--env`, else $SHOPIFY_FLAG_ENVIRONMENT,
#   else `dev`/`development`, else the top-level keys — see --env below), reported as `env=`; a key
#   the block does not carry falls back to the top-level keys and then to the file at large —
#   except `store`/`password`, the two halves of one per-store credential, which leave the block
#   only where every `store =` in the file names the same store. Blocks naming different stores
#   with none of those names is `error=ambiguous_env` before anything is read from the store.
#
# SESSION THEME (`pin` / `--pin-toml`): one preview theme per work stream. Pinning rewrites the
# `theme =` line of ONE environment block — the block `shopify theme dev -e <name>` actually reads
# (see `pin` below) — so the session theme is what the dev server syncs into. In the usual
# single-environment toml that is also the line THIS script reads, so a later `create` copies the
# customizer settings from the SESSION theme rather than the shared dev theme: that is the point
# (the session theme was seeded from the dev theme when it was created), and it is why the pin
# belongs to a work stream, not to the repo. In a MULTI-environment toml the block written is the
# block read (same resolution, one `--env`), so that stays true there.
#
# Usage:
#   create-preview-theme.sh info   (with ./multi-brand/brands/: brands=… note=brand_required — a build needs --brand)
#   create-preview-theme.sh create --name "<NAME>" [--reuse] [--no-build] [--build-script <name>]
#                                  [--brand <b>] [--ignore-extra "<glob>"] [--pin-toml [--env <name>]]
#                                  [--allow-unverified] [--allow-dev-theme]
#   create-preview-theme.sh create --name "<NAME>" --duplicate-of <theme-id|name> [--brand <b>]
#                                  [--no-build] [--build-script <name>] [--ignore-extra "<glob>"]
#                                  [--pin-toml [--env <name>]]
#   create-preview-theme.sh refresh --theme <ID> | <ID> [--no-build] [--build-script <name>] [--brand <b>]
#                                   [--ignore-extra "<glob>"] [--pin-toml [--env <name>]]
#                                   [--allow-unverified] [--allow-dev-theme]
#   create-preview-theme.sh pin --theme <ID> [--env <name>]
#   Common: [--store <handle|domain>]   (default: $SHOPIFY_STORE, else the toml store)
#
# `--help` / `-h` — bare or anywhere in a subcommand's args — prints that Usage block to stdout and
# exits 0, ahead of the toml, store and CLI checks so a usage question cannot die outside a theme
# checkout. Matched positionally, so a flag VALUE of `-h` reads as a usage question too.
#
# Subcommands:
#   info
#       → store=… env=… dev_theme_id=… dev_theme_name=…                 (no mutation)
#         [brands=<dir,…> note=brand_required …] — only with ./multi-brand/brands/: create/refresh with
#         a build then need --brand <one of brands=>, the brand of the store pushed to. No brand= is
#         printed: the repo maps no store to a brand, so the caller takes it from the session-theme:
#         line's brand= or asks the developer. A brands dir with no `[A-Za-z0-9_-]+` directory prints
#         `brands=` + `note=no_brands` (every build is refused). On a foreign store the
#         `note=dev_theme_other_store` commands carry ` --brand <b>` too.
#   create --name "<NAME>" [--reuse] [--no-build] [--build-script <name>] [--ignore-extra "<glob>"] [--pin-toml [--env <name>]] [--allow-unverified] [--allow-dev-theme]
#       → build repo → push code (settings ignored) to a new unpublished theme
#         (or an existing same-named one with --reuse) → overlay dev-theme settings
#         → read the overlay back (see verify_overlay)
#       → theme_id=… name=… store=… env=… preview_url=… editor_url=… reused=…
#         [pushed=<HEAD sha>] built=… [css=…] [restored=…] [warn=build_dirtied=<path,…>] [warn=build_skipped_no_package_json] overlay=…
#         [warn=overlay_file_dropped file=… [unknown_types=…]] [hint=…] | [warn=overlay_unverified …] | [warn=overlay_empty …]
#       `--reuse` resolves the name through `theme list`: a listing that never answered is refused
#       (`error=reuse_unverifiable`), and a name that resolves to the shared dev theme is refused
#       (`error=dev_theme_write_refused`) — see the two flags below.
#   create --name "<NAME>" --duplicate-of <theme-id|name> [--brand <b>] …
#       → a copy of a theme on the store (`--store` names a store other than the toml's, too): resolve
#         the source through `theme list` (`error=duplicate_source_not_found`, `ambiguous_name`) →
#         build repo → `shopify theme duplicate` → poll `theme list` every $FE_CPT_DUPLICATE_POLL s
#         (default 5) until the copy is listed and not `processing` (a push during processing is
#         overwritten when the copy finishes), at most $FE_CPT_DUPLICATE_TIMEOUT s (default 300,
#         `error=duplicate_timeout`, the copy is kept) → push CODE ONLY, as refresh does. The model
#         stays branch code + customizer settings, here the source theme's, copied server-side
#         (images and settings no overlay carries). No dev theme is read; `--reuse` is refused
#         (`error=duplicate_reuse_conflict`).
#       → theme_id=… name=… store=… env=… preview_url=… editor_url=… reused=false duplicate_of=<id>
#         [pushed=…] built=… [brand=…] — no overlay= key
#       `error=duplicate_failed`: the CLI exited non-zero (log= + stderr tail); or it exited 0 with a
#       refusal (`{"message","errors","requestId"}` on stdout — e.g. the theme cap; whatever ids it
#       carries), quoted on the line with `errors=` (or `errors=none`) and `request_id=` when the CLI
#       gave one, no theme created; or an answer whose id is the source's own (nothing pushed); or any
#       other answer without a numeric id
#       `error=theme_limit count=<n>`: a refusal or an answer without an id while the listing holds 100+ themes
#       → `cli_answer=<first 300 chars|empty>` + log= + stderr tail, and a theme of that name may exist.
#   --brand <b>  (create & refresh) — exported as BRAND=<b> to the build (`npm run <build-script>`)
#       and printed as brand=; nothing else reads it. `[A-Za-z0-9_-]+`, else `error=bad_brand`.
#       With ./multi-brand/brands/ present it must name one of its directories, else
#       `error=unknown_brand brand=<b> known=<dir,…>` before the store; without it `note=brand_unchecked`.
#       With that dir present and no --brand, a build is refused (`error=brand_required known=<dir,…>`,
#       the build would silently pick its default brand); --no-build needs no brand.
#   refresh --theme <ID> [--no-build] [--build-script <name>] [--brand <b>] [--ignore-extra "<glob>"] [--pin-toml [--env <name>]] [--allow-unverified] [--allow-dev-theme]
#       (one bare numeric <ID> in place of `--theme <ID>` is the same call; both, different → error=theme_id_conflict)
#       → build repo → push CODE ONLY to <ID>, leaving its customizer settings intact
#         (reuse this when a preview theme's code broke and needs a redeploy)
#       → theme_id=… store=… env=… preview_url=… editor_url=… [pushed=<HEAD sha>] built=… [css=…] [restored=…] [warn=build_dirtied=<path,…>] [warn=build_skipped_no_package_json]
#       pushed= (create too) is printed only when the theme dirs — and, on a build or under
#       --no-build, the tracked tree — had no uncommitted change before the build, so the push
#       carried HEAD's code. css=<basename,…> (create too) names the content-hashed stylesheets
#       (`index.a1b2c3.min.css`) the build wrote or rewrote under assets/ — the name the preview
#       must now serve. A tracked file the build dirtied that .gitignore also matches
#       (`git check-ignore --no-index`) is restored with `git checkout --` once the push tree is
#       assembled (the theme gets the build's copy) and named in restored=<path,…>; every other
#       dirtied file stays in warn=build_dirtied.
#       <ID> must clear the live-theme guard; when `theme list` never answered it must also be an id
#       some workspace under ./.claude/tasks records as `session-theme:` (`error=refresh_unverifiable`
#       otherwise), and it must not be the shared dev theme (`error=dev_theme_write_refused`).
#       When the listing DID answer, names themes and spells their ids as numbers this script can
#       match, an <ID> it does not carry — a deleted preview theme — is `error=theme_not_found`
#       before the build, not a push failure after it; no flag lifts that (a recorded session theme
#       and --allow-unverified answer an outage, not a deletion).
#   pin --theme <ID> [--env <name>]
#       → vet <ID> against the store (must exist, must not be the live theme) and pin it into
#         the toml. No build, no push, no theme is created or changed on the store. A `theme list`
#         that gave no readable answer leaves the id unverifiable and the pin is REFUSED
#         (`error=theme_unverifiable`): a pin persists in the config, so fail-open is not an
#         option here — retry when the store answers. (create/refresh --pin-toml under the same
#         outage: the pin still proceeds when the run did — refresh for a recorded session theme or
#         with --allow-unverified, --reuse only with the flag; otherwise refresh_unverifiable /
#         reuse_unverifiable — and is flagged warn=pin_unvetted.)
#       → theme_id=… store=… env=… pin=… pin_env=… commented_dupes=… [superseded_theme_id=…]
#
#   --allow-unverified  (create & refresh) — overrides `refresh_unverifiable` and `reuse_unverifiable`
#       ONLY: a `theme list` that never answered no longer blocks a `refresh --theme <ID>` of an id no
#       workspace records, or a `create --reuse` name lookup. It never touches the live-theme guard
#       (a listing that answered and names <ID> live still refuses) and never the dev-theme guard.
#       A developer decision, passed by hand — the pipeline never adds it.
#   --allow-dev-theme  (create & refresh) — the sole override of `dev_theme_write_refused`: push onto
#       the shared dev theme deliberately. The live-theme guard is never overridable. Developer-only,
#       never passed unattended. `pin` rejects both flags (`unknown arg`).
#
#   --build-script <name>  (create & refresh, default `build`) — the ./package.json script the
#       build runs, as `npm run <name>`. A script NAME, never a command line: the skills that
#       call this script pre-approve its whole argv, so anything that reached a shell here would
#       run without a permission prompt. A value that is not a bare `[A-Za-z0-9_.:-]+` name, or is
#       absent from package.json, is refused (`bad_build_script` / `build_script_missing`) before
#       the store is touched. `--no-build` skips the build, and with it the package.json lookup —
#       the shape of the name is still checked. A checkout with NO ./package.json entry at all —
#       and none in any ancestor up to the repo root — has nothing to build (a plain theme repo,
#       unlike a foundation one): the build is SKIPPED — `built=skipped_no_package_json` +
#       `warn=build_skipped_no_package_json`, no node needed — and the working tree is pushed as
#       it stands. A package.json in an ANCESTOR means the run started below the project root and
#       that project's build was never run: refused as `build_script_missing` naming the
#       directory. Passing `--build-script <name>` where there is no package.json anywhere is
#       still `build_script_missing`: an explicit build request that cannot be honoured must not
#       be silently dropped. A ./package.json listing dependencies/devDependencies with no
#       node_modules directory here or in any ancestor is refused as `no_node_modules` (run
#       `npm ci` there; a git worktree does not share the main checkout's) — the script never installs.
#       Independent of both the build decision and `--no-build`: a cwd with none of the theme
#       directories is the wrong directory, refused as `not_a_theme_checkout` before any build
#       and before the first store call (an empty push root would strip the theme it lands on).
#   --ignore-extra "<glob>"  (create & refresh, repeatable) — extra `--ignore` pattern passed
#       through to `shopify theme push`, for a file inside a theme dir that must not ship.
#   --pin-toml  (create & refresh) — after the push succeeds, pin the resulting theme id into
#       the toml (see `pin`) and add `pin=… pin_env=… commented_dupes=…
#       [superseded_theme_id=…]` to the output; on failure only `pin=failed` and
#       `pin_error=…` are printed. A pin failure here is reported but never fails the run: the
#       theme exists by then and a caller that lost its id cannot clean it up. When `theme list`
#       gave no readable answer the pin still proceeds when the run did: refresh for a recorded
#       session theme or with --allow-unverified, --reuse only with the flag (otherwise
#       refresh_unverifiable / reuse_unverifiable); a fresh `create` always proceeds — the theme is
#       real by pin time and its id must reach the config — flagged `warn=pin_unvetted` before the pin keys.
#   --env <name>  (pin, and create/refresh WITH --pin-toml — without it the flag would be a silent
#       no-op, so it is refused: `--env requires --pin-toml`) — the `[environments.<name>]` block,
#       for the READ (store, dev theme id, token) and the pin alike: one name, one block, so a
#       preview can never be pushed to one environment's store and pinned into another's. Default:
#       $SHOPIFY_FLAG_ENVIRONMENT (the same selector `shopify theme dev -e` reads), else `dev`,
#       else `development` — by NAME, never by count (a single block under any other name is not
#       auto-picked) — else the top-level keys when an uncommented top-level `theme =`/`store =`
#       precedes the first block (`env=-`), else refuse (`error=ambiguous_env`, naming the selector
#       THIS subcommand accepts) rather than guess which one the dev server reads. The one relaxation is for READING: when
#       every `store =` in the file is the same store no choice can target the wrong one, so the
#       read falls back to file order (`env=*`) — the pin still refuses, since which block the dev
#       server resolves is still unknown.
#   --store <handle|domain>  (every subcommand) — the store to talk to: a myshopify handle,
#       <handle>.myshopify.com or its https:// URL; default $SHOPIFY_STORE, else (refresh only) the
#       `store=<s>` on the theme's last `session-theme: <id>` line under .claude/tasks, else the toml's
#       `store =` (theme-json.sh's flag and precedence). In a toml whose blocks name different stores with
#       none named dev/development it also picks the block naming that store (a store no block
#       names is still `error=ambiguous_env` there). A store other than
#       the resolved block's is a FOREIGN store, and the toml's other values do not reach it:
#         token   — a Theme Access token is minted PER STORE, so only $SHOPIFY_CLI_THEME_TOKEN is
#                   used, else the CLI's logged-in session (`auth=cli-session`); a CLI auth rejection
#                   adds a `hint=` naming where the token came from (or the session) and which
#                   store refused it.
#         overlay — the dev theme (the settings source) lives on the toml's store, out of the
#                   token's reach: `create` is refused before the build (`error=overlay_store_mismatch`
#                   — a fresh theme without settings has no templates and 404s; `--duplicate-of`
#                   copies a theme ON that store and is allowed); `refresh` pushes
#                   code only anyway; `info` adds
#                   `note=dev_theme_other_store`.
#         pin     — `pin` and `--pin-toml` are refused (`error=pin_store_mismatch`): the block names
#                   another store, so `shopify theme dev` would look for the pinned id there.
#       `--env` naming the block whose store it is makes that store the toml's own — no longer foreign.
#
# Output is `key=value` lines on stdout. Errors print `error=<reason>` and exit non-zero.
# A failed code push prints `cli_answer=<first 300 chars of the CLI's stdout|empty>`, log= and the
# stderr tail without the host's `<claude-code-hint … />` tag; a plain create whose push failed with
# no cap wording while the pre-push listing held 100+ themes is `error=theme_limit count=<n>`.
# Pushes retry on a Shopify `Throttled` answer (pauses: $FE_CPT_THROTTLE_WAITS, default "20 60");
# a throttle that holds is reported as `cause=throttled`.
# After the overlay push, `create` pulls the settings patterns back off the target and reports
# `overlay=verified|partial|unverified|skipped|empty` — Shopify silently drops a *.json file whose
# section/block types this branch's code lacks while the push exits 0 (see verify_overlay). Each
# dropped file prints `warn=overlay_file_dropped file=… [unknown_types=…]`; the run still exits 0.
# A dev-theme pull that wrote no *.json at all is `error=overlay_pull_failed` on a fresh create
# (the theme is deleted) and `overlay=empty` + `warn=overlay_empty` on --reuse (nothing overlaid,
# the theme keeps its settings) — gated before the read-back, independent of the switch below.
# The overlay SOURCE is vetted before create's build: when the listing answered, names themes and
# spells ids this script can match but does NOT carry the toml's `theme =` id, create refuses
# `error=dev_theme_not_found` — nothing built, nothing pushed. refresh reads no dev theme: it
# neither needs a `theme =` line nor checks one. Same evidence bar and
# same unliftability as refresh's `theme_not_found`; without it a deleted dev theme let the code
# push land and only the settings pull fail, leaving the theme in that mixed state.
# FE_CPT_OVERLAY_VERIFY=0 skips the read-back; FE_CPT_OVERLAY_VERIFY_WAIT sets its re-check pause.
# The read-back pulls go through push_retry too, so on a throttled store they can add the
# $FE_CPT_THROTTLE_WAITS pauses AFTER every piece of real work has already succeeded.
# Requires: shopify CLI, jq; npm (and node, to read package.json) unless --no-build or the
# checkout has no ./package.json — that build is skipped, and skipped without looking for node.

set -euo pipefail

# The `# Usage:` block above, verbatim — the suite pins the two together: the header is the
# human-readable contract, this is what `--help` prints.
USAGE='Usage:
  create-preview-theme.sh info   (with ./multi-brand/brands/: brands=… note=brand_required — a build needs --brand)
  create-preview-theme.sh create --name "<NAME>" [--reuse] [--no-build] [--build-script <name>]
                                 [--brand <b>] [--ignore-extra "<glob>"] [--pin-toml [--env <name>]]
                                 [--allow-unverified] [--allow-dev-theme]
  create-preview-theme.sh create --name "<NAME>" --duplicate-of <theme-id|name> [--brand <b>]
                                 [--no-build] [--build-script <name>] [--ignore-extra "<glob>"]
                                 [--pin-toml [--env <name>]]
  create-preview-theme.sh refresh --theme <ID> | <ID> [--no-build] [--build-script <name>] [--brand <b>]
                                  [--ignore-extra "<glob>"] [--pin-toml [--env <name>]]
                                  [--allow-unverified] [--allow-dev-theme]
  create-preview-theme.sh pin --theme <ID> [--env <name>]
  Common: [--store <handle|domain>]   (default: $SHOPIFY_STORE, else the toml store)'

# Answered before the install checks and the toml read below: "how do I call this" must not depend
# on a shopify CLI, a config or a store — the checks still gate every real subcommand.
for _a in ${1+"$@"}; do
  case "$_a" in
    --help|-h) printf '%s\n' "$USAGE" "Full contract: the header of $0"; exit 0 ;;
  esac
done
unset _a

# Customizer content copied from the dev theme; everything else is code from the repo.
SETTINGS_PATTERNS=(
  "config/settings_data.json"
  "templates/*.json"
  "templates/**/*.json"
  "sections/*.json"
)

# Canonical Shopify theme directories. We assemble ONLY these into a clean temp dir and
# push that (never `--path .`), so non-theme paths in the repo (multi-brand build sources,
# tmp/ artifacts, metaobjects-def.json, src/, schemas/, node_modules/, …) are physically
# absent from the push root. This is stricter than `--only` globs: Shopify's matcher is
# loose (e.g. `--only "snippets/**"` also re-captures nested multi-brand/**/snippets/*),
# so a whitelist glob leaks; a clean directory cannot. Repo-agnostic, no .shopifyignore
# dependency. Without this the CLI crashes parsing the API's rejection of an invalid asset.
THEME_DIRS=( assets blocks config layout locales sections snippets templates )

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
[ -f "$SCRIPT_DIR/_shopify-common.sh" ] || { printf 'error=common_lib_not_found path=%s\n' "$SCRIPT_DIR/_shopify-common.sh"; exit 1; }
. "$SCRIPT_DIR/_shopify-common.sh"
[ -f "$SCRIPT_DIR/session-theme.sh" ] || { printf 'error=session_lib_not_found path=%s\n' "$SCRIPT_DIR/session-theme.sh"; exit 1; }
. "$SCRIPT_DIR/session-theme.sh"
TOML="${TOML_PATH:-$(default_toml_path)}"

fail() { printf 'error=%s\n' "$1"; exit 1; }
# a flag that takes a value must not be the last arg — a bare `shift 2` past the end of $@
# kills the whole script silently under `set -e`, with no error= line for the caller
need_val() { [ "$1" -ge 2 ] || fail "missing value for $2"; }

command -v shopify >/dev/null 2>&1 || fail "shopify CLI not found on PATH"
command -v jq >/dev/null 2>&1 || fail "jq not found on PATH (install: brew install jq)"
[ -f "$TOML" ] || fail "config not found: $TOML (run from the project root, or set TOML_PATH)"

# The subcommand is resolved BEFORE the config is parsed. `pin` is the one mode that WRITES the
# toml, and a missing or malformed `theme =` line is exactly the state it exists to repair — so
# the two hard stops on that value below must not kill it before it runs.
MODE="${1:-}"; shift || true

# --env is parsed per mode below, but which `[environments.*]` block the config is READ from has to
# be settled BEFORE the first read: the store, the dev theme id and the Theme Access token all come
# out of one block, and a file-order read hands the CLI one environment's store with another's
# token — a preview theme pushed to the production store. The scan mirrors the per-mode grammars
# (a value-taking flag's value is skipped, so `--name --env` is a name), and the assert after each
# of those loops is what keeps the two readings from drifting apart.
CPT_ENV_ARG=""; CPT_PIN_ARG=0; CPT_STORE_ARG=""; CPT_DUP_ARG=""; CPT_THEME_ARG=""
scan_env_arg() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --env) [ $# -ge 2 ] || return 0; CPT_ENV_ARG="$2"; shift 2 ;;
      --store) [ $# -ge 2 ] || return 0; CPT_STORE_ARG="$2"; shift 2 ;;
      --duplicate-of) [ $# -ge 2 ] || return 0; CPT_DUP_ARG="$2"; shift 2 ;;
      --pin-toml) CPT_PIN_ARG=1; shift ;;
      --theme) [ $# -ge 2 ] || return 0; CPT_THEME_ARG="$2"; shift 2 ;;
      --name|--build-script|--ignore-extra|--brand) [ $# -ge 2 ] || return 0; shift 2 ;;
      [0-9]*) [ -n "$CPT_THEME_ARG" ] || CPT_THEME_ARG="$1"; shift ;;
      *) shift ;;
    esac
  done
}
scan_env_arg "$@"
# Every `session-theme: <id>` line the workspaces under the cwd and under the repo root record: a
# theme kept in a subdirectory runs from there.
session_theme_lines() { # $1 = theme id
  local top notes=(.claude/tasks/*/notes.md)
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  [ -z "$top" ] || notes+=("$top"/.claude/tasks/*/notes.md)
  grep -hsE "session-theme: $1([^0-9]|\$)" "${notes[@]}" 2>/dev/null || true
}
# A refresh with no --store and no $SHOPIFY_STORE goes to the store the theme's last
# `session-theme: <id> … store=<s>` line names: a theme made on another store is not on the toml's.
CPT_REC_STORE=""
if [ "$MODE" = refresh ] && [ -z "$CPT_STORE_ARG" ] && [ -z "${SHOPIFY_STORE:-}" ]; then
  case "$CPT_THEME_ARG" in ''|*[!0-9]*) ;; *)
    CPT_REC_STORE="$(session_theme_lines "$CPT_THEME_ARG" | tail -1 | grep -oE 'store=[^[:space:]]+' | tail -1 | cut -d= -f2- || true)"
    [ -z "$CPT_REC_STORE" ] || CPT_REC_STORE="$(store_handle "$CPT_REC_STORE")" || CPT_REC_STORE="" ;;
  esac
fi
STORE_OVERRIDE="${CPT_STORE_ARG:-${SHOPIFY_STORE:-$CPT_REC_STORE}}"
if [ -n "$CPT_STORE_ARG" ]; then STORE_FROM="--store"
elif [ -n "${SHOPIFY_STORE:-}" ]; then STORE_FROM="\$SHOPIFY_STORE"
elif [ -n "$CPT_REC_STORE" ]; then STORE_FROM="the session-theme: $CPT_THEME_ARG line in .claude/tasks/*/notes.md"
else STORE_FROM="the \`store =\` line in $TOML"; fi
# an override the caller may not know is in effect (a stale export) must be named in every refusal it causes
SRC_NOTE="${STORE_OVERRIDE:+ ($STORE_FROM)}"
[ "$STORE_FROM" != "\$SHOPIFY_STORE" ] || SRC_NOTE=" (\$SHOPIFY_STORE — unset it if it was exported for another project)"
# `--env` without `--pin-toml` is refused by the create/refresh loops below, and that refusal is
# the answer the developer needs — not a config error about a block the run would never use. So
# that combination resolves the DEFAULT block, tolerating a failure it is about to moot.
CPT_ENV_UNUSABLE=0
case "$MODE" in
  create|refresh) [ -z "$CPT_ENV_ARG" ] || [ "$CPT_PIN_ARG" -eq 1 ] || CPT_ENV_UNUSABLE=1 ;;
esac
# …and which escape hatch the refusal names has to be one THIS invocation can take: `--env` is a
# pin flag, so naming it to a `create` that passed no --pin-toml only swaps one refusal for the
# other, and `info` has no --env at all.
case "$MODE" in
  pin) CPT_ENV_FIX='re-run with --env <name>' ;;
  create|refresh)
    if [ "$CPT_PIN_ARG" -eq 1 ]; then CPT_ENV_FIX='re-run with --env <name>'
    else CPT_ENV_FIX='export SHOPIFY_FLAG_ENVIRONMENT=<name>, or re-run with --pin-toml --env <name> (which also pins this theme into that block)'; fi ;;
  *) CPT_ENV_FIX='export SHOPIFY_FLAG_ENVIRONMENT=<name> (this subcommand takes no --env)' ;;
esac
if [ "$CPT_ENV_UNUSABLE" -eq 1 ]; then
  toml_env_ready "" || toml_env_pick_by_store "$STORE_OVERRIDE" || true
else
  toml_env_ready "$CPT_ENV_ARG" || toml_env_pick_by_store "$STORE_OVERRIDE" || fail "$(toml_env_error "$CPT_ENV_FIX")"
fi

# --- parse shopify.theme.toml (token is read but NEVER printed) ---------------
DEV_THEME_ID="$(toml_value theme || true)"
TOML_STORE="$(toml_value store || true)"
STORE="${STORE_OVERRIDE:-$TOML_STORE}"
FOREIGN=0
if [ -n "$STORE_OVERRIDE" ] && [ -n "$TOML_STORE" ] && [ "$(toml_store_key "$STORE_OVERRIDE")" != "$(toml_store_key "$TOML_STORE")" ]; then
  FOREIGN=1; TOML_STORE="$(store_handle "$TOML_STORE" || true)"
fi
# The project's own credential wins: a $SHOPIFY_CLI_THEME_TOKEN exported for ANOTHER project (a common
# `theme dev` habit) would otherwise authenticate this repo's pushes against that store and die as an
# opaque CLI 401 naming neither source. The env var is the last resort — which is also the escape
# hatch for a token this file cannot supply, and the only token a foreign store can take. With no
# token at all the CLI's logged-in session authenticates (TOKEN_SOURCE=session).
TOKEN=""; TOKEN_SOURCE="env"
if [ "$FOREIGN" -eq 0 ]; then TOKEN="$(theme_token_from_toml)"; TOKEN_SOURCE="toml"; fi
[ -n "$TOKEN" ] || { TOKEN="${SHOPIFY_CLI_THEME_TOKEN:-}"; TOKEN_SOURCE="env"; }
[ -n "$TOKEN" ] || TOKEN_SOURCE="session"

# Only create (the overlay source) and info read the dev theme; refresh and a duplicate push code only.
DEV_READ=1
case "$MODE" in pin|refresh) DEV_READ=0 ;; create) [ -z "$CPT_DUP_ARG" ] || DEV_READ=0 ;; esac
[ "$DEV_READ" -eq 0 ] || [ -n "${DEV_THEME_ID:-}" ] || fail "no uncommented \`theme = \"...\"\` line in $TOML (env=$TOML_ENV)"
[ -n "${STORE:-}" ]        || fail "no uncommented \`store = \"...\"\` line in $TOML (env=$TOML_ENV)"

# A value that cannot be what it claims to be is a typo or a mis-parse, and handing it to the CLI is
# an opaque failure at best and the WRONG STORE at worst. A malformed dev theme id is the nastier
# one: the code push does not use it, so a theme IS created, and only the settings pull fails —
# which is how a run ends up reporting a pull error while an orphan theme burns a slot on the store.
if { [ "$MODE" = create ] || [ "$MODE" = info ]; } && [ "$DEV_READ" -eq 1 ]; then
  case "$DEV_THEME_ID" in *[!0-9]*)
    fail "invalid_dev_theme_id id='$DEV_THEME_ID' (expected digits — check the \`theme =\` line in $TOML)" ;;
  esac
fi
# the bare handle is what the CLI gets and what `store=` reports — never the .myshopify.com form
STORE="$(store_handle "$STORE")" \
  || fail "invalid_store store='$STORE' (expected a myshopify handle, <handle>.myshopify.com or its https:// URL — check $STORE_FROM)"

# Refused before any CLI call: no credential makes either of these runnable.
if [ "$FOREIGN" -eq 1 ]; then
  [ "$MODE" != create ] || [ -n "$CPT_DUP_ARG" ] || fail "overlay_store_mismatch store=$STORE$SRC_NOTE toml_store=$TOML_STORE dev_theme=$DEV_THEME_ID — create copies the customizer settings from the dev theme in $TOML, which lives on $TOML_STORE, and a fresh theme without them has no templates; nothing was built or pushed; refresh an existing preview theme on $STORE instead (\`refresh --store $STORE --theme <id>\`), copy a theme that lives there (\`create --name \"<name>\" --duplicate-of <theme> --store $STORE\`), or select the toml block whose store is $STORE: $CPT_ENV_FIX"
  [ "$MODE" != pin ] && { [ "$MODE" = info ] || [ "$CPT_PIN_ARG" -eq 0 ]; } \
    || fail "pin_store_mismatch store=$STORE$SRC_NOTE toml_store=$TOML_STORE — a pin writes the id into $TOML (env=$TOML_ENV), whose store is $TOML_STORE, so \`shopify theme dev\` would look for it on the wrong store; nothing was built, pushed or written; pass --env <the block whose store is $STORE>, or drop the pin"
fi
# consumed by `shopify`, never echoed; unset (not empty) without a token, so the CLI uses its login
if [ -n "$TOKEN" ]; then export SHOPIFY_CLI_THEME_TOKEN="$TOKEN"; else unset SHOPIFY_CLI_THEME_TOKEN; fi
print_auth() { [ "$TOKEN_SOURCE" != session ] || printf 'auth=cli-session\n'; }

# --- helpers ------------------------------------------------------------------
# Build flag arrays portably (bash 3.2 on macOS has no mapfile).
IGN=(); for p in "${SETTINGS_PATTERNS[@]}"; do IGN+=(--ignore "$p"); done   # settings to skip on code push
ONLY=(); for p in "${SETTINGS_PATTERNS[@]}"; do ONLY+=(--only "$p"); done   # settings-only, for the overlay
EXTRA_IGN=()   # extra --ignore patterns passed through from the CLI (--ignore-extra)

# Every temp path is built from an explicit $TMPDIR template: BSD `mktemp` (macOS) IGNORES $TMPDIR
# without one, so a caller — and the test that asserts nothing is left behind — cannot otherwise
# isolate a run. The bare form stays as a fallback for an unusable $TMPDIR.
TMPROOT="${TMPDIR:-/tmp}"; TMPROOT="${TMPROOT%/}"
mk_tmpd() { mktemp -d "$TMPROOT/fe-cpt.XXXXXX" 2>/dev/null || mktemp -d; }
mk_tmpf() { mktemp "$TMPROOT/fe-cpt.XXXXXX" 2>/dev/null || mktemp; }

# Temp dirs to clean up on exit (registered as they're created).
CLEAN_DIRS=()
PULL_PID=""; PULL_DIR=""; PULL_ERR=""
cleanup() {
  # An early exit (build/code-push failure) must not leave the backgrounded settings pull writing
  # into a directory we are about to delete. A still-uncollected pull also means its stderr log was
  # never reported to anyone, so that temp file goes too — reported logs must survive the exit.
  # The `wait` both reaps the job before the rm -rf below can race its last writes and swallows the
  # shell's own "Terminated: 15" job report, which bash writes to stderr for any signalled job and
  # which the caller would read as script output. Both redirections are load-bearing. SIGKILL follows
  # SIGTERM immediately and unconditionally: a CLI that traps TERM (oclif does) would otherwise hold
  # this `wait` — and with it the caller, which blocks on process exit — for the whole remaining pull,
  # long after `error=build_failed` was printed. The pull writes only into a dir we are deleting, so
  # there is nothing for a graceful unwind to save.
  if [ -n "${PULL_PID:-}" ]; then
    { kill "$PULL_PID" 2>/dev/null; kill -9 "$PULL_PID" 2>/dev/null; wait "$PULL_PID" 2>/dev/null; } 2>/dev/null || true
    rm -f "${PULL_ERR:-}"
  fi
  for d in ${CLEAN_DIRS[@]+"${CLEAN_DIRS[@]}"}; do rm -rf "$d"; done
  # A half-written pin temp lives NEXT TO the developer's toml (same dir = atomic rename), so an
  # interrupted run must not leave a dot-file behind in the repo root.
  [ -z "${PIN_TMP:-}" ] || rm -f "$PIN_TMP"
  [ -z "${PIN_META:-}" ] || rm -f "$PIN_META"
  return 0
}
trap cleanup EXIT

# Assemble a clean push root containing only the canonical theme dirs (post-build).
# Uses APFS clonefile (cp -Rc, instant/zero-copy) with a plain-copy fallback. Echoes the
# temp path; the caller registers it for cleanup. The repo's .shopifyignore is carried
# along so any intentional excludes still apply.
assemble_theme() {
  local dest d; dest="$(mk_tmpd)"
  for d in "${THEME_DIRS[@]}"; do
    if [ -e "$d" ]; then cp -Rc "$d" "$dest/" 2>/dev/null || cp -R "$d" "$dest/"; fi
  done
  # Carry .shopifyignore so intentional excludes still apply — BUT strip its locale-ignore
  # lines. Repos commonly `locales/*.json` (+ `!` negations) so routine deploys don't clobber
  # a one-time seed; on a freshly created/seeded preview theme that leaves NO locale files, so
  # the storefront/admin shows "Translation missing" everywhere (the CLI may not honour the `!`
  # negations). Dropping the locale lines makes the branch's locales always ship. Other excludes
  # (settings_data, templates, section groups) stay — we also guard those via --ignore + overlay.
  if [ -f .shopifyignore ]; then grep -vE 'locales/' .shopifyignore > "$dest/.shopifyignore" 2>/dev/null || true; fi
  printf '%s' "$dest"
}

# One `theme list` call per run, shared by the name / id / role lookups below (each of those runs in a
# command substitution, i.e. a subshell, so the cache only survives if load_theme_list is called from
# the PARENT shell first — every call site does).
THEME_LIST=""; THEME_LIST_LOADED=0; THEME_LIST_OK=0; THEME_LIST_SILENT=1; LIST_ERR=""
load_theme_list() {
  [ "$THEME_LIST_LOADED" -eq 1 ] && return 0
  THEME_LIST_LOADED=1
  local raw
  [ -n "$LIST_ERR" ] || { LIST_ERR="$(mk_tmpf)"; CLEAN_DIRS+=("$LIST_ERR"); }
  raw="$(shopify theme list --store "$STORE" --json --no-color 2>"$LIST_ERR" || true)"
  [ -z "$raw" ] || THEME_LIST_SILENT=0
  # A banner before the JSON would leave every lookup below (the live-theme guard included) blind, so
  # it is trimmed first; then record whether what remains actually parses: a listing the callers
  # cannot read is UNKNOWN, never "not the live theme".
  THEME_LIST="$(printf '%s' "$raw" | theme_list_trim)"
  [ -n "$THEME_LIST" ] && printf '%s' "$THEME_LIST" | jq empty >/dev/null 2>&1 && THEME_LIST_OK=1
  # a store always lists at least its live theme, so valid JSON naming no theme is an outage too —
  # read as an answer it would clear every id through the "absent id proceeds" branch
  [ "$THEME_LIST_OK" -eq 1 ] && ! printf '%s' "$THEME_LIST" | jq -e 'any(.. | objects; has("id"))' >/dev/null 2>&1 && THEME_LIST_SILENT=1
  return 0
}
# 1 = the CLI answered but nothing parseable came out. A SILENT call (the listing failed) is not this
# case: it must not brick the refresh of a recorded session theme — anything else is refused as
# refresh_unverifiable / reuse_unverifiable at the call sites.
theme_list_unreadable() { [ "$THEME_LIST_SILENT" -eq 0 ] && [ "$THEME_LIST_OK" -ne 1 ]; }
# the recorded session theme is the one write target a listing outage may not block (every routine
# refresh is that id); an id lookup across every workspace under ./.claude/tasks, not the skills'
# per-stream provenance gate. No `| grep -q`: pipefail could turn a recorded id into "unrecorded"
session_theme_recorded() { [ -n "$(session_theme_lines "$1")" ]; }
theme_name_by_id() { load_theme_list; theme_list_field "$THEME_LIST" "$1" name; }
theme_role_by_id() { load_theme_list; theme_list_field "$THEME_LIST" "$1" role; }
theme_found_by_id() { # 0 = the parsed listing contains an object with this id
  load_theme_list
  printf '%s' "$THEME_LIST" | jq -e --arg id "$1" 'any(.. | objects; (.id|tostring|sub(".*/";""))==$id)' >/dev/null 2>&1
}
# 0 = the listing spells at least one id the compare above can actually match. A refusal built on
# "the listing does not carry this id" is only as good as the dialect it reads: a listing whose ids
# are all `null` (or some future shape with no numeric tail) says nothing about a numeric target,
# and treating that as proof of deletion would brick every refresh with no flag to lift it.
theme_list_speaks_numeric_ids() {
  load_theme_list
  printf '%s' "$THEME_LIST" | jq -e 'any(.. | objects; (.id|tostring|sub(".*/";""))|test("^[0-9]+$"))' >/dev/null 2>&1
}
# Every id matching the name — Shopify allows duplicate theme names, so a single `head -1` here silently
# picked whichever theme the API happened to list first and the push target flipped between runs.
theme_ids_by_name() {
  load_theme_list
  printf '%s' "$THEME_LIST" | jq -r --arg n "$1" '.. | objects | select(.name==$n) | .id' 2>/dev/null || true
}

# A Theme Access token is minted PER STORE, so the CLI's auth rejection almost always means the token
# belongs to another store — the one thing its raw output never says (theme-json.sh's wording).
# Without a token it is the CLI session that failed: no login (the CLI cannot prompt without a TTY),
# or a login whose account has no access to this store.
auth_hint() { # $1 = file holding the CLI's stderr — one hint line, only when it IS an auth rejection
  if ! grep -qiE '(^|[[:space:]])401([[:space:]]|$)|unauthorized|invalid api key or access token' "$1" 2>/dev/null; then
    [ "$TOKEN_SOURCE" = session ] \
      && grep -qiE 'not logged in|log in to shopify|auth login|credentials are invalid|(failed|unable) to prompt|not authorized|(^|[[:space:]])403([[:space:]]|$)' "$1" 2>/dev/null \
      || return 0
  fi
  local domain src fix; domain="$(store_domain "$STORE")"
  if [ "$TOKEN_SOURCE" = session ]; then
    printf 'hint=no Theme Access token for %s and the Shopify CLI session cannot reach it — run `shopify auth login` with an account that has access to %s (or `shopify auth logout` first if the wrong account is logged in), or export SHOPIFY_CLI_THEME_TOKEN with %s'"'"'s own Theme Access password\n' "$domain" "$domain" "$domain"
    return 0
  fi
  if [ "$TOKEN_SOURCE" = toml ]; then
    src="$TOML"; fix="the password= in $TOML is not $domain's — mint $domain's own Theme Access password (Shopify admin → Apps → Theme Access) and put it there"
  else
    src="\$SHOPIFY_CLI_THEME_TOKEN"; fix="export SHOPIFY_CLI_THEME_TOKEN with $domain's own Theme Access password"
  fi
  printf 'hint=a Theme Access token is minted PER STORE — this one came from %s and the request went to %s, so a token belonging to any other store cannot authenticate it: %s\n' "$src" "$domain" "$fix"
}
# a refusal caused by a listing that never answered — which an auth rejection is
fail_listing() { printf 'error=%s\n' "$1"; auth_hint "${LIST_ERR:-/dev/null}"; exit 1; }

# Never write to the PUBLISHED theme: a mistyped `refresh --theme <id>` or a `--reuse` name colliding
# with the live theme would push branch code (and then the dev theme's settings) onto the storefront.
# An EMPTY listing (the call failed) leaves the role unknown here — the call sites then refuse every
# target but a recorded session theme (refresh_unverifiable / reuse_unverifiable), so an outage
# cannot brick a routine refresh yet clears nothing else — and a listing that came back and cannot
# be read is refused outright: that is the one input shape where "no role matched" means nothing.
assert_not_live() { # $1 = target theme id
  local role
  role="$(theme_role_by_id "$1" | tr 'A-Z' 'a-z')"
  if role_is_live "$role"; then
    fail "live_theme_write_refused theme=$1 role=$role name=$(theme_name_by_id "$1") — that is the PUBLISHED theme; pass an unpublished/preview theme id"
  fi
  if [ -z "$role" ] && theme_list_unreadable; then
    fail "cli_list_unreadable theme=$1 — \`shopify theme list --json\` returned output that is not JSON, so the live-theme guard cannot clear this target; check \`shopify theme list\` by hand and re-run"
  fi
  # id present in a listing we CAN read, but no role on it — a list-shape drift (role renamed/moved)
  # would otherwise clear every target, the published theme included. An id ABSENT from the listing
  # stays non-fatal like the silent-listing case: absence is what a fresh/paginated-away theme looks
  # like, and pre-existing behavior let it through.
  if [ -z "$role" ] && theme_found_by_id "$1"; then
    fail "live_role_unreadable theme=$1 — the theme is in \`shopify theme list --json\` but carries no readable role, so the live-theme guard cannot clear it; check the listing by hand and re-run"
  fi
  return 0
}

# Toml-based, never role-based: needs no listing, so an outage (and ALLOW_UNVERIFIED) cannot disarm it.
# The notes exemption covers a hand-written toml id `pin` left as pin=unchanged (no marker, no tag):
# then DEV_THEME_ID IS the session theme and only the recorded `session-theme:` line says so
ALLOW_UNVERIFIED=0; ALLOW_DEV_THEME=0
assert_not_dev_theme() { # $1 = target id, $2 = context name for the message
  local dev hit=0
  for dev in $(shared_dev_theme_ids "$TOML" "$DEV_THEME_ID" "$TOML_ENV_FROM" "$TOML_ENV_TO"); do
    [ "$1" = "$dev" ] && hit=1
  done
  [ "$hit" -eq 1 ] || return 0
  [ "$ALLOW_DEV_THEME" -eq 0 ] || return 0
  session_theme_recorded "$1" && return 0
  printf 'error=dev_theme_write_refused theme=%s name=%s — the shopify.theme.toml of this checkout names this id as the shared dev theme (its settings source, or an id a pin superseded — unless you pinned this id by hand) and no workspace under .claude/tasks records it as session-theme; nothing was pushed\n' "$1" "$2"
  printf 'hint=if this IS your session theme, record it first — `- <date> session-theme: %s (<name>) <preview_url>` in .claude/tasks/<work-id>/notes.md (session-theme.md step 4) — and re-run; otherwise push to a session/preview theme (`create --name "<name>" --reuse --pin-toml` makes one), or pass --allow-dev-theme to overwrite the shared dev theme deliberately\n' "$1"
  exit 1
}

# The overlay SOURCE is as deletable as the target, and nothing used to vet it: the code push does
# not use DEV_THEME_ID, so a stale `theme =` line let the push land and only the settings pull fail
# — the theme then carried this branch's code over the settings it already had. Same evidence bar
# as refresh's theme_not_found: only a listing that answered, parsed and spells ids this matcher
# can read may claim absence, and no flag lifts it (absence is deletion, not an outage).
assert_dev_theme_listed() {
  # only create gets here, and it has already refused an empty or non-numeric value — but a claim
  # about an id has to be about an id. A foreign store's listing cannot carry it at all.
  [ "$FOREIGN" -eq 0 ] || return 0
  case "${DEV_THEME_ID:-}" in ''|*[!0-9]*) return 0 ;; esac
  load_theme_list
  if [ "$THEME_LIST_SILENT" -eq 0 ] && [ "$THEME_LIST_OK" -eq 1 ] \
     && theme_list_speaks_numeric_ids && ! theme_found_by_id "$DEV_THEME_ID"; then
    fail "dev_theme_not_found dev_theme=$DEV_THEME_ID store=$STORE — the theme pinned in $TOML (the overlay source) is not listed on the store (a deleted theme looks like this); nothing was built or pushed; pin an existing theme with \`pin --theme <ID>\` or fix the toml"
  fi
  return 0
}
# Tolerant: `2>/dev/null` swallows jq parse errors (load_theme_list decides what an unparseable
# listing means), and `|| true` neutralizes a no-match / SIGPIPE pipeline status so a
# bare `VAR=$(json_field …)` can't abort the script under `set -e` (the `[ -n "$THEME_ID" ]`
# guard after the code push handles an empty result instead). NB: a `first(.. | objects | .[$f]?)` rewrite is WRONG — it returns
# empty for the wrapping object — so keep the `| head -1` form.
json_field() { printf '%s' "$1" | jq -r --arg f "$2" '.. | objects | .[$f]? // empty' 2>/dev/null | head -1 || true; }

# Report a push failure with the REAL cause, not a truncated trace. Keeps the full
# stderr log (in $ERR) and points to it, plus shows the last 25 lines inline. Shopify
# crashes ("undefined method 'dig' for nil") when an invalid asset is rejected — the
# offending file is named a few lines above the ruby trace, so show enough context.
push_fail() { # $1 = error code; $2 (create only) = theme name to scan for a this-run-created orphan; $3 = a kept duplicate's id
  printf 'error=%s\n' "$1"
  auth_hint "$ERR"
  # A throttle that held through the retries is an actionable state of its own: the fix is outside
  # this run (stop the competing consumer or wait), not "check the asset the trace names".
  if grep -qi 'throttled' "$ERR"; then
    printf 'cause=throttled — the store+token rate limit held through the retries; a `shopify theme dev` running against this store draws on the same budget — stop it (or wait a minute) and re-run\n'
  fi
  [ -z "${2:-}" ] || reap_created_orphan "$2"
  [ -z "${3:-}" ] || printf 'theme=%s — the duplicate is kept and still carries the source theme code; re-push with `refresh --theme %s --store %s`\n' "$3" "$3" "$STORE"
  print_cli_answer "${PUSH_OUT:-}"
  printf 'log=%s\n' "$ERR"
  stderr_tail "$ERR"
  exit 1
}
# The CLI may say why only on stdout (--json), so its answer is quoted; C locale: a byte that is not
# valid UTF-8 must not abort the excerpt.
print_cli_answer() { # $1 = the CLI's stdout
  local a; a="$(printf '%s' "$1" | LC_ALL=C tr -s '[:cntrl:]' ' ' | LC_ALL=C cut -c1-300)"
  printf 'cli_answer=%s\n' "${a:-empty}"
}
# The host strips the CLI's `<claude-code-hint … />` tag from what the caller sees, so a log holding
# only that tag read as an empty block; it is dropped here and an empty remainder is said out loud.
stderr_tail() { # $1 = stderr log
  local t; t="$(grep -v '<claude-code-hint' "$1" 2>/dev/null | tail -n 25 || true)"
  printf -- '--- last 25 lines of shopify stderr ---\n'
  if [ -n "$t" ]; then printf '%s\n' "$t"; else printf '(no error text on stderr)\n'; fi
}

# Domaine env files fill an UNSET variable only — a set-but-empty FE_CPT_THROTTLE_WAITS (retrying
# disabled) stays exactly that.
if [ -z "${FE_CPT_THROTTLE_WAITS+x}" ]; then
  _v="$(domaine_env FE_CPT_THROTTLE_WAITS)"; [ -n "$_v" ] && FE_CPT_THROTTLE_WAITS="$_v"
fi
if [ -z "${FE_CPT_OVERLAY_VERIFY+x}" ]; then
  _v="$(domaine_env FE_CPT_OVERLAY_VERIFY)"; [ -n "$_v" ] && FE_CPT_OVERLAY_VERIFY="$_v"
fi
if [ -z "${FE_CPT_OVERLAY_VERIFY_WAIT+x}" ]; then
  _v="$(domaine_env FE_CPT_OVERLAY_VERIFY_WAIT)"; [ -n "$_v" ] && FE_CPT_OVERLAY_VERIFY_WAIT="$_v"
fi
# a non-numeric pause would hand `sleep` an argument it refuses under `set -e`; `1.2.3` passes a
# bytes-only filter, so multi-dot values are rejected too
OVERLAY_VERIFY_WAIT="${FE_CPT_OVERLAY_VERIFY_WAIT:-2}"
case "$OVERLAY_VERIFY_WAIT" in ''|.|*.*.*|*[!0-9.]*) OVERLAY_VERIFY_WAIT=2 ;; esac

# Shopify rate-limits per store+token, and a running `shopify theme dev` against the same store
# draws on the SAME budget — so a bulk push can land a 429 `Throttled` (observed live at 0% upload)
# while every other call is healthy. Two spaced retries absorb the transient case;
# FE_CPT_THROTTLE_WAITS overrides the pauses (tests pass "0 0"; an empty value disables retrying).
push_retry() { # $1 = stderr log; rest = the push argv. 0 → $PUSH_OUT holds stdout; 1 → $1 holds the last stderr
  local err="$1" w; shift
  PUSH_OUT="$("$@" 2>"$err")" && return 0
  for w in ${FE_CPT_THROTTLE_WAITS-20 60}; do
    grep -qi 'throttled' "$err" || return 1
    sleep "$w"
    PUSH_OUT="$("$@" 2>"$err")" && return 0
  done
  return 1
}

# After a failed `--unpublished` push: the CLI creates the theme server-side FIRST and uploads
# second, so a mid-upload failure (a held throttle above all) leaves a code-less theme this run
# created and nobody can name — burning a slot toward the 20/100 cap with no `created_theme=` line.
# Attribution is the pre-push snapshot: an id wearing the name NOW that was not there BEFORE the
# push is ours. Exactly one — zero means the server-side create never happened, and two or more
# means a concurrent run, where deleting on a guess could take someone else's theme.
PRE_NAME_IDS=""
reap_created_orphan() { # $1 = the create's theme name; prints created_theme= lines when attributable
  # the snapshot must not be answered from the cache — reset and re-list
  THEME_LIST_LOADED=0; THEME_LIST_OK=0; THEME_LIST_SILENT=1; THEME_LIST=""
  load_theme_list
  [ "$THEME_LIST_OK" -eq 1 ] || return 0   # silent/unreadable fresh listing — cannot attribute, leave it
  local post id new n deleted
  post="$(theme_ids_by_name "$1" | grep '^[0-9][0-9]*$' || true)"
  new=""; n=0
  for id in $post; do
    case " $PRE_NAME_IDS " in *" $id "*) ;; *) new="$id"; n=$((n + 1)) ;; esac
  done
  [ "$n" -eq 1 ] || return 0
  deleted="no"
  if shopify theme delete --store "$STORE" --theme "$new" --force >/dev/null 2>&1; then deleted="yes"; else deleted="failed"; fi
  printf 'created_theme=%s\n' "$new"
  printf 'created_theme_deleted=%s\n' "$deleted"
  return 0
}

# The settings pull needs only the dev theme id, which is known before the build — so run it in the
# BACKGROUND and collect it in overlay_settings, where it overlaps the (usually far longer) npm build
# and the code push. Nothing before overlay_settings may `wait` for it: the error PRECEDENCE
# build_failed → push_code_failed/theme_limit → overlay pull/push is a caller-visible contract, and
# waiting earlier would let a pull failure jump the queue.
start_settings_pull() {
  PULL_DIR="$(mk_tmpd)"; CLEAN_DIRS+=("$PULL_DIR")
  PULL_ERR="$(mk_tmpf)"
  # </dev/null: a background job inherits the script's stdin, so a CLI that decided to prompt would
  # both steal it and hang the `wait` invisibly — fail fast instead.
  shopify theme pull --store "$STORE" --theme "$DEV_THEME_ID" --path "$PULL_DIR" "${ONLY[@]}" --nodelete \
    </dev/null >/dev/null 2>"$PULL_ERR" &
  PULL_PID=$!
  return 0
}

# first non-blank line, for a stderr whose wording no pattern recognized
first_line() { grep -v -e '^[[:space:]]*$' -e '<claude-code-hint' "$1" | head -1 | sed -E 's/^[[:space:]]*//' || true; }

# Report a failed overlay so the caller can act on it, and never leave a theme behind that only this
# run knows about. Deleting FIRST keeps the cleanup independent of the best-effort cause extraction
# at the call sites: a no-match grep in a bare `reason=$(…)` assignment aborts the script under
# `set -euo pipefail` before both the delete and the report, silently orphaning the new theme.
# A --reuse target pre-existed, so it is never deleted — but it now carries this branch's code with
# unmatched settings, and that mixed state has to be said out loud.
overlay_fail() { # $1 = error code, $2 = target theme, $3 = reused, $4 = stderr log, $5 = cause (may be empty)
  local deleted="no"
  if [ "$3" != "true" ]; then
    if shopify theme delete --store "$STORE" --theme "$2" --force >/dev/null 2>&1; then deleted="yes"; else deleted="failed"; fi
  fi
  printf 'error=%s\n' "$1"
  printf 'cause=%s\n' "${5:-see the shopify stderr below}"
  printf 'dev_theme_id=%s\n' "$DEV_THEME_ID"
  # `created_theme=` is a claim about a theme THIS RUN created, and a reader acts on
  # `created_theme_deleted=no` by cleaning an orphan up — so a pre-existing --reuse target is reported
  # under its own key instead
  if [ "$3" = "true" ]; then
    printf 'theme=%s\n' "$2"
    printf 'reused=true\n'
    printf 'mixed_state=theme %s has THIS branch code but its settings are the pre-existing/partial ones — not a faithful preview until the overlay succeeds\n' "$2"
  else
    printf 'created_theme=%s\n' "$2"
    printf 'created_theme_deleted=%s\n' "$deleted"
  fi
  printf 'log=%s\n' "$4"
  stderr_tail "$4"
  exit 1
}

# Apply the dev theme's customizer settings onto $1 (target theme id), collecting the backgrounded
# pull on the way in.
#   $2 = "true" if the theme pre-existed (--reuse), else we created it this run.
# Three outcomes, and the caller acts differently on each: applied (return 0, carrying the read-back
# verdict in $OVERLAY_VERIFY — verified/partial/unverified/skipped, see verify_overlay, so an applied
# overlay is not automatically a complete one; `empty` = a --reuse target the pull gave nothing to
# overlay, left as it was); DRIFT — the dev theme
# is "ahead" of this branch (e.g. its templates/product.json references a block type whose schema
# lives only in another feature branch) so Shopify rejects that template, and since a partial overlay
# would give a misleading preview the only fix is duplicating the dev theme MANUALLY in the admin (a
# server-side copy keeps even drifted settings); anything else — a transient/auth failure that is
# simply worth retrying. stderr is captured, never swallowed.
overlay_settings() {
  local target="$1" reused="$2" tmp perr reason prc
  [ -n "$PULL_PID" ] || start_settings_pull
  prc=0; wait "$PULL_PID" || prc=$?
  # collected: cleanup() must not kill a recycled pid, and the log below outlives this process
  PULL_PID=""
  tmp="$PULL_DIR"; perr="$PULL_ERR"
  # ANY non-zero status is a failed pull (127 = already reaped included) — a backgrounded failure
  # must never read as a silent success. The overlay never ran, so the theme we created this run is
  # code-only: delete it and name it, or the caller cannot even tell which theme burns a slot.
  if [ "$prc" -ne 0 ]; then
    reason="$(grep -iE 'error|does not exist|forbidden|denied' "$perr" | head -1 | sed -E 's/^[[:space:]]*//' || true)"
    [ -n "$reason" ] || reason="$(first_line "$perr")"
    overlay_fail overlay_pull_failed "$target" "$reused" "$perr" "$reason"
  fi
  # a pull that exits 0 but wrote no settings file is not an overlay — pushing nothing would then
  # read back as "nothing missing" and stamp overlay=verified on a preview carrying default settings
  if [ -z "$(find "$tmp" -type f -name '*.json' 2>/dev/null | head -1)" ]; then
    [ "$reused" = "true" ] || overlay_fail overlay_pull_failed "$target" "$reused" "$perr" "the pull wrote no settings file (0 *.json) — check that dev_theme_id is a real theme with customizer content"
    OVERLAY_VERIFY="empty"; rm -f "$perr"; return 0
  fi
  if push_retry "$perr" shopify theme push --store "$STORE" --theme "$target" --path "$tmp" --nodelete "${ONLY[@]}"; then
    rm -f "$perr"
    verify_overlay "$target" "$tmp"   # exit 0 is the transport's opinion — read the overlay back
    return 0
  fi
  # Only real DRIFT (Shopify rejecting a setting whose code is missing from this branch) justifies the
  # manual-duplication verdict, so it is gated on the drift wording; a 503, a socket hang-up or an
  # auth rejection is a transient failure to RETRY and gets its own code. A bare `invalid` alternative
  # would match "Invalid API key or access token" — the highest-confidence possible misdiagnosis,
  # sending the developer to duplicate a theme by hand over an expired token.
  reason="$(grep -iE 'must be defined|invalid value|invalid setting|could not be synced|invalid (section|block|schema|type)|(section|block|schema|type) [^ ]+ does not exist' "$perr" | head -1 | sed -E 's/^[[:space:]]*//' || true)"
  if [ -n "$reason" ]; then
    overlay_fail settings_drift "$target" "$reused" "$perr" "$reason"
  fi
  # A held throttle gets its own cause: the generic grep below would fish the CLI's box-drawing
  # frame line out of the 429 output, burying the one hint that is actually actionable.
  if grep -qi 'throttled' "$perr"; then
    overlay_fail overlay_push_failed "$target" "$reused" "$perr" "throttled — a \`shopify theme dev\` running against this store draws on the token's rate limit; stop it (or wait a minute) and retry"
  fi
  # cause= is the machine-readable field the caller acts on — it must never stay a placeholder while
  # the real diagnostic sits in the log, so an unrecognized wording falls back to the first line
  reason="$(grep -iE 'error|fail|invalid|denied' "$perr" | head -1 | sed -E 's/^[[:space:]]*//' || true)"
  [ -n "$reason" ] || reason="$(first_line "$perr")"
  overlay_fail overlay_push_failed "$target" "$reused" "$perr" "$reason"
}

# --- overlay read-back --------------------------------------------------------
# `shopify theme push` exiting 0 with a clean stderr does not prove the files landed: Shopify
# validates theme JSON server-side and silently DROPS a file it rejects while the push reports
# success (the same class theme-json.sh's `set` read-back exists for). Observed live 2026-08-31:
# a dev theme's templates/product.json referenced a block type absent from this branch's schemas —
# the overlay "succeeded", the file never landed, every PDP on the preview 404'd. So after a clean
# overlay push the settings patterns are pulled back off the TARGET and every source *.json must be
# present. Presence only, by design: content can differ legitimately (Shopify re-stamps its /*…*/
# banner), and the verified failure class drops the whole file — which also means a --reuse
# target's pre-existing stale copy can still pass (known ceiling). A missing file is re-checked
# once after $OVERLAY_VERIFY_WAIT seconds (a read straight after a write can trail it), then
# reported as warn=overlay_file_dropped — a WARNING, not settings_drift: unlike the stderr-worded
# drift (where the push failed wholesale) everything else landed, the cheap recovery is fixing the
# one file via theme-json.sh set, and deleting the theme would only replay the same silent drop on
# the next create. A verify PULL that fails must never fail a run whose pushes all succeeded —
# that is overlay=unverified. FE_CPT_OVERLAY_VERIFY=0 skips the read-back (overlay=skipped); a
# pull that produced nothing to overlay never reaches it (overlay=empty, see overlay_settings).
OVERLAY_VERIFY="skipped"; OVERLAY_DROPPED=""
overlay_missing() { # $1 = overlay source dir, $2 = pulled-back dir → source *.json absent from $2
  ( cd "$1" && find . -type f -name '*.json' ) | sed 's|^\./||' | while IFS= read -r f; do
    [ -f "$2/$f" ] || printf '%s\n' "$f"
  done
}
overlay_unknown_types() { # $1 = dropped source file → types with no schema in the pushed code, comma-joined
  local t types body out=""
  # Every theme *.json Shopify serves carries an auto-generated /*…*/ banner, which jq refuses —
  # stripping it is what keeps the structural read below the live path instead of the fallback.
  # Only a LEADING banner is stripped: a /*…*/ further down is a settings value, not a comment.
  body="$(awk 'NR==1 && $0 ~ /^[ \t]*\/\*/ { skip=1 } skip { if (sub(/.*\*\//, "")) { skip=0; if (length) print }; next } { print }' "$1" 2>/dev/null || true)"
  if [ -n "$body" ] && printf '%s\n' "$body" | jq empty >/dev/null 2>&1; then
    # only the section/block `type` chains — a settings VALUE that happens to sit under a "type"
    # key is content, not a schema reference. `objects |` keeps a non-object inside a blocks
    # container from erroring out the collector, which would cost the whole file's type list.
    types="$(printf '%s\n' "$body" | jq -r 'def t: objects | ((.type? | strings), (.blocks[]? | t)); [.sections[]? | t] | unique | .[]' 2>/dev/null || true)"
  else
    # unparseable even without a banner — raw scan instead. On this path the list is a HINT, not a
    # definitive one: the schema check below only removes types it RECOGNIZES, so a content value
    # that happens to sit under a "type" key survives into unknown_types=.
    types="$(grep -oE '"type"[[:space:]]*:[[:space:]]*"[^"]+"' "$1" 2>/dev/null | sed -E 's/.*"([^"]*)"$/\1/' | sort -u || true)"
  fi
  # read, not `for t in $types` — an unquoted expansion would glob a type like "Bundle * Save"
  # against the checkout; a heredoc keeps $out in THIS shell where a pipe would not
  while IFS= read -r t; do
    # @app/@theme are placeholders; a type with odd characters would also poison the grep below
    case "$t" in ''|@*|*[!A-Za-z0-9_-]*) continue ;; esac
    [ -f "$TMP_CODE/sections/$t.liquid" ] && continue
    [ -f "$TMP_CODE/blocks/$t.liquid" ] && continue
    grep -qE "\"type\"[[:space:]]*:[[:space:]]*\"$t\"" "$TMP_CODE"/sections/*.liquid "$TMP_CODE"/blocks/*.liquid 2>/dev/null && continue
    out="$out,$t"
  done <<EOF
$types
EOF
  printf '%s' "${out#,}"
}
verify_overlay() { # $1 = target theme id, $2 = overlay source dir; fills OVERLAY_VERIFY/_DROPPED
  local target="$1" src="$2" verr vdir missing f t rows=""
  [ "${FE_CPT_OVERLAY_VERIFY:-1}" = "0" ] && return 0
  OVERLAY_VERIFY="unverified"
  vdir="$(mk_tmpd)"; CLEAN_DIRS+=("$vdir")
  # the stderr sink lives INSIDE the verify dir, so cleanup() reaps it even when the run aborts
  # mid-verify — a loose $TMPDIR file would just accumulate
  verr="$vdir/verify.err"
  # --nodelete is NOT decorative here: verify.err shares the pull target dir, and without the
  # flag the CLI is licensed to delete local files absent from the theme
  push_retry "$verr" shopify theme pull --store "$STORE" --theme "$target" --path "$vdir" "${ONLY[@]}" --nodelete </dev/null \
    || return 0
  missing="$(overlay_missing "$src" "$vdir")"
  if [ -n "$missing" ]; then
    # non-fatal like the pin step below: past this point the theme is real, and dying on sleep's
    # complaint would take the run non-zero without ever printing the id the caller needs
    sleep "$OVERLAY_VERIFY_WAIT" || true
    vdir="$(mk_tmpd)"; CLEAN_DIRS+=("$vdir")
    # a failed RE-pull keeps the first observation — loud beats silent here
    if push_retry "$verr" shopify theme pull --store "$STORE" --theme "$target" --path "$vdir" "${ONLY[@]}" --nodelete </dev/null; then
      missing="$(overlay_missing "$src" "$vdir")"
    fi
  fi
  [ -n "$missing" ] || { OVERLAY_VERIFY="verified"; return 0; }
  OVERLAY_VERIFY="partial"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    t="$(overlay_unknown_types "$src/$f")"
    rows="$rows$f"$'\t'"$t"$'\n'
  done <<EOF
$missing
EOF
  OVERLAY_DROPPED="$rows"
  return 0
}
# The overlay keys, printed with the theme keys on create: overlay= is the machine-readable
# verdict, and each dropped file gets its own warn= line so a caller that only skims for error=
# still sees the failure spelled out in the stream.
print_overlay_keys() {
  printf 'overlay=%s\n' "$OVERLAY_VERIFY"
  if [ "$OVERLAY_VERIFY" = "empty" ]; then
    printf 'warn=overlay_empty dev_theme_id=%s — the settings pull off the dev theme returned no *.json, so nothing was overlaid and the theme keeps its previous settings; check that the id is a real theme with customizer content, then re-run with --reuse (a re-push overwrites)\n' "$DEV_THEME_ID"
    return 0
  fi
  if [ "$OVERLAY_VERIFY" = "unverified" ]; then
    printf 'warn=overlay_unverified — the read-back pull failed, so whether every settings file landed is unknown; spot-check a key template (theme-json.sh get) before trusting the preview\n'
    return 0
  fi
  [ "$OVERLAY_VERIFY" = "partial" ] || return 0
  printf '%s' "$OVERLAY_DROPPED" | while IFS=$'\t' read -r f t; do
    [ -n "$f" ] || continue
    if [ -n "$t" ]; then printf 'warn=overlay_file_dropped file=%s unknown_types=%s\n' "$f" "$t"
    else printf 'warn=overlay_file_dropped file=%s\n' "$f"; fi
  done
  printf 'hint=Shopify rejected the file(s) server-side while the push reported success — the dev-theme customizer state references a section/block type this branch does not define, so the affected pages render 404 (missing template) or stale content. Fix the one file: pull it (theme-json.sh get), strip the unknown section/block entry plus its order/block_order reference, push it back with theme-json.sh set (read-back verified) — or duplicate the dev theme manually in the admin for a full-fidelity preview.\n'
}

# The pin keys, printed AFTER the theme keys on create/refresh: a caller reading the stream must
# have the theme id in hand before it learns anything about the toml.
PIN=0; PIN_ENV=""; PIN_FAIL=""
# The block the pin writes is the block the config was READ from — a pin into another environment
# would record a theme id that belongs to a store this run never touched. `-` (top-level keys) and
# `*` (a single-store file with no block to prefer) stay empty on purpose: pin_toml resolves the
# first itself and must keep REFUSING the second (error=ambiguous_env), which naming it would defeat.
sync_pin_env() {
  [ "$PIN_ENV" = "$CPT_ENV_ARG" ] || \
    fail "env_scan_mismatch read='$CPT_ENV_ARG' pin='$PIN_ENV' — the --env pre-scan and the $MODE argument loop disagree about the environment block; nothing was changed"
  [ -n "$PIN_ENV" ] || case "$TOML_ENV" in -|'*') ;; *) PIN_ENV="$TOML_ENV" ;; esac
}
print_pin_keys() {
  # `theme list` never gave a readable answer, so the pinned id could not be vetted against the
  # store — said BEFORE the pin keys, so a caller acting on pin= has already seen it. Standalone
  # `pin` refuses that state outright (error=theme_unverifiable) and never reaches this line.
  [ "$THEME_LIST_OK" -eq 1 ] || printf 'warn=pin_unvetted\n'
  if [ -n "$PIN_FAIL" ]; then
    printf 'pin=failed\n'
    printf 'pin_error=%s\n' "$PIN_FAIL"
    return 0
  fi
  printf 'pin=%s\n' "$PIN_ACTION"
  printf 'pin_env=%s\n' "$PIN_ENV_USED"
  # pin_toml resolves the block in its own pass over the file, so this is the one place the two
  # resolvers can be seen to agree — a divergence means the id was written into a block whose
  # store the run never touched
  [ "$PIN_ENV_USED" = "$TOML_ENV" ] || printf 'warn=pin_env_mismatch read_env=%s\n' "$TOML_ENV"
  printf 'commented_dupes=%s\n' "$PIN_DUPES"
  [ -z "$PIN_OLD" ] || printf 'superseded_theme_id=%s\n' "$PIN_OLD"
}

# A push root assembled from a cwd with no theme directory is EMPTY, and a code push carries no
# --nodelete — the store would drop every file of the theme it lands on. The wrong directory is
# not a build question, so this runs in both write modes before any of them.
require_theme_checkout() {
  local d
  for d in "${THEME_DIRS[@]}"; do
    if [ -d "$d" ]; then return 0; fi
  done
  fail "not_a_theme_checkout — $(pwd) has none of the theme directories (${THEME_DIRS[*]}), so there is nothing to push; run this from the theme repo root; nothing was built or pushed"
}

# The nearest ancestor holding a package.json, up to the repo boundary (the directory carrying
# .git, else /) — a package.json outside this checkout describes somebody else's project.
# Builtins only, so a no-node host still gets the answer. The walk starts at the PHYSICAL
# directory, as scripts/project-profile.sh resolves it: a symlinked project root would
# otherwise hide the parent package.json and push the subtree unbuilt.
package_json_ancestor() {
  local d i=0
  d="$(pwd -P)"
  while [ "$i" -lt 50 ]; do
    [ -e "$d/.git" ] && return 1
    [ "$d" = / ] && return 1
    d="${d%/*}"; [ -n "$d" ] || d=/
    [ -e "$d/package.json" ] && { printf '%s' "$d"; return 0; }
    i=$((i + 1))
  done
  return 1
}

NO_BUILD=0
BRAND_ARG=""
BUILD_SCRIPT="build"
BUILD_SCRIPT_SET=0
BUILT="no"
# Name-only, run as argv — the callers pre-approve this script's whole argv, so a value that
# reached a shell would run with no permission prompt (rationale: header). Refuse before the store.
known_brands() { (cd multi-brand/brands && ls -d -- */ 2>/dev/null | tr -d / | grep -E '^[A-Za-z0-9_-]+$' | paste -sd, -) || true; }
vet_build_script() {
  if [ -z "$BRAND_ARG" ] && [ "$NO_BUILD" -eq 0 ] && [ -d multi-brand/brands ]; then
    fail "brand_required known=$(known_brands) — this repo builds one brand at a time (multi-brand/brands/): pass --brand <the brand of the store you push to> or --no-build; nothing was built or pushed"
  fi
  if [ -n "$BRAND_ARG" ]; then
    case "$BRAND_ARG" in *[!A-Za-z0-9_-]*)
      fail "bad_brand ($BRAND_ARG) — --brand takes a brand code ([A-Za-z0-9_-]), passed to the build as BRAND; nothing was built or pushed" ;;
    esac
    if [ -d multi-brand/brands ]; then
      [ -d "multi-brand/brands/$BRAND_ARG" ] || fail "unknown_brand brand=$BRAND_ARG known=$(known_brands) — --brand takes a directory name under multi-brand/brands/; nothing was built or pushed"
    else
      printf 'note=brand_unchecked (no multi-brand/brands/ dir)\n'
    fi
    export BRAND="$BRAND_ARG"
  fi
  case "$BUILD_SCRIPT" in
    ''|-*|*[!A-Za-z0-9_.:-]*)
      fail "bad_build_script ($BUILD_SCRIPT) — --build-script takes the NAME of a script in ./package.json ([A-Za-z0-9_.:-], no leading dash), not a command; nothing was built or pushed" ;;
  esac
  # --no-build never reads package.json — the repo it runs in may legitimately not have one —
  # but the name is still vetted above, so a bogus value is never silently pocketed.
  [ "$NO_BUILD" -eq 1 ] && return 0
  # A checkout with no package.json here or above has nothing to build (a plain theme repo) —
  # skipping keeps the push, and needs neither node nor npm. One in a PARENT is the opposite:
  # the project has a build this subtree's push would ship stale, so the run is refused. An
  # EXPLICIT --build-script that cannot be run is refused too, never silently dropped. The skip
  # needs the ENTRY to be absent, not merely resolvable: a dangling package.json symlink is a
  # broken project, so it keeps the refusal it has always had.
  if [ ! -e package.json ] && [ ! -L package.json ]; then
    _pkg_up="$(package_json_ancestor || true)"
    [ -z "$_pkg_up" ] \
      || fail "build_script_missing ($BUILD_SCRIPT) — ./package.json is at $_pkg_up, run from the project root; nothing was built or pushed"
    [ "$BUILD_SCRIPT_SET" -eq 0 ] \
      || fail "build_script_missing ($BUILD_SCRIPT) — no ./package.json in the current directory, so no script by that name can be run (run from the project root); drop --build-script to push without a build, or pass --no-build; nothing was built or pushed"
    BUILT="skipped_no_package_json"
    return 0
  fi
  command -v node >/dev/null 2>&1 \
    || fail "build_script_missing ($BUILD_SCRIPT) — node not found on PATH, so ./package.json cannot be read; install node or pass --no-build if the repo is already built"
  node -e 'const fs=require("fs");let p;try{p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"))}catch(e){process.exit(1)}const s=p&&p.scripts;process.exit(s&&typeof s[process.argv[2]]==="string"?0:1)' \
    package.json "$BUILD_SCRIPT" 2>/dev/null \
    || fail "build_script_missing ($BUILD_SCRIPT) — no such script under \`scripts\` in ./package.json (run from the project root); pick one it defines or pass --no-build; nothing was built or pushed"
  # Without an install the build dies in Node's resolver and build_failed shows only its stack frames.
  # Any ancestor's node_modules counts, as it does for Node's own lookup.
  node -e 'const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(["dependencies","devDependencies"].some(k=>p[k]&&Object.keys(p[k]).length)?0:1)' \
    package.json 2>/dev/null || return 0
  local d; d="$(pwd -P)"
  while :; do
    [ -d "$d/node_modules" ] && return 0
    [ "$d" = / ] && break
    d="${d%/*}"; [ -n "$d" ] || d=/
  done
  fail "no_node_modules ($(pwd -P)) — ./package.json lists dependencies but no node_modules is installed here or above; run \`npm ci\` in that directory (a git worktree does not share the main checkout's node_modules), then re-run; nothing was built or pushed"
}
BUILD_DIRTIED=""
BUILD_RESTORED=""
BUILD_CSS=""
PUSHED_SHA=""
tracked_changes() { git -c core.quotePath=false status --porcelain --untracked-files=no 2>/dev/null || true; }
asset_css_sums() { [ -d assets ] || return 0; find assets -maxdepth 1 -type f -name '*.css' -exec cksum {} + 2>/dev/null || true; }
# basenames of the content-hashed stylesheets (`index.a1b2c3.min.css`) among the paths on stdin
hashed_css() {
  local p b re='[.-]([A-Za-z0-9_]{6,})\.(min\.)?css$' out=""
  while IFS= read -r p; do
    b="${p##*/}"
    [[ $b =~ $re ]] && [[ ${BASH_REMATCH[1]} == *[0-9]* ]] && out="${out:+$out,}$b"
  done
  printf '%s' "$out"
}
run_build() {
  local log pre css_pre dirty; dirty="$(git status --porcelain -- "${THEME_DIRS[@]}" 2>/dev/null || true)"
  # --no-build pushes whatever an earlier build left, built from any tracked file
  [ "$NO_BUILD" -eq 1 ] && { BUILT="skipped"; dirty+="$(tracked_changes)"; }
  if [ "$BUILT" = "no" ]; then
    log="$(mk_tmpf)"; pre="$(tracked_changes)"; dirty+="$pre"; css_pre="$(asset_css_sums)"
    if npm run "$BUILD_SCRIPT" >"$log" 2>&1; then
      BUILT="yes"; rm -f "$log"
      BUILD_DIRTIED="$(tracked_changes | grep -vxF -f <(printf '%s\n' "$pre") | cut -c4- | paste -sd, - || true)"
      BUILD_CSS="$(asset_css_sums | grep -vxF -f <(printf '%s\n' "$css_pre") | cut -d' ' -f3- | hashed_css || true)"
    else
      printf 'error=build_failed (npm run %s):\n' "$BUILD_SCRIPT"; tail -n 5 "$log"; rm -f "$log"; exit 1
    fi
  fi
  [ -n "$dirty" ] || PUSHED_SHA="$(git rev-parse --verify -q HEAD 2>/dev/null || true)"
}
# Called once the push tree is assembled, so the theme still gets the build's copy: a tracked file the
# build dirtied that .gitignore also matches is the repo's accident, not a change — put HEAD's back.
restore_ignored_dirt() {
  local p top keep=""
  [ -n "$BUILD_DIRTIED" ] || return 0
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || return 0
  while IFS= read -r p; do
    if git -C "$top" check-ignore -q --no-index -- "$p" 2>/dev/null && git -C "$top" checkout -q -- "$p" 2>/dev/null; then
      BUILD_RESTORED="${BUILD_RESTORED:+$BUILD_RESTORED,}$p"
    else
      keep="${keep:+$keep,}$p"
    fi
  done < <(printf '%s\n' "$BUILD_DIRTIED" | tr ',' '\n')
  BUILD_DIRTIED="$keep"
}
print_build_keys() {
  [ -z "$PUSHED_SHA" ] || printf 'pushed=%s\n' "$PUSHED_SHA"
  printf 'built=%s\n' "$BUILT"
  [ -z "$BRAND_ARG" ] || printf 'brand=%s\n' "$BRAND_ARG"
  [ -z "$BUILD_CSS" ] || printf 'css=%s\n' "$BUILD_CSS"
  [ -z "$BUILD_RESTORED" ] || printf 'restored=%s\n' "$BUILD_RESTORED"
  [ -z "$BUILD_DIRTIED" ] || printf 'warn=build_dirtied=%s — the build rewrote these tracked files in the working tree and the theme was pushed with them; restore a build artifact with `git checkout -- <path>` rather than committing it\n' "$BUILD_DIRTIED"
  [ "$BUILT" = "skipped_no_package_json" ] || return 0
  printf 'warn=build_skipped_no_package_json — no ./package.json in this checkout, so nothing was built and the working tree was pushed as it stands; pass --build-script <name> if this repo does need a build\n'
}

reload_theme_list() { THEME_LIST_LOADED=0; THEME_LIST_OK=0; THEME_LIST_SILENT=1; THEME_LIST=""; load_theme_list; }
# 0 = the listing carries $1 and does not mark it `processing` (`theme info` has no such field)
dup_ready() {
  printf '%s' "$THEME_LIST" | jq -e --arg id "$1" \
    'any(.. | objects | select((.id|tostring|sub(".*/";""))==$id); .processing != true)' >/dev/null 2>&1
}
# themes in the loaded listing (distinct ids); 0 when it is unreadable
theme_count() { printf '%s' "$THEME_LIST" | jq '[.. | objects | select(has("id")) | .id] | unique | length' 2>/dev/null || printf '0'; }
# the duplicate CLI names no cap, so a refusal on a store listing 100 or more themes is read as it
dup_cap_check() {
  local n; n="$(num_or_empty "$(theme_count)")"
  [ "${n:-0}" -ge 100 ] || return 0
  rm -f "$ERR"
  fail "theme_limit count=$n source=$2 store=$STORE — store is at its theme cap (20 non-Plus / 100 Plus); \`shopify theme duplicate\` refused the copy: $1; delete an old theme and re-run"
}
num_or_empty() { case "$1" in ''|*[!0-9]*) printf '' ;; *) printf '%s' "$1" ;; esac; }
DUP_TIMEOUT="$(num_or_empty "${FE_CPT_DUPLICATE_TIMEOUT:-}")"; DUP_TIMEOUT="${DUP_TIMEOUT:-300}"
DUP_POLL="$(num_or_empty "${FE_CPT_DUPLICATE_POLL:-}")"; DUP_POLL="${DUP_POLL:-5}"

# create --duplicate-of: copy $DUP_SRC on $STORE server-side, wait until the copy is ready, push the
# branch's code into it with the settings patterns ignored (refresh's push). Prints create's keys.
create_duplicate() {
  local src_id="" ids n out start
  load_theme_list
  { [ "$THEME_LIST_SILENT" -eq 0 ] && [ "$THEME_LIST_OK" -eq 1 ]; } \
    || fail_listing "duplicate_source_not_found source=\"$DUP_SRC\" store=$STORE — \`shopify theme list --json\` gave no readable answer, so the source theme cannot be resolved; nothing was built or duplicated; re-run when the store answers"
  case "$DUP_SRC" in *[!0-9]*) ;; *) theme_found_by_id "$DUP_SRC" && src_id="$DUP_SRC" ;; esac
  if [ -z "$src_id" ]; then
    ids="$(theme_ids_by_name "$DUP_SRC" | grep '^[0-9][0-9]*$' || true)"
    n="$(printf '%s' "$ids" | grep -c '.' || true)"
    [ "$n" -le 1 ] || fail "ambiguous_name — $n themes on $STORE are named \"$DUP_SRC\" (ids: $(printf '%s' "$ids" | tr '\n' ' ')); pass --duplicate-of <id>"
    src_id="$ids"
  fi
  [ -n "$src_id" ] || fail "duplicate_source_not_found source=\"$DUP_SRC\" store=$STORE$SRC_NOTE — no theme with that id or name is listed on the store; nothing was built or duplicated; check \`shopify theme list --store $STORE\`"

  run_build
  TMP_CODE="$(assemble_theme)"; CLEAN_DIRS+=("$TMP_CODE"); restore_ignored_dirt

  ERR="$(mk_tmpf)"
  local dup_args; dup_args=(theme duplicate --store "$STORE" --theme "$src_id" --name "$NAME" --force --json)
  if ! push_retry "$ERR" shopify "${dup_args[@]}" </dev/null; then
    printf 'error=duplicate_failed source=%s store=%s — `shopify theme duplicate` failed; nothing was pushed\n' "$src_id" "$STORE"
    auth_hint "$ERR"
    printf 'log=%s\n' "$ERR"
    stderr_tail "$ERR"
    exit 1
  fi
  # the CLI exits 0 on a refusal and says why only in {"message","errors","requestId"} on stdout;
  # checked before the id, since a refusal may carry ids of its own
  local refusal
  refusal="$(printf '%s' "$PUSH_OUT" | jq -r 'def clean: tostring | gsub("[[:cntrl:]]+"; " ") | gsub("^ +| +$"; "") | .[0:300];
    select(type == "object" and (.message | type) == "string" and (.errors | type) == "array")
    | (.errors | map(clean) | map(select(. != ""))) as $e | ((.requestId // "") | clean) as $r
    | "\"\(.message | clean)\" errors=\(if ($e | length) > 0 then ($e | join("; ") | .[0:300]) else "none" end)\(if $r != "" then " request_id=\($r)" else "" end)"' 2>/dev/null | head -1 || true)"
  if [ -n "$refusal" ]; then
    dup_cap_check "$refusal" "$src_id"
    rm -f "$ERR"
    fail "duplicate_failed source=$src_id store=$STORE — \`shopify theme duplicate\` refused the copy: $refusal; no theme was created, nothing was pushed"
  fi
  THEME_ID="$(json_field "$PUSH_OUT" id | sed 's|.*/||')"
  case "$THEME_ID" in ''|*[!0-9]*)
    dup_cap_check "an answer without a numeric theme id" "$src_id"
    printf 'error=duplicate_failed source=%s store=%s — `shopify theme duplicate --json` answered without a numeric theme id or a refusal, so the copy cannot be followed; a theme named "%s" may exist now — check `shopify theme list --store %s`; nothing was pushed\n' "$src_id" "$STORE" "$NAME" "$STORE"
    print_cli_answer "$PUSH_OUT"
    auth_hint "$ERR"
    printf 'log=%s\n' "$ERR"
    stderr_tail "$ERR"
    exit 1 ;;
  esac
  rm -f "$ERR"
  [ "$((10#$THEME_ID))" != "$((10#$src_id))" ] \
    || fail "duplicate_failed source=$src_id store=$STORE — \`shopify theme duplicate --json\` answered with the source theme's own id, so no copy can be told apart from the source; nothing was pushed"

  start=$SECONDS
  while :; do
    reload_theme_list
    dup_ready "$THEME_ID" && break
    if [ $((SECONDS - start)) -ge "$DUP_TIMEOUT" ]; then
      printf 'error=duplicate_timeout theme=%s source=%s store=%s — the copy was not listed as ready (present, not processing) within %ss; nothing was pushed, the copy was kept; once it is listed ready resume with `refresh --theme %s --store %s%s` (never a second --duplicate-of); FE_CPT_DUPLICATE_TIMEOUT=<seconds> waits longer on the next copy\n' "$THEME_ID" "$src_id" "$STORE" "$DUP_TIMEOUT" "$THEME_ID" "$STORE" "${BRAND_ARG:+ --brand $BRAND_ARG}"
      printf 'created_theme=%s\n' "$THEME_ID"
      printf 'hint=once `shopify theme list --store %s` shows it ready, push the branch with `refresh --theme %s --store %s%s`\n' "$STORE" "$THEME_ID" "$STORE" "${BRAND_ARG:+ --brand $BRAND_ARG}"
      exit 1
    fi
    sleep "$DUP_POLL"
  done

  ERR="$(mk_tmpf)"
  push_retry "$ERR" shopify theme push --store "$STORE" --theme "$THEME_ID" --path "$TMP_CODE" "${IGN[@]}" ${EXTRA_IGN[@]+"${EXTRA_IGN[@]}"} --json \
    || push_fail push_code_failed "" "$THEME_ID"
  out="$PUSH_OUT"
  rm -f "$ERR"

  if [ "$PIN" -eq 1 ]; then
    pin_toml "$THEME_ID" || PIN_FAIL="$PIN_ERR_KEY $PIN_ERR_MSG; the theme was created, the config was NOT changed"
  fi
  printf 'theme_id=%s\n' "$THEME_ID"
  printf 'name=%s\n' "$NAME"
  printf 'store=%s\n' "$STORE"
  print_auth
  printf 'env=%s\n' "$TOML_ENV"
  printf 'preview_url=%s\n' "$(json_field "$out" preview_url)"
  printf 'editor_url=%s\n' "$(json_field "$out" editor_url)"
  printf 'reused=false\n'
  printf 'duplicate_of=%s\n' "$src_id"
  print_build_keys
  [ "$PIN" -eq 0 ] || print_pin_keys
}

case "$MODE" in
  info)
    load_theme_list
    printf 'store=%s\n' "$STORE"
    print_auth
    printf 'env=%s\n' "$TOML_ENV"
    printf 'dev_theme_id=%s\n' "$DEV_THEME_ID"
    printf 'dev_theme_name=%s\n' "$(theme_name_by_id "$DEV_THEME_ID")"
    BRANDS=""; [ -d multi-brand/brands ] && BRANDS="$(known_brands)"
    if [ -d multi-brand/brands ] && [ -z "$BRANDS" ]; then
      printf 'brands=\n'
      printf 'note=no_brands — multi-brand/brands/ holds no directory named [A-Za-z0-9_-]+, so every build is refused; --no-build still runs\n'
    elif [ -n "$BRANDS" ]; then
      printf 'brands=%s\n' "$BRANDS"
      printf 'note=brand_required — this repo builds one brand at a time: create and refresh with a build need --brand <one of brands=>, the brand of the store pushed to (the session-theme: line'"'"'s brand=, else ask the developer); --no-build needs none\n'
    fi
    [ "$FOREIGN" -eq 0 ] || printf 'note=dev_theme_other_store toml_store=%s — the dev theme (the settings source) lives on the toml store, so plain create is refused on %s; refresh an existing theme there (`refresh --theme <id> --store %s%s`), or make a NEW preview with `create --name "<name>" --duplicate-of <a theme on %s> --store %s%s`\n' "$TOML_STORE" "$STORE" "$STORE" "${BRANDS:+ --brand <b>}" "$STORE" "$STORE" "${BRANDS:+ --brand <b>}"
    ;;

  pin)
    TARGET=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --theme) need_val $# "$1"; TARGET="$2"; shift 2 ;;
        --env) need_val $# "$1"; PIN_ENV="$2"; shift 2 ;;
        --store) need_val $# "$1"; shift 2 ;;
        *) fail "unknown arg: $1 (--help prints usage)" ;;
      esac
    done
    sync_pin_env
    [ -n "$TARGET" ] || fail "pin requires --theme <existing theme id>"
    # Numeric ids only, for the same reason refresh insists: assert_not_live vets by id, so a NAME
    # would sail past the guard with role="" — and here it would then be written into the config
    # every later run and `shopify theme dev` resolve against.
    case "$TARGET" in *[!0-9]*|0*)
      fail "invalid_theme_id theme='$TARGET' (pin takes a numeric theme id without leading zeros — the id of an existing unpublished/preview theme; to create one use \`create --name \"<name>\" --reuse --pin-toml\`)" ;;
    esac
    load_theme_list
    # A pin PERSISTS in the config and a wrong one poisons every later run — so unlike
    # create/refresh, where a listing outage only risks one push, standalone `pin` must not
    # fail open: no readable listing, no vetting, no pin. (create/refresh --pin-toml that got
    # past refresh_unverifiable / reuse_unverifiable still pin under an outage — their theme is
    # real by pin time and the caller must not lose its id — but say so with warn=pin_unvetted.)
    [ "$THEME_LIST_OK" -eq 1 ] || \
      fail_listing "theme_unverifiable theme=$TARGET store=$STORE — \`shopify theme list --json\` gave no readable answer, so the id cannot be vetted, and a pin persists in the config; re-run when the store answers — nothing was changed"
    assert_not_live "$TARGET"
    # Pinning an id that is not on the store poisons every later run (the settings pull, `info`
    # and `shopify theme dev` all resolve it) with an error naming the config, not the typo. Only
    # a listing we could actually READ can make that claim — and by here it always was.
    if [ "$THEME_LIST_OK" -eq 1 ] && ! theme_found_by_id "$TARGET"; then
      fail "theme_not_found theme=$TARGET store=$STORE$SRC_NOTE — no theme with that id is listed on the store; check the id (a preview URL's \`?preview_theme_id=…\`) or create one with \`create --name \"<name>\"\` — or the id lives on another store: a pin can only go into the toml block whose store it is (\`--env <that block>\`, or \`--store <handle>\` when a block names that store)"
    fi
    pin_toml "$TARGET" || fail "$PIN_ERR_KEY $PIN_ERR_MSG; nothing was changed"
    printf 'theme_id=%s\n' "$TARGET"
    printf 'store=%s\n' "$STORE"
    print_auth
    printf 'env=%s\n' "$TOML_ENV"
    print_pin_keys
    ;;

  create)
    NAME=""; REUSE=0; DUP_SRC=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --name) need_val $# "$1"; NAME="$2"; shift 2 ;;
        --duplicate-of) need_val $# "$1"; [ -n "$2" ] || fail "missing value for --duplicate-of"; DUP_SRC="$2"; shift 2 ;;
        --brand) need_val $# "$1"; BRAND_ARG="$2"; shift 2 ;;
        --reuse) REUSE=1; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --build-script) need_val $# "$1"; BUILD_SCRIPT="$2"; BUILD_SCRIPT_SET=1; shift 2 ;;
        --ignore-extra) need_val $# "$1"; EXTRA_IGN+=(--ignore "$2"); shift 2 ;;
        --pin-toml) PIN=1; shift ;;
        --env) need_val $# "$1"; PIN_ENV="$2"; shift 2 ;;
        --allow-unverified) ALLOW_UNVERIFIED=1; shift ;;
        --allow-dev-theme) ALLOW_DEV_THEME=1; shift ;;
        --store) need_val $# "$1"; shift 2 ;;
        *) fail "unknown arg: $1 (--help prints usage)" ;;
      esac
    done
    [ -n "$NAME" ] || fail "create requires --name \"<new theme name>\""
    # --env only ever feeds pin_toml — accepted without --pin-toml it would be a silent no-op
    # the caller reads as "the block I named was pinned"
    [ "$PIN" -eq 1 ] || [ -z "$PIN_ENV" ] || fail "--env requires --pin-toml"
    sync_pin_env
    [ "$DUP_SRC" = "$CPT_DUP_ARG" ] || fail "arg_scan_mismatch — the pre-scan and the create argument loop disagree about --duplicate-of; nothing was changed"
    require_theme_checkout
    vet_build_script
    if [ -n "$DUP_SRC" ]; then
      [ "$REUSE" -eq 0 ] || fail "duplicate_reuse_conflict — --duplicate-of always makes a new theme, so --reuse does not apply: drop --reuse (refresh --theme <id> re-pushes an existing copy); nothing was built or pushed"
      create_duplicate
      exit 0
    fi

    # Resolve (and vet) the --reuse target BEFORE the build: a refusal after a several-minute npm
    # build is a refusal the developer waited for, and the live-theme guard must land before the push.
    EXISTING=""; REUSED=false
    if [ "$REUSE" -eq 1 ]; then
      load_theme_list
      # "no match" out of a listing we cannot read is not "the theme does not exist" — creating here
      # would add a SECOND theme with this name, which the ambiguity check then blocks on every later
      # run until a human deletes one in the admin. A listing that never answered is the same hazard.
      [ "$THEME_LIST_SILENT" -eq 0 ] || [ "$ALLOW_UNVERIFIED" -eq 1 ] || fail_listing "reuse_unverifiable name=\"$NAME\" — \`shopify theme list --json\` gave no answer, so the name cannot be resolved; re-running would create a duplicate theme of that name; re-run when the store answers, or pass --allow-unverified to create without the lookup"
      ! theme_list_unreadable || fail "cli_list_unreadable — \`shopify theme list --json\` returned output that is not JSON, so \"$NAME\" cannot be resolved; re-running would create a duplicate theme of that name"
      MATCHES_RAW="$(theme_ids_by_name "$NAME" || true)"
      # keep only digit ids, so a `null` from an odd list shape can never become a push target
      MATCHES="$(printf '%s' "$MATCHES_RAW" | grep '^[0-9][0-9]*$' || true)"
      NRAW="$(printf '%s' "$MATCHES_RAW" | grep -c '.' || true)"
      NMATCH="$(printf '%s' "$MATCHES" | grep -c '^[0-9]' || true)"
      [ "$NRAW" -eq "$NMATCH" ] || fail "unusable_theme_id — a theme named \"$NAME\" is listed with a non-numeric id ($(printf '%s' "$MATCHES_RAW" | tr '\n' ' ')); pass --theme <id> to \`refresh\` it instead of creating a duplicate"
      [ "$NMATCH" -le 1 ] || fail "ambiguous_name — $NMATCH themes on $STORE are named \"$NAME\" (ids: $(printf '%s' "$MATCHES" | tr '\n' ' ')); pass --theme <id> to \`refresh\` the one you mean"
      EXISTING="$(printf '%s' "$MATCHES" | head -1)"
      if [ -n "$EXISTING" ]; then assert_not_live "$EXISTING"; assert_not_dev_theme "$EXISTING" "$NAME"; fi
    fi

    assert_dev_theme_listed
    start_settings_pull
    run_build
    TMP_CODE="$(assemble_theme)"; CLEAN_DIRS+=("$TMP_CODE"); restore_ignored_dirt

    # 1) push the built local code (settings ignored) to a new/existing theme.
    ERR="$(mk_tmpf)"
    # ${EXTRA_IGN[@]+"${EXTRA_IGN[@]}"} expands to nothing when empty (bash-3.2 set -u safe).
    if [ -n "$EXISTING" ]; then
      push_retry "$ERR" shopify theme push --store "$STORE" --theme "$EXISTING" --path "$TMP_CODE" "${IGN[@]}" ${EXTRA_IGN[@]+"${EXTRA_IGN[@]}"} --json \
        || push_fail push_code_failed_reuse
      OUT="$PUSH_OUT"
      REUSED=true
    else
      # Snapshot the ids already wearing this name BEFORE the push: `--unpublished` creates the
      # theme server-side before uploading, so a failed upload needs to know which id APPEARED to
      # reap it — and must never touch a same-named theme that pre-existed. The cached listing is
      # older than the build, so it is dropped first: a same-named theme a CONCURRENT run created
      # while this one was building would otherwise read as this run's orphan and be deleted.
      THEME_LIST_LOADED=0; THEME_LIST_OK=0; THEME_LIST_SILENT=1; THEME_LIST=""
      load_theme_list
      PRE_NAME_IDS="$(theme_ids_by_name "$NAME" | grep '^[0-9][0-9]*$' | tr '\n' ' ' || true)"
      if ! push_retry "$ERR" shopify theme push --store "$STORE" --unpublished --theme "$NAME" --path "$TMP_CODE" "${IGN[@]}" ${EXTRA_IGN[@]+"${EXTRA_IGN[@]}"} --json; then
        # The CLI boxes its cap message ("│  A shop may only have 100 themes  │") — match the sentence, not the box.
        CAP_RE='theme limit|maximum number of themes|too many themes|may only have [0-9]+ themes'
        CAP_REUSE=""; [ "$REUSE" -eq 1 ] || CAP_REUSE=", or re-run with --reuse"
        { grep -qiE "$CAP_RE" "$ERR" || grep -qiE "$CAP_RE" <<<"$PUSH_OUT"; } \
          && { rm -f "$ERR"; fail "theme_limit — store is at its theme cap (20 non-Plus / 100 Plus); delete an old theme and re-run$CAP_REUSE"; }
        # The CLI can fail on the cap with no wording at all; the pre-push listing is the evidence.
        CAP_N="$(num_or_empty "$(theme_count)")"
        if [ "$THEME_LIST_OK" -eq 1 ] && [ "${CAP_N:-0}" -ge 100 ] \
           && [ -z "$(first_line "$ERR")" ] && [ -z "${PUSH_OUT//[[:space:]]/}" ]; then
          push_fail "theme_limit count=$CAP_N store=$STORE — the push failed with no cause from the CLI while the store lists $CAP_N themes, its theme cap (20 non-Plus / 100 Plus); delete an old theme and re-run$CAP_REUSE" "$NAME"
        fi
        push_fail push_code_failed "$NAME"
      fi
      OUT="$PUSH_OUT"
    fi
    rm -f "$ERR"

    THEME_ID="$(json_field "$OUT" id)"
    PREVIEW="$(json_field "$OUT" preview_url)"
    EDITOR="$(json_field "$OUT" editor_url)"
    [ -n "$THEME_ID" ] || fail "code push succeeded but could not parse theme id from --json"

    # 2) overlay the dev theme's customizer settings onto the new theme.
    #    On drift this exits error=settings_drift (and removes the just-created theme).
    overlay_settings "$THEME_ID" "$REUSED"

    # 3) pin, non-fatally: the theme is real by now, and a config hiccup that took the run
    #    non-zero would cost the caller the id it needs to reuse (or delete) it.
    #    The id is re-vetted first — it came out of `--json`, and a gid
    #    (`gid://shopify/OnlineStoreTheme/…`, a shape this CLI really does emit) written into the
    #    config would make every later run of this script die on `invalid_dev_theme_id` inside a
    #    gitignored file only a hand edit can repair. `refresh --pin-toml` pins its own vetted
    #    $TARGET for the same reason.
    if [ "$PIN" -eq 1 ]; then
      case "$THEME_ID" in
        *[!0-9]*) PIN_FAIL="the push reported a non-numeric theme id ('$THEME_ID'), which \`shopify theme dev\` cannot resolve; the theme was created, the config was NOT changed" ;;
        *) pin_toml "$THEME_ID" || PIN_FAIL="$PIN_ERR_KEY $PIN_ERR_MSG; the theme was created, the config was NOT changed" ;;
      esac
    fi

    printf 'theme_id=%s\n' "$THEME_ID"
    printf 'name=%s\n' "$NAME"
    printf 'store=%s\n' "$STORE"
    print_auth
    printf 'env=%s\n' "$TOML_ENV"
    printf 'preview_url=%s\n' "$PREVIEW"
    printf 'editor_url=%s\n' "$EDITOR"
    printf 'reused=%s\n' "$REUSED"
    print_build_keys
    print_overlay_keys
    [ "$PIN" -eq 0 ] || print_pin_keys
    ;;

  refresh)
    TARGET=""; POS_ID=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --theme) need_val $# "$1"; TARGET="$2"; shift 2 ;;
        # one bare numeric id is `--theme <id>` (refresh only — the skill routes a bare id here)
        [0-9]*) case "$1" in *[!0-9]*) fail "unknown arg: $1 (--help prints usage)" ;; esac
                [ -z "$POS_ID" ] || fail "unknown arg: $1 (refresh takes one theme id; --help prints usage)"
                POS_ID="$1"; shift ;;
        --brand) need_val $# "$1"; BRAND_ARG="$2"; shift 2 ;;
        --no-build) NO_BUILD=1; shift ;;
        --build-script) need_val $# "$1"; BUILD_SCRIPT="$2"; BUILD_SCRIPT_SET=1; shift 2 ;;
        --ignore-extra) need_val $# "$1"; EXTRA_IGN+=(--ignore "$2"); shift 2 ;;
        --pin-toml) PIN=1; shift ;;
        --env) need_val $# "$1"; PIN_ENV="$2"; shift 2 ;;
        --allow-unverified) ALLOW_UNVERIFIED=1; shift ;;
        --allow-dev-theme) ALLOW_DEV_THEME=1; shift ;;
        --store) need_val $# "$1"; shift 2 ;;
        *) fail "unknown arg: $1 (--help prints usage)" ;;
      esac
    done
    if [ -n "$POS_ID" ]; then
      [ -z "$TARGET" ] || [ "$TARGET" = "$POS_ID" ] \
        || fail "theme_id_conflict positional=$POS_ID theme=$TARGET — refresh got two different theme ids; pass one (\`refresh <id>\` or \`refresh --theme <id>\`)"
      TARGET="$POS_ID"
    fi
    [ -n "$TARGET" ] || fail "refresh requires --theme <existing theme id>"
    [ "$TARGET" = "$CPT_THEME_ARG" ] || fail "arg_scan_mismatch — the pre-scan and the refresh argument loop disagree about the theme id; nothing was changed"
    # same guard as create: --env without --pin-toml would be a silent no-op
    [ "$PIN" -eq 1 ] || [ -z "$PIN_ENV" ] || fail "--env requires --pin-toml"
    sync_pin_env
    require_theme_checkout
    vet_build_script
    # Numeric ids only: the CLI resolves a NAME here too, but assert_not_live vets by id — a name
    # target would sail past the guard with role="" and let the CLI resolve it to any theme,
    # the published one included. Names go through create --reuse, which resolves and vets them.
    # `0*` too: every id-keyed guard below compares strings, so `0111` would clear nothing yet push
    case "$TARGET" in *[!0-9]*|0*)
      fail "invalid_theme_id theme='$TARGET' (refresh takes a numeric theme id without leading zeros — for a theme NAME use \`create --name \"<name>\" --reuse\`, which resolves and vets it)" ;;
    esac
    load_theme_list
    if [ "$THEME_LIST_SILENT" -eq 1 ] && [ "$ALLOW_UNVERIFIED" -eq 0 ] && ! session_theme_recorded "$TARGET"; then
      printf 'error=refresh_unverifiable theme=%s store=%s — `shopify theme list --json` gave no answer, so the live-theme guard cannot clear this id and no workspace under .claude/tasks records it as session-theme; nothing was pushed\n' "$TARGET" "$STORE"
      auth_hint "$LIST_ERR"
      printf 'hint=re-run when the store answers, or pass --allow-unverified to push to %s without the store check (developer decision, never unattended)\n' "$TARGET"
      exit 1
    fi
    assert_not_live "$TARGET"
    assert_not_dev_theme "$TARGET" "$(theme_name_by_id "$TARGET")"
    # A deleted (or mistyped) id used to reach `theme push` — after the whole build — and come back
    # as the CLI's boxed "No themes on the store … match the ID" under error=refresh_push_failed,
    # which reads like a push that might have landed. Same claim the pin branch already makes, and
    # only a listing that ANSWERED and named themes may make it: an outage (silent, empty or
    # unparseable) leaves absence meaningless, and the refresh_unverifiable gate above owns that
    # case — with it the recorded session theme and --allow-unverified, neither of which is an
    # answer to "the theme is gone", so neither lifts this refusal. This is refresh's ONLY
    # unliftable refusal, so it also waits for a listing whose ids it can read: absence proves
    # deletion only in a dialect the matcher speaks. It assumes `shopify theme list --json`
    # enumerates the whole store in one answer (it takes no page argument and the store cap is
    # small) — were it ever paginated, a theme listed on a later page would read as deleted here.
    if [ "$THEME_LIST_SILENT" -eq 0 ] && [ "$THEME_LIST_OK" -eq 1 ] \
       && theme_list_speaks_numeric_ids && ! theme_found_by_id "$TARGET"; then
      fail "theme_not_found theme=$TARGET store=$STORE$SRC_NOTE — no theme with that id is listed on the store (a deleted preview theme looks like this); nothing was built or pushed; check the id (a preview URL's \`?preview_theme_id=…\`) or make a fresh one with \`create --name \"<name>\" --reuse\` (add --pin-toml only if the id you lost was the one pinned in shopify.theme.toml) — or the id lives on another store: pass --store <handle> (a \`*.myshopify.com\` preview URL's host or the editor URL's \`/store/<handle>/\` names it)"
    fi

    run_build
    TMP_CODE="$(assemble_theme)"; CLEAN_DIRS+=("$TMP_CODE"); restore_ignored_dirt

    ERR="$(mk_tmpf)"
    if ! push_retry "$ERR" shopify theme push --store "$STORE" --theme "$TARGET" --path "$TMP_CODE" "${IGN[@]}" ${EXTRA_IGN[@]+"${EXTRA_IGN[@]}"} --json; then
      push_fail refresh_push_failed
    fi
    OUT="$PUSH_OUT"
    rm -f "$ERR"

    # $TARGET, not the pushed-back id: it is the vetted numeric id this run targeted, and a
    # --json shape the parser missed must never silently pin an empty value.
    if [ "$PIN" -eq 1 ]; then
      pin_toml "$TARGET" || PIN_FAIL="$PIN_ERR_KEY $PIN_ERR_MSG; the refresh landed, the config was NOT changed"
    fi

    printf 'theme_id=%s\n' "$(json_field "$OUT" id)"
    printf 'store=%s\n' "$STORE"
    print_auth
    printf 'env=%s\n' "$TOML_ENV"
    printf 'preview_url=%s\n' "$(json_field "$OUT" preview_url)"
    printf 'editor_url=%s\n' "$(json_field "$OUT" editor_url)"
    print_build_keys
    [ "$PIN" -eq 0 ] || print_pin_keys
    ;;

  *)
    # One line, not the whole synopsis: the call shape lives in ONE place now, and `--help` is
    # cheaper to name than to repeat.
    fail "unknown_command cmd='$MODE' (use info|create|refresh|pin; --help prints usage)"
    ;;
esac
