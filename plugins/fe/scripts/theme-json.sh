#!/usr/bin/env bash
# theme-json.sh — read/write a theme's customizer state (the JSON content layer).
#
# What the customizer edits is not code — it's theme JSON: templates/*.json (which sections a
# page has, their order, blocks, per-section settings), sections/*.json (header/footer groups)
# and config/settings_data.json (global theme settings). Foundation repos exclude those paths
# from ALL Shopify CLI sync (.shopifyignore): they are store-owned runtime state, and
# `theme dev`'s watcher will neither upload nor hot-reload them. This script edits that state
# DIRECTLY ON A THEME, so nothing routes through the project working tree and no secret is
# ever exposed.
#
# THREE ENGINES (--engine auto|store|token|themecli):
#   gql      — Admin GraphQL via shopify-admin-gql.sh (which itself picks `shopify store
#              execute` or SHOPIFY_ADMIN_TOKEN). Needs read_themes (+ write_themes for `set`).
#              `--engine store` / `--engine token` force that sub-engine, no CLI fallback.
#   themecli — `shopify theme pull/push --only <file> --nodelete` from a private temp dir,
#              authenticated by the Theme Access token (SHOPIFY_CLI_THEME_TOKEN env, else
#              password= / first shp*_… in shopify.theme.toml — read internally, NEVER printed).
#              A --store/$SHOPIFY_STORE the toml block does not name never gets that block's
#              token: without the env var the CLI's logged-in session authenticates
#              (`auth=cli-session` on stderr, token_source=session) — as it does for any store
#              with no token at all (no toml found, or a block without password=).
#              This is the token every Foundation project already has for `theme dev`, so the
#              flow works even with no Admin API access at all.
#   auto (default) — gql first; if its credentials are missing (runner exit 3) or lack the
#              theme scopes (ACCESS_DENIED), falls back to themecli whenever that engine can run
#              (a `shopify` CLI, a store, and a Theme Access token or the CLI session), with a
#              note on stderr. When it cannot, gql's refusal is followed by
#              `hint=themecli_unavailable (<why>)`, so both engines' reasons are on stderr
#              (plus `error=shopify_cli_not_found` when the why is a missing CLI).
#
# WHICH TOML FILE: $TOML_PATH, else shopify.theme.toml in the cwd or in the nearest ancestor up to
# the checkout root (_shopify-common.sh default_toml_path).
#
# WHICH TOML BLOCK: the store (when neither --store nor $SHOPIFY_STORE is given) and the Theme
# Access token both come out of ONE `[environments.*]` block — $SHOPIFY_FLAG_ENVIRONMENT (the
# selector `shopify theme dev -e` reads; this script's own --env names the dotenv file, not a
# block), else `dev`, else `development`, else the top-level keys. Neither key leaves its block in a
# file whose blocks name different stores: a Theme Access token is minted PER STORE, so one lifted
# out of another block cannot authenticate this run — it can only authenticate the wrong store.
# Such a file is `error=ambiguous_env` (exit 2) before any request, unless --store/$SHOPIFY_STORE
# already names a store one block carries, which settles the question and picks that block. The
# same holds when the resolved block names ANOTHER store: a block naming the fixed store supplies
# the token, and only with none does the CLI's logged-in session authenticate (auth=cli-session).
#
# SAFETY: `set` hard-refuses the live theme (role MAIN / live) on every engine — that is
# merchant-owned content; a human changes it in the customizer. The role check runs
# immediately before each write but check→write is not atomic: a human publishing the
# target theme in that seconds-wide window slips past — a documented residual risk.
# Write only to development/
# unpublished themes, and follow the snapshot protocol (files in a temp dir, never the repo):
#   1. get  --out snapshot.json          # pristine copy (raw — restores byte-exact)
#   2. edit a working copy               # get --strip-comments first; then jq
#   3. set  --from working.json          # read-back verified (below); then check the storefront
#   4. set  --from snapshot.json         # restore
#
# VERIFY (mechanical, both engines): Shopify validates theme JSON server-side and, for some
# payloads, KEEPS THE PREVIOUS CONTENT while the write reports success — `shopify theme push`
# exits 0, `themeFilesUpsert` returns no userErrors, and the theme still serves the old file.
# Every `set` therefore pulls the file back and compares it against the payload: for *.json
# normalized (banner comments stripped, `jq -S` key order) so Shopify's re-stamped /*…*/ header
# is not a diff, raw bytes (modulo trailing newlines) for anything else. The normalized form also
# gives every section and block, nested blocks included, without `settings` (templates/*.json,
# sections/*.json, and settings_data.json `.current.sections` and `.presets.*.sections`) the
# `"settings": {}` Shopify stores for it. A mismatch is retried TWICE: after
# FE_THEME_JSON_VERIFY_WAIT seconds (default 2), then after 2.5× that (5) — the CDN behind a read
# straight after a write can serve the old copy for several seconds. Landed →
# `verified=true` on the result line; the read-back does NOT carry the payload →
# `error=not_applied` + hint + exit 6; the read-back itself unable to produce the file (including
# a throttled/5xx/garbled gql read — the mutation already ran, so it is never retried on the
# other engine) → `error=verify_read_failed` + hint + the same exit 6 (state unconfirmed, not
# known-stale). NOTE the one degradation: normalizing a *.json body needs perl, and on a host
# without it (or with a perl that will not run) the compare is raw bytes, which cannot tell a
# re-stamped banner from a dropped write — so there a MISMATCH is `verified=unverified` + exit 0,
# not `not_applied`, noted on stderr as `note=verify_raw_compare` (fail-open, the same direction
# the `set` json guard degrades in; a raw MATCH is still proof, `verified=true`). A read-back
# that does NOT strip+parse as JSON on a host that can normalize is a different story and not a
# degradation: the payload is gated as valid JSON before the upload, so a theme serving a
# non-JSON body is not serving the payload — `note=verify_body_not_json` and the ordinary
# not_applied verdict. On themecli the
# push's own output is gated FIRST, so a failed upload is never reported as not_applied: a Shopify
# validation rejection the CLI prints (block nesting depth, an invalid schema or JSON — on stderr or
# in a 4.x {"error":…} envelope, whatever the exit status) is `error=upload_rejected theme=<id>
# file=<path> reason=<the CLI's line>` + exit 5; a non-empty `.errors` is `error=cli_push_reported_errors` + exit 5 before any read-back, while
# `.warnings` only print `note=cli_push_warnings` and let the read-back decide.
# A not_applied verdict also prints `note=verify_diff only_in_payload=… only_in_theme=… changed=…
# diff_lines=N` on stderr and, with a propagation-lag reminder appended, as the last stdout line (a
# caller reading only `| tail -1` still sees what differed) — leaf key paths of the normalized pair
# (8 per list), never a value
# (the count alone when the read-back is not JSON). When the payload's own extra keys are the only
# difference, the hint names them as dropped and the rest as live — unless they ARE the intended
# change, which reads identically on a fully refused write; still not_applied, exit 6.
# FE_THEME_JSON_VERIFY=0 skips the read-back and prints `verified=skipped`.
#
# What verify does NOT establish: no pre-image is read before the write, so a mismatch proves
# only "the theme does not serve the payload" — never "the theme still holds exactly what it
# held before". Treat exit 6 as "state diverged, go look", and restore from the snapshot if the
# `get` shows it changed.
#
# Usage:
#   theme-json.sh themes [--role main|development|unpublished|live|demo]
#   theme-json.sh get  --theme <id|gid> --file <path/in/theme.json> [--out <file>] [--strip-comments]
#   theme-json.sh set  --theme <id|gid> --file <path/in/theme.json> --from <file>
#   theme-json.sh locate <id|gid> [--stores <a,b,c>]
#   theme-json.sh where-used <section-type> [--theme <id|gid>] [--stores <a,b,c>]
# Common: [--store <name|domain>] [--engine auto|store|token|themecli] [--env <path>]
#          [--api-version <v>]   (store domain defaults from shopify.theme.toml)
#
# `--help` / `-h` — bare or anywhere in a command's args — prints that Usage block to stdout and
# exits 0, ahead of the lib/runner/jq checks so a usage question cannot die on a broken install.
# Matched positionally, so a flag VALUE of `-h` reads as a usage question too.
#
# --file is a path INSIDE the theme, vetted before any engine runs: it must start with a theme
# top-level dir (assets|blocks|config|layout|locales|sections|snippets|templates) and carry no
# absolute, `~`, `.`/`..` or empty segment (`error=bad_file`, exit 2). `set` narrows that to the
# JSON content layer this script exists to write — config/*.json, templates/**/*.json,
# sections/*.json, locales/*.json (`error=file_not_writable`, exit 2) — and refuses a `--from`
# that names a credential file (`error=from_file_refused`): an upload publishes those bytes, and
# an asset is served from the theme's public CDN.
#
# --strip-comments removes /*…*/ blocks that sit OUTSIDE JSON strings (Shopify's auto-generated
# banner) so the result is plain JSON a jq edit can consume; a `/*` inside a value (custom_css) is
# content and survives. Lossless — Shopify re-stamps the banner on every write. Snapshot WITHOUT it
# (raw bytes restore byte-exact); strip only the working base you'll edit.
#
# `locate` answers "which store holds theme X": it runs `themes` once per candidate store — --stores
# (comma-separated handles or domains), else --store alone, else every store base's QA registry knows
# (`qa-stores.cjs list --json`, found beside fe's install) plus every store the toml names (the
# resolved block's, then each `[environments.*]` block's) — and prints
# `store=<domain> theme=<id> name=<name> role=<ROLE>` for the first store listing it (exit 0), or
# `error=theme_not_found stores=<n> searched=<handle,…|->[ unreachable=<k>] (<scope>)` (exit 5), where <scope>
# says which source the candidates came from (--stores, --store, or registry + $SHOPIFY_STORE + toml)
# and how to name more stores — no other store is guessed. Under auto, a store whose Admin API answers 401/403
# (an Admin token belongs to one store) is listed once more on the theme CLI. A store whose listing fails is skipped with
# `note=locate_skipped store=<domain>` and the failure's last line on stderr, counted in
# `unreachable=<k>` on the not-found line.
#
# `where-used <section-type>` (read-only) answers "which templates and section groups hold a section
# of that type" from the STORE (repo copies of templates/*.json are stale): on --theme, else the
# store's live theme (role MAIN), it scans templates/**/*.json and sections/*.json and prints one
# `store=<domain> theme=<id> file=<path> section=<instance id>` per hit, then
# `count=<n> store=<domain> theme=<id> files=<scanned> engine=<gql|themecli>[ unread=<n>]` (exit 0, also at 0
# hits). A file that does not parse after stripping /*…*/ is `note=where_used_unparsed file=<path>`
# on stderr; a gql file whose body comes back as a URL or Base64 instead of text is
# `note=where_used_body_not_text file=<path>` and counted in ` unread=<n>` on the count line (only
# when n > 0 — the count then covers the text files alone). One store: --store / $SHOPIFY_STORE /
# the toml's, as every other command. --stores a,b runs it once per store (401/403 under auto
# retried on the theme CLI, as locate does); a store that does not hold --theme is
# `note=where_used_skipped store=<domain> reason=theme_not_found theme=<id>`, any other failed store
# `note=where_used_skipped store=<domain> rc=<rc> (<last error line>)`, and the last line is
# `count=<n> stores=<k> searched=<a,b>[ unreachable=<j>][ no_theme=<t>][ unread=<u>]`. gql reads
# theme.files with filenames templates/*.json (which matches subfolders such as
# templates/customers/*.json too) + sections/*.json, paged; themecli pulls the same with --only
# globs into a temp dir.
#
# Output: `themes` prints one {"id","name","role"} JSON per line (gid + UPPERCASE role on every
# engine); `get` prints the raw file body (--out preserves exact bytes) — an inline body over
# 8 KB to any non-TTY (pipes and `>` redirects alike) is suppressed as a self-describing
# `note=large_file … NOT the file content` line (a settings_data.json is 30–150 KB of context
# burn; a human terminal still prints in full; a redirect-snapshot of the note fails `set`'s
# json validation before any upload — real snapshots use --out); `set` prints a
# one-line result incl. the engine used and `verified` ("true" = read back and compared,
# "skipped" = FE_THEME_JSON_VERIFY=0, "unverified" = read back but this host could not normalize
# the JSON to compare it — see VERIFY above), or an `error=not_applied …` /
# `error=verify_read_failed …` line on stdout with the fix hint on stderr.
# GraphQL errors print the {"errors":…} head on stdout (partial data stripped) with exit 5 and
# the FULL envelope at a `log=<path>` mktemp (plus a scope hint when it looks like a missing
# read_themes/write_themes grant).
# Exit: 0 ok · 2 usage · 4 live-theme write refused · 5 GraphQL/user/CLI errors (on themecli also
# `cli_list_failed` — the listing failed, was empty or was unparseable — and `live_role_unreadable`
# — the theme is listed but carries no role, so the live guard cannot clear it; every themecli
# failure line — `cli_list_failed`, `cli_pull_failed`, `cli_push_failed` — carries
# `store=<domain> token_source=<env|toml|session>`, and one whose CLI output (stderr, or the 4.x
# `--json` error envelope on stdout) reads as an auth rejection adds one `hint=` line naming the
# per-store nature of the Theme Access token — or, on the session, `shopify auth login` — ahead of
# the CLI's own tail; every themecli `shopify` call runs with stdin closed, SHOPIFY_FLAG_NO_INPUT=1
# and at most FE_THEME_JSON_CLI_WAIT seconds (default 300): a device-code login in its output (an
# expired or missing CLI session) is stopped on sight and is `error=auth_expired store=<domain>
# token_source=<env|toml|session>` + the login hint ahead of every other verdict, and a call that
# outlives the wait is `error=cli_timeout store=<domain> token_source=<…> seconds=<n>`; a call that
# meets "invalid response from authentication service (HTTP 504)" is retried once after a
# `note=auth_service_504` line, and a second 504 is `error=auth_service_unavailable store=<domain>
# token_source=<…>` + a hint (transient — not auth_expired); in the
# post-push read-back each of these is a `note=` line and the outcome is exit 6) · 3 no
# engine credentials at all (hints name every remedy) · 6 the write reported success but the theme does not serve the
# payload (read-back mismatch, or the read-back itself failed — state unconfirmed).
set -euo pipefail

# The `# Usage:` block above, verbatim — the suite pins it to the header and to the copy in
# references/theme-customizer-state.md: the header is the human-readable contract, this is what
# `--help` prints.
USAGE='Usage:
  theme-json.sh themes [--role main|development|unpublished|live|demo]
  theme-json.sh get  --theme <id|gid> --file <path/in/theme.json> [--out <file>] [--strip-comments]
  theme-json.sh set  --theme <id|gid> --file <path/in/theme.json> --from <file>
  theme-json.sh locate <id|gid> [--stores <a,b,c>]
  theme-json.sh where-used <section-type> [--theme <id|gid>] [--stores <a,b,c>]
Common: [--store <name|domain>] [--engine auto|store|token|themecli] [--env <path>]
         [--api-version <v>]   (store domain defaults from shopify.theme.toml)'

# Answered before the install checks below: "how do I call this" must not depend on a runner, jq or
# the shared lib being in place — the checks still gate every real command.
for _a in ${1+"$@"}; do
  case "$_a" in
    --help|-h) printf '%s\n' "$USAGE" "Full contract: the header of $0"; exit 0 ;;
  esac
done
unset _a

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
[ -f "$SCRIPT_DIR/_shopify-common.sh" ] || { echo "error=common_lib_not_found path=$SCRIPT_DIR/_shopify-common.sh" >&2; exit 2; }
. "$SCRIPT_DIR/_shopify-common.sh"
RUNNER="$SCRIPT_DIR/shopify-admin-gql.sh"
[ -x "$RUNNER" ] || { echo "error=runner_not_found path=$RUNNER" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "error=jq_not_found" >&2; exit 2; }

CMD="${1:-}"; [ $# -gt 0 ] && shift
case "$CMD" in themes|get|set|locate|where-used) ;; *) echo "error=unknown_command cmd='$CMD' (use themes|get|set|locate|where-used; --help prints usage)" >&2; exit 2 ;; esac

THEME=""; FILE=""; OUT=""; FROM=""; ROLE_FILTER=""; STRIP=0; STORES=""; WU_TYPE=""
if [ "$CMD" = locate ] && [ $# -gt 0 ]; then case "$1" in -*) ;; *) THEME="$1"; shift ;; esac; fi
if [ "$CMD" = where-used ] && [ $# -gt 0 ]; then case "$1" in -*) ;; *) WU_TYPE="$1"; shift ;; esac; fi
ENGINE="auto"; STORE_ARG=""; ENV_ARG=""; APIV_ARG=""
TOML="${TOML_PATH:-$(default_toml_path)}"
export TOML_PATH="$TOML"   # the gql runner reads this same file, and walks (and notes) nothing twice
# This script's own --env is a DOTENV PATH (the Admin token file), so it cannot also name a toml
# block: the selector here is $SHOPIFY_FLAG_ENVIRONMENT, the one `shopify theme dev -e` reads.
TJ_ENV_FIX="pass --store, export SHOPIFY_FLAG_ENVIRONMENT=<name> (this script's --env names the dotenv file, not a toml block), or point TOML_PATH at a single-environment file"

need_val() { [ "$1" -ge 2 ] || { echo "error=missing_value flag=$2" >&2; exit 2; }; }

while [ $# -gt 0 ]; do
  case "$1" in
    --theme) need_val $# "$1"; THEME="$2"; shift 2 ;;
    --file)  need_val $# "$1"; FILE="$2"; shift 2 ;;
    --out)   need_val $# "$1"; OUT="$2"; shift 2 ;;
    --from)  need_val $# "$1"; FROM="$2"; shift 2 ;;
    --role)  need_val $# "$1"; ROLE_FILTER="$2"; shift 2 ;;
    --strip-comments) STRIP=1; shift ;;
    --engine) need_val $# "$1"; ENGINE="$2"; shift 2 ;;
    --store)  need_val $# "$1"; STORE_ARG="$2"; shift 2 ;;
    --env)    need_val $# "$1"; ENV_ARG="$2"; shift 2 ;;
    --api-version) need_val $# "$1"; APIV_ARG="$2"; shift 2 ;;
    --stores) need_val $# "$1"; STORES="$2"; shift 2 ;;
    # no positional is accepted either — naming the real flags is what turns a guessed `--key`
    # (or a bare path where --file belongs) into a one-step correction
    *) echo "error=unknown_arg arg=$1 (flags: --theme --file --out --from --role --strip-comments --store --engine --env --api-version --stores; --help prints usage)" >&2; exit 2 ;;
  esac
done
case "$ENGINE" in auto|store|token|themecli) ;; *) echo "error=invalid_engine engine=$ENGINE (use auto|store|token|themecli)" >&2; exit 2 ;; esac
# validate --role at parse time — a typo (`--role dev`) must not read as "no themes", exit 0
case "$ROLE_FILTER" in ''|main|development|unpublished|live|demo|MAIN|DEVELOPMENT|UNPUBLISHED|LIVE|DEMO) ;;
  *) echo "error=invalid_role role=$ROLE_FILTER (use main|development|unpublished|live|demo)" >&2; exit 2 ;;
esac

RUNNER_ARGS=()
[ -n "$STORE_ARG" ] && RUNNER_ARGS+=(--store "$STORE_ARG")
[ -n "$ENV_ARG" ]   && RUNNER_ARGS+=(--env "$ENV_ARG")
[ -n "$APIV_ARG" ]  && RUNNER_ARGS+=(--api-version "$APIV_ARG")
case "$ENGINE" in store|token) RUNNER_ARGS+=(--engine "$ENGINE") ;; esac

CLEAN=()
cleanup() { for d in ${CLEAN[@]+"${CLEAN[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT

gid_of() {
  case "$1" in
    gid://shopify/OnlineStoreTheme/*) printf '%s' "$1" ;;
    *[!0-9]*|'') echo "error=bad_theme_id value='$1' (numeric id or gid://shopify/OnlineStoreTheme/…)" >&2; exit 2 ;;
    *) printf 'gid://shopify/OnlineStoreTheme/%s' "$1" ;;
  esac
}
num_of() {
  case "$1" in
    gid://shopify/OnlineStoreTheme/*) printf '%s' "${1##*/}" ;;
    *[!0-9]*|'') echo "error=bad_theme_id value='$1' (numeric id or gid://shopify/OnlineStoreTheme/…)" >&2; exit 2 ;;
    *) printf '%s' "$1" ;;
  esac
}

# /*…*/ removal that tracks JSON string state. A plain `s{/\*.*?\*/}{}gs` CANNOT do this job: a `/*`
# inside a custom_css value plus a `*/` in any later value makes it delete every key in between and
# still emit VALID JSON, so the `set` guard passes and corrupted settings upload silently. Escapes
# (\" \\) are honored; an UNTERMINATED comment stays in place so the json guard fails loudly instead
# of eating the tail. Leading whitespace goes (the result starts at `{`); no byte is ever appended.
# The file rides a shell redirect, not @ARGV — perl's <> would treat a path with `>` or a trailing
# space as an open() expression.
strip_json_comments() { # $1 = file, body to stdout
  perl -0777 -e '
    my $s = <>; my $n = length $s; my @o;
    pos($s) = 0;
    while (pos($s) < $n) {
      if ($s =~ /\G([^"\/]+)/gsc)           { push @o, $1; next }   # neutral run
      if ($s =~ /\G("(?:[^"\\]|\\.)*")/gsc) { push @o, $1; next }   # whole string verbatim
      if ($s =~ m{\G/\*.*?\*/}gsc)          { next }                # comment
      if ($s =~ /\G(.)/gsc)                 { push @o, $1; next }   # lone " or /
      last;
    }
    my $out = join "", @o;
    $out =~ s/\A\s+//;
    print $out;
  ' < "$1"
}

# shared output path for `get` — $1 is a file holding the raw body
emit_file() {
  filter() {
    if [ "$STRIP" -eq 1 ]; then
      command -v perl >/dev/null 2>&1 || { echo "error=strip_needs_perl" >&2; exit 2; }
      strip_json_comments "$1"
    else
      cat "$1"
    fi
  }
  if [ -n "$OUT" ]; then
    # a failed snapshot write must be a hard stop — the snapshot→mutate→restore protocol
    # has nothing to restore from if this silently fails
    filter "$1" > "$OUT" \
      || { echo "error=out_write_failed out=$OUT (no snapshot written — do NOT proceed to mutate)" >&2; exit 5; }
    echo "ok=saved file=$FILE out=$OUT bytes=$(wc -c < "$OUT" | tr -d ' ')" >&2
  else
    local body bytes
    body="$(mktemp)"; CLEAN+=("$body")
    filter "$1" > "$body"
    bytes="$(wc -c < "$body" | tr -d ' ')"
    # every non-TTY caller is suppressed — pipes AND file redirects: the model's Bash
    # harness captures via a file redirect, indistinguishable from `> snap.json`, so the
    # note is self-describing and a later `set --from <note-file>` fails json validation
    # before any upload (fail-closed). Real snapshots go through --out (byte-exact).
    if [ "$bytes" -gt 8192 ] && [ ! -t 1 ]; then
      echo "note=large_file bytes=$bytes file=$FILE — body suppressed, this line is NOT the file content; to read it with jq re-run with --out <path> --strip-comments (plain --out is the raw byte-exact snapshot for restore, and its /*…*/ banner does not parse in jq)"
      return 0
    fi
    cat "$body"; echo
  fi
}

live_refuse() { # $1 name, $2 role as the store reported it
  echo "error=live_theme_write_refused theme='$1' role=$2 — the live theme is merchant-owned content; write to a development/unpublished theme instead" >&2
  exit 4
}

# ------------------------------------------------- read-back verify (shared) --
# Both engines report success from the transport alone (push exit code / empty userErrors),
# and Shopify's server-side validation silently keeps the previous content for payloads it
# rejects — so `set` is only believable after reading the file back. One comparison helper,
# two engine-specific readers.
# Domaine env files fill an UNSET variable only (domaine_env keeps the verify gate global-file-only).
if [ -z "${FE_THEME_JSON_VERIFY+x}" ]; then
  _v="$(domaine_env FE_THEME_JSON_VERIFY)"; [ -n "$_v" ] && FE_THEME_JSON_VERIFY="$_v"
fi
if [ -z "${FE_THEME_JSON_VERIFY_WAIT+x}" ]; then
  _v="$(domaine_env FE_THEME_JSON_VERIFY_WAIT)"; [ -n "$_v" ] && FE_THEME_JSON_VERIFY_WAIT="$_v"
fi
VERIFY=1
[ "${FE_THEME_JSON_VERIFY:-1}" = "0" ] && VERIFY=0
# Pauses before the two read-back retries: a read issued straight after a write can still be served
# the old copy for several seconds, so each retry waits longer (VERIFY_WAIT, then 2.5× it). The suites pass 0 — every
# not_applied case would otherwise pay it. A non-numeric value falls back to the default rather
# than handing `sleep` an argument it refuses under `set -e` — including `1.2.3`, which a
# bytes-only filter would let through.
VERIFY_WAIT="${FE_THEME_JSON_VERIFY_WAIT:-2}"
case "$VERIFY_WAIT" in ''|.|*.*.*|*[!0-9.]*) VERIFY_WAIT=2 ;; esac
VERIFY_WAITS="$VERIFY_WAIT $(awk -v w="$VERIFY_WAIT" 'BEGIN { print w * 2.5 }')"
if [ -z "${FE_THEME_JSON_CLI_WAIT+x}" ]; then
  _v="$(domaine_env FE_THEME_JSON_CLI_WAIT)"; [ -n "$_v" ] && FE_THEME_JSON_CLI_WAIT="$_v"
fi
# whole seconds: the watchdog reads $SECONDS
CLI_WAIT="${FE_THEME_JSON_CLI_WAIT:-300}"
case "$CLI_WAIT" in ''|*[!0-9]*) CLI_WAIT=300 ;; esac

# normalize_body <file> → stdout: the comparable form of a theme file body. *.json rides
# strip_json_comments (Shopify re-stamps its /*…*/ banner on every write, so the banner is not
# a difference) and then `jq -S` through canon_filter (neither is key order, whitespace or a
# defaulted empty `settings`). Anything else — a
# non-.json file — compares as RAW bytes minus trailing newlines: the CLI's pull can hand back a
# body with a newline the payload did not have, and that is not a dropped write.
# TWO different failures hide behind "we could not normalize", and they point opposite ways:
#   HOST — this machine cannot normalize *.json at all (no perl, or a perl that will not run).
#          Shopify re-stamps its banner and reserializes on EVERY successful write, so a raw
#          compare then differs for every real `set`: a mismatch is no evidence and the verdict
#          fails OPEN (unverified). A property of the machine, so the flag lives for the run.
#   BODY — perl ran and the READ-BACK did not parse as JSON after stripping. `set` gates the
#          payload as valid JSON before any upload, so a theme serving a non-JSON body is a
#          theme not serving the payload: that is a MISMATCH, and it belongs on the not_applied
#          path. A property of ONE read-back, so it resets per attempt — a garbled attempt 1
#          must not decide the outcome of a clean attempt 2.
VERIFY_HOST_NOTED=0
VERIFY_HOST_DEGRADED=0
VERIFY_BODY_NOTED=0
VERIFY_BODY_UNPARSED=0
# which side of the compare normalize_body is working on: only the READ-BACK's failure to parse
# says anything about the write, and the intended payload degrades fail-open like the host case
NORM_SIDE=intended
verify_raw_note() { # $1 = why
  VERIFY_HOST_DEGRADED=1
  [ "$VERIFY_HOST_NOTED" -eq 1 ] && return 0
  VERIFY_HOST_NOTED=1
  echo "note=verify_raw_compare ($1 — comparing raw bytes, which cannot tell Shopify's re-stamped /*…*/ banner from a lost write, so a difference is reported as unverified)" >&2
}
verify_body_note() { # $1 = why
  [ "$NORM_SIDE" = "read_back" ] || { verify_raw_note "$1"; return 0; }
  VERIFY_BODY_UNPARSED=1
  [ "$VERIFY_BODY_NOTED" -eq 1 ] && return 0
  VERIFY_BODY_NOTED=1
  echo "note=verify_body_not_json ($1 — the payload is validated as JSON before the upload, so a read-back that will not parse is not the payload)" >&2
}
raw_body() { # trailing newlines are not content for this comparison; $() eats them on both sides
  printf '%s' "$(cat "$1")"
}
# canon_filter → stdout: the jq filter normalize_body sorts through. Shopify stores a section or
# block (nested theme blocks included) written without `settings` as `"settings": {}`, so both
# sides get that one default.
# Only that key: treating any key the theme adds as "applied" would pass a refused write that
# only deleted a key.
canon_filter() {
  local def='def canon: if type == "object" and (has("settings") | not) then .settings = {} else . end;
    def canon_node: canon | if type == "object" and (.blocks | type) == "object"
      then .blocks |= map_values(canon_node) else . end;
    def canon_sections: if type == "object" and (.sections | type) == "object"
      then .sections |= map_values(canon_node) else . end;'
  case "$FILE" in
    templates/*.json|sections/*.json) printf '%s canon_sections' "$def" ;;
    config/settings_data.json)
      printf '%s if type == "object" then
        (if (.current | type) == "object" then .current |= canon_sections else . end)
        | (if (.presets | type) == "object" then .presets |= map_values(canon_sections) else . end)
        else . end' "$def" ;;
    *) printf '.' ;;
  esac
}
normalize_body() {
  local s t
  case "$FILE" in *.json) ;; *) raw_body "$1"; return 0 ;; esac
  if ! command -v perl >/dev/null 2>&1; then
    verify_raw_note "no perl to strip /*…*/ comments"
    raw_body "$1"; return 0
  fi
  s="$(mktemp)"; t="$(mktemp)"; CLEAN+=("$s" "$t")
  # the strip and the parse are graded SEPARATELY: a perl that exits non-zero is the host's
  # limitation, a body jq then refuses is the body's, and one verdict for both fails the wrong way
  if ! strip_json_comments "$1" > "$s" 2>/dev/null; then
    verify_raw_note "perl is present but could not strip /*…*/ comments"
    raw_body "$1"; return 0
  fi
  if jq -S "$(canon_filter)" < "$s" > "$t" 2>/dev/null; then cat "$t"; return 0; fi
  verify_body_note "the body did not parse as JSON after stripping /*…*/ comments"
  raw_body "$1"
}

# bodies_match <intended> <read-back> — 0 when the write landed. Called with redirects (never
# in a command substitution) so normalize_body's flags and one-shot notes survive the call.
# The normalized pair is left in VERIFY_NORM_A / VERIFY_NORM_B for verify_diff_note.
bodies_match() {
  local a b
  a="$(mktemp)"; b="$(mktemp)"; CLEAN+=("$a" "$b")
  NORM_SIDE=intended;  normalize_body "$1" > "$a"
  NORM_SIDE=read_back; normalize_body "$2" > "$b"
  NORM_SIDE=intended
  VERIFY_NORM_A="$a"; VERIFY_NORM_B="$b"
  cmp -s "$a" "$b"
}

# verify_diff_note — stderr only: WHICH leaf keys differ between the last normalized pair, never a
# value (a settings body is the caller's content, and keys are enough to judge a normalization
# diff from a dropped write). Lists cap at 8 plus `+N_more`; a side that is not JSON gets the
# line count alone. Sets DROPPED_KEYS / DROPPED_COUNT when the payload's extra leaves are the ONLY
# difference.
verify_diff_note() {
  local n keys more=0 line
  n="$({ diff "$VERIFY_NORM_A" "$VERIFY_NORM_B" 2>/dev/null || true; } | wc -l | tr -d ' ')"
  keys="$(jq -n -r --slurpfile a "$VERIFY_NORM_A" --slurpfile b "$VERIFY_NORM_B" '
    def leafy: if type == "object" or type == "array" then length == 0 else true end;
    def leaves: . as $r | reduce paths(leafy) as $p ({}; .[$p | tojson] = ($r | getpath($p)));
    def fmt: map(fromjson | map(tostring) | join(".") | gsub("[[:cntrl:][:space:],=]"; "_")) as $l
      | if ($l | length) == 0 then "-"
        elif ($l | length) > 8 then ($l[:8] | join(",")) + ",+\(($l | length) - 8)_more"
        else $l | join(",") end;
    ($a[0] | leaves) as $x | ($b[0] | leaves) as $y
    | "only_in_payload=\([$x | keys[] | select(. as $k | $y | has($k) | not)] | fmt)"
      + " only_in_theme=\([$y | keys[] | select(. as $k | $x | has($k) | not)] | fmt)"
      + " changed=\([$x | keys[] | select(. as $k | ($y | has($k)) and $x[$k] != $y[$k])] | fmt)"
  ' 2>/dev/null)" || keys=""
  line="note=verify_diff ${keys:+$keys }diff_lines=${n:-0}"
  echo "$line" >&2
  echo "$line (after 3 reads; a later \`get\` that shows the payload means propagation lag, not a dropped write)"
  case "$keys" in
    "only_in_payload=- "*) ;;
    *" only_in_theme=- changed=-")
      DROPPED_KEYS="${keys%% *}"; DROPPED_KEYS="${DROPPED_KEYS#only_in_payload=}"
      case "$DROPPED_KEYS" in *,+*_more) more="${DROPPED_KEYS##*,+}"; more="${more%_more}" ;; esac
      DROPPED_COUNT=$(( $(printf '%s' "${DROPPED_KEYS%,+*_more}" | tr -cd , | wc -c) + 1 + more )) ;;
  esac
}

# verify_applied <engine> <theme-id> <reader-fn>: reader-fn <dest> writes the theme's current
# copy of $FILE to <dest> (non-zero = could not read it). Compares against $FROM and, on a
# mismatch, retries after each of VERIFY_WAITS — a read issued right after a write can still be
# served the old copy, and a false `not_applied` would send the caller chasing a phantom.
# Returns 0 = the payload is on the theme; 2 = compared raw and it differed, which on this host
# is not evidence either way (VERIFY_HOST_DEGRADED); both real failure modes exit 6 and never
# return.
verify_applied() {
  local engine="$1" theme="$2" reader="$3" back rc=0 w
  for w in $VERIFY_WAITS -; do
    VERIFY_BODY_UNPARSED=0   # a per-attempt fact; the last attempt's read-back is the one judged
    back="$(mktemp)"; CLEAN+=("$back")
    rc=0; "$reader" "$back" || rc=$?
    if [ "$rc" -eq 0 ] && bodies_match "$FROM" "$back"; then return 0; fi
    [ "$w" != - ] || break
    # non-fatal: the mutation already committed, so dying on sleep's complaint instead of
    # printing the verdict (or the exit-6 hint) would strand the caller with no read-back at all
    sleep "$w" || true
  done
  if [ "$rc" -ne 0 ]; then
    echo "error=verify_read_failed engine=$engine theme=$theme file=$FILE"
    echo "hint=the write reported success but the file could not be read back, so the theme's state is unconfirmed — re-run \`theme-json.sh get --theme $theme --file $FILE\` before assuming either outcome" >&2
    exit 6
  fi
  if [ "$VERIFY_BODY_UNPARSED" -eq 0 ] && [ "$VERIFY_HOST_DEGRADED" -eq 1 ]; then
    # a raw compare said "different" — but see note=verify_raw_compare: on this host that also
    # describes a write that landed and came back with its banner re-stamped. Fail OPEN and say
    # the state is unknown, the same direction the `set` json guard degrades in.
    echo "note=verify_unverified engine=$engine theme=$theme file=$FILE — the read-back differs from the payload, but this host could not normalize the JSON to compare it (see note=verify_raw_compare), so this is NOT evidence the write was dropped. Confirm with \`theme-json.sh get --theme $theme --file $FILE\`; install perl to get the real verdict." >&2
    return 2
  fi
  echo "error=not_applied engine=$engine theme=$theme file=$FILE"
  DROPPED_KEYS=""; verify_diff_note
  if [ -n "$DROPPED_KEYS" ]; then
    echo "hint=applied except $DROPPED_COUNT key(s) Shopify dropped ($DROPPED_KEYS) — a setting the section schema no longer has, or an unsupported attribute; the rest of the payload is live. Remove them from the payload to make the write clean. If these keys ARE the change you meant to make, the whole write was refused instead — check the two known triggers: a schema-unsupported attribute, and a dynamic source without '{{ ….value }}'." >&2
    exit 6
  fi
  # No pre-image is read before the write, so the ONE proven statement is "the theme does not
  # serve the payload" — claiming the previous content survived would waive the restore step on
  # a theme that may well have changed.
  echo "hint=the write reported success but the theme does NOT serve the payload — the usual cause is Shopify validating it server-side, dropping it and keeping the previous content. Two known triggers: an attribute the setting's schema does not support, and a non-canonical dynamic-source string — write '{{ ….value }}', a .value after EVERY reference hop, the form the customizer itself stores. Fix the payload and re-run — and \`theme-json.sh get --theme $theme --file $FILE\` to see what the theme holds now, restoring your snapshot if it is neither the payload nor the content you started from." >&2
  exit 6
}

# ---------------------------------------------------------------- gql engine --
# gql <query> <variables>: fills RESP. Returns 0 = ok; 1 = fall back to themecli (auto mode,
# credentials missing/insufficient AND cli_token_ready: a token or the CLI session); exits on hard failures —
# EXCEPT while GQL_SOFT=1 (the post-mutation read-back), where every hard failure returns 2
# instead. Exiting from inside the read-back would print the pre-existing `error=gql_errors`
# exit 5 — byte-identical to "the upsert itself failed" — for a write that already committed,
# and Admin API throttling right after a mutation is an ordinary condition, not a new failure.
GQL_NOTE=""
GQL_SOFT=0
gql() {
  local qf vf rerr rc=0
  qf="$(mktemp)"; vf="$(mktemp)"; rerr="$(mktemp)"; CLEAN+=("$qf" "$vf" "$rerr")
  printf '%s\n' "$1" > "$qf"
  # variables ride a file, not argv — a whole settings_data.json body can exceed the
  # kernel's per-argument limit (MAX_ARG_STRLEN) and die as "Argument list too long"
  printf '%s' "$2" > "$vf"
  RESP="$("$RUNNER" --query "$qf" --variables-file "$vf" ${RUNNER_ARGS[@]+"${RUNNER_ARGS[@]}"} 2>"$rerr")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    # fall back only on "neither admin engine set up" (error=no_admin_token) — the runner also
    # exits 3 for store_execute_failed_mutation, where a themecli re-push could double-apply, and
    # for error=invalid_admin_token, which is DELIBERATELY fatal here: a malformed token is a broken
    # config someone tried to set up, and a silent themecli fallback would mask it indefinitely
    if [ "$ENGINE" = "auto" ] && [ "$rc" -eq 3 ] && grep -q 'error=no_admin_token' "$rerr" \
        && cli_token_ready; then
      GQL_NOTE="admin credentials not set up"
      return 1
    fi
    if [ "$GQL_SOFT" -eq 1 ]; then tail -3 "$rerr" >&2; return 2; fi
    cat "$rerr" >&2
    if [ "$rc" -eq 3 ]; then
      if [ -n "$CLI_UNAVAILABLE" ]; then
        command -v shopify >/dev/null 2>&1 || grep -qx 'error=shopify_cli_not_found' "$rerr" \
          || echo "error=shopify_cli_not_found" >&2
        echo "hint=themecli_unavailable ($CLI_UNAVAILABLE) — the theme-CLI engine is the other option: fix that and re-run" >&2
      else
        echo "hint=the theme-CLI engine is another option — --engine themecli runs on SHOPIFY_CLI_THEME_TOKEN, the toml's password=, or the Shopify CLI session for --store" >&2
      fi
    fi
    exit "$rc"
  fi
  # ONE pass over the envelope answers both "is it JSON" (jq's exit status) and "is it an error
  # envelope" (the printed token) — a settings_data.json response is 100s of KB and each extra jq
  # walk costs ~10 ms. Only a NON-ZERO jq exit means "not JSON": a valid non-object envelope and a
  # response yielding no value at all must both fall through to the shape checks.
  local status="" jrc=0
  status="$(printf '%s' "$RESP" | jq -r 'if type == "object" and has("errors") then "errors" else "ok" end' 2>/dev/null)" || jrc=$?
  # one line per input document, so a second line means this is not ONE envelope. Every check below
  # would then read the first document's answer glued to the rest — including `set`'s live-theme
  # refusal, whose `.data.theme.role` check would silently stop recognizing the live role.
  case "$status" in *$'\n'*) jrc=1 ;; esac
  if [ "$jrc" -ne 0 ]; then
    # GQL_SOFT is gated FIRST, exactly as the errors branch below: inside the post-mutation
    # read-back a transient 5xx is an ordinary condition on a run that goes on to exit 0
    # verified, and an `error=` line on its stderr reads as a failed write. The log file is
    # still written (a garbled body is worth keeping) but joins CLEAN so the soft path leaks
    # nothing into $TMPDIR.
    local lf; lf="$(mktemp)"; printf '%s\n' "$RESP" > "$lf"
    if [ "$GQL_SOFT" -eq 1 ]; then CLEAN+=("$lf"); head -c 400 "$lf" >&2; echo >&2; return 2; fi
    echo "error=non_json_response log=$lf" >&2
    head -c 600 "$lf" >&2; echo >&2
    exit 5
  fi
  if [ "$status" = "errors" ]; then
    if [ "$GQL_SOFT" -eq 1 ]; then
      # never gql_err_report here: its errors head goes to STDOUT, which in a read-back is the
      # channel the error=verify_read_failed line owns
      printf '%s' "$RESP" | jq -c '{errors}' 2>/dev/null | head -c 400 >&2; echo >&2
      return 2
    fi
    if printf '%s' "$RESP" | grep -qi 'ACCESS_DENIED\|access denied'; then
      if [ "$ENGINE" = "auto" ] && cli_token_ready; then
        GQL_NOTE="admin credential lacks read_themes/write_themes"
        return 1
      fi
      gql_err_report
      echo "hint=the credential lacks read_themes/write_themes — re-run \`shopify store auth --store <domain> --scopes <existing>,read_themes,write_themes\`, extend the custom app's scopes, or use --engine themecli (Theme Access token)" >&2
      exit 5
    fi
    gql_err_report
    exit 5
  fi
}

# an error envelope's partial `data` can drag a whole theme file along — print only the
# errors object (head-capped); the full envelope stays readable at log= (mktemp, NOT in
# CLEAN — it must survive exit)
gql_err_report() {
  local lf; lf="$(mktemp)"; printf '%s\n' "$RESP" > "$lf"
  printf '%s' "$RESP" | jq -c '{errors}' 2>/dev/null | head -c 600; echo
  echo "error=gql_errors log=$lf (full envelope at log=)" >&2
}

# role filter applied inside each engine fn so `themes` streams straight to stdout (no capture);
# the user's `live` is already normalized to the GraphQL enum MAIN at dispatch
role_filter() {
  if [ -n "$ROLE_FILTER" ]; then jq -c --arg r "$ROLE_FILTER" 'select(.role == ($r | ascii_upcase))'
  else cat; fi
}

gql_themes_lines() {
  gql 'query FeThemesList { themes(first: 250) { nodes { id name role } } }' '{}' || return 1
  printf '%s' "$RESP" | jq -c '.data.themes.nodes[]' | role_filter
}

# one query text for the two readers (`get` and the `set` read-back) — a second copy would be
# free to drift into asking for a different shape than the status pass below parses
GQL_FILE_GET='query FeThemeFileGet($id: ID!, $filenames: [String!]!) {
    theme(id: $id) {
      id name role
      files(filenames: $filenames, first: 1) {
        nodes { filename updatedAt body { ... on OnlineStoreThemeFileBodyText { content } } }
        userErrors { filename code }
      }
    }
  }'

gql_get() {
  local gid; gid="$(gid_of "$THEME")"
  gql "$GQL_FILE_GET" "$(jq -n --arg id "$gid" --arg f "$FILE" '{id: $id, filenames: [$f]}')" || return 1
  # ONE status pass, deciding in the caller-visible order: theme missing → file userErrors → body
  # missing (callers branch on which error comes first, so the order is a contract). The body stays
  # its own `jq -rj` pass — that trailing-newline-free write IS the byte-exact restore promise.
  local st=""
  st="$(printf '%s' "$RESP" | jq -r '
    . as $r
    | (try $r.data.theme.files.userErrors catch null) // [] | tojson as $ue
    | if ((try $r.data.theme catch null) // null) == null then "no_theme"
      elif $ue != "[]" then "ue " + $ue
      elif ((try $r.data.theme.files.nodes[0].body.content catch null) // null) == null then "no_body"
      else "ok" end' 2>/dev/null)" || st=""
  case "$st" in
    ok) ;;
    "ue "*)  echo "error=file_user_errors file=$FILE ${st#ue }" >&2; exit 5 ;;
    no_body) echo "error=file_not_found_or_not_text file=$FILE theme=$gid" >&2; exit 5 ;;
    *)       echo "error=theme_not_found theme=$gid" >&2; exit 5 ;;
  esac
  local raw; raw="$(mktemp)"; CLEAN+=("$raw")
  printf '%s' "$RESP" | jq -rj '.data.theme.files.nodes[0].body.content' > "$raw"
  emit_file "$raw"
}

# read-back reader for verify_applied. NOTHING in here may leave the script: a `gql` hand-back
# (return 1 = "fall back to themecli") must not propagate, because the mutation already ran and
# re-running it on the other engine would double-apply — and neither may `gql`'s own hard
# failures (throttled/error envelope, non-JSON body, runner exit), which GQL_SOFT turns into a
# return 2. Every one of them reads as an unreadable file, which verify_applied retries and then
# reports as error=verify_read_failed + exit 6.
gql_read_back() { # $1 = dest file
  local rc=0
  GQL_SOFT=1
  gql_read_back_inner "$1" || rc=$?
  GQL_SOFT=0
  return "$rc"
}
gql_read_back_inner() { # $1 = dest file
  local gid st=""
  gid="$(gid_of "$THEME")"
  gql "$GQL_FILE_GET" "$(jq -n --arg id "$gid" --arg f "$FILE" '{id: $id, filenames: [$f]}')" || return 1
  st="$(printf '%s' "$RESP" | jq -r '
    if ((try .data.theme.files.nodes[0].body.content catch null) // null) == null then "no" else "ok" end' 2>/dev/null)" || st="no"
  [ "$st" = "ok" ] || return 1
  printf '%s' "$RESP" | jq -rj '.data.theme.files.nodes[0].body.content' > "$1"
}

gql_set() {
  local gid role name ue verified="skipped"
  gid="$(gid_of "$THEME")"
  gql 'query FeThemeMeta($id: ID!) { theme(id: $id) { id name role } }' \
      "$(jq -n --arg id "$gid" '{id: $id}')" || return 1
  role="$(printf '%s' "$RESP" | jq -r '.data.theme.role // empty')"
  name="$(printf '%s' "$RESP" | jq -r '.data.theme.name // empty')"
  [ -n "$role" ] || { echo "error=theme_not_found theme=$gid" >&2; exit 5; }
  if role_is_live "$role"; then live_refuse "$name" "$role"; fi
  gql 'mutation FeThemeFileSet($id: ID!, $files: [OnlineStoreThemeFilesUpsertFileInput!]!) {
    themeFilesUpsert(themeId: $id, files: $files) {
      upsertedThemeFiles { filename }
      userErrors { field message code }
    }
  }' "$(jq -n --arg id "$gid" --arg f "$FILE" --rawfile body "$FROM" \
        '{id: $id, files: [{filename: $f, body: {type: "TEXT", value: $body}}]}')" || return 1
  ue="$(printf '%s' "$RESP" | jq -c '.data.themeFilesUpsert.userErrors // []')"
  [ "$ue" = "[]" ] || { local lf; lf="$(mktemp)"; printf '%s\n' "$RESP" > "$lf"
    echo "error=upsert_user_errors $(printf '%s' "$ue" | head -c 600) log=$lf" >&2; exit 5; }
  # no userErrors is NOT proof the content landed — read it back (exits 6 when it did not).
  # NEVER inside a command substitution: verify_applied's exit 6 would only kill the subshell.
  if [ "$VERIFY" -eq 1 ]; then
    local vrc=0; verify_applied gql "$gid" gql_read_back || vrc=$?
    if [ "$vrc" -eq 0 ]; then verified="true"; else verified="unverified"; fi
  fi
  jq -nc --arg name "$name" --arg role "$role" --arg f "$FILE" --arg v "$verified" \
    '{ok: "upserted", engine: "gql", theme: $name, role: $role, files: [$f], verified: $v}'
}

# ----------------------------------------------------------- themecli engine --
DOMAIN=""
resolve_domain() {
  local s="$STORE_ARG"
  [ -n "$s" ] || s="${SHOPIFY_STORE:-}"
  if [ -z "$s" ]; then
    toml_env_ready || { echo "error=$(toml_env_error "$TJ_ENV_FIX")" >&2; exit 2; }
    s="$(toml_value store)" || true
  fi
  [ -n "$s" ] || { echo "error=no_store (pass --store or set store= in $TOML, env=$TOML_ENV; looked for $(toml_abs) — run from the project root or set TOML_PATH)" >&2; exit 2; }
  s="$(store_handle "$s")" \
    || { echo "error=invalid_store store='$s' (expected a myshopify handle, <handle>.myshopify.com or its https:// URL)" >&2; exit 2; }
  DOMAIN="$(store_domain "$s")"
}

# Theme Access token: env wins, else the resolved block of shopify.theme.toml (password=, else —
# single-store files only — the first shp*_… in it). A store already fixed by --store/$SHOPIFY_STORE
# settles an ambiguous file by itself (toml_env_pick_by_store), which is what makes the `pass
# --store` half of TJ_ENV_FIX a real escape hatch. A fixed store the resolved block does NOT name
# never gets that block's token (it is minted for the block's store and can only 401): a sibling
# block naming the fixed store supplies it instead, and with none (and no env token) the CLI's own
# logged-in session authenticates (CLI_TOKEN_SOURCE=session).
# Read internally and exported ONLY for the `shopify` subprocess — never printed. WHERE it came
# from is (see cli_auth_hint) the whole diagnosis of a 401, and it is recorded ONCE: the toml
# branch EXPORTS the token, so a later call would otherwise re-report it as env.
# DECLINES (returns 1), never exits: the auto engine calls this as a probe — "is there a theme
# token to fall back on?" — and an abort here would replace the gql engine's own diagnosis (the
# credential lacking read_themes) with a config line about a block that run never needed.
# prep_cli is where a decline becomes an error.
# With no token anywhere, a known store (fixed, or the toml block's) runs on the session too.
# A decline leaves its reason in CLI_UNAVAILABLE for the auto engine's refusal.
CLI_TOKEN_SOURCE=""; TOML_STORE_FOREIGN=""; CLI_SESSION_WHY=""; CLI_UNAVAILABLE=""
cli_token_ready() {
  command -v shopify >/dev/null 2>&1 || { CLI_UNAVAILABLE="no shopify CLI on PATH"; return 1; }
  if [ -n "${SHOPIFY_CLI_THEME_TOKEN:-}" ]; then
    [ -n "$CLI_TOKEN_SOURCE" ] || CLI_TOKEN_SOURCE="env"
    return 0
  fi
  local t want ts
  want="${STORE_ARG:-${SHOPIFY_STORE:-}}"
  toml_env_ready || toml_env_pick_by_store "$want" \
    || { CLI_UNAVAILABLE="$(toml_env_error "$TJ_ENV_FIX")"; return 1; }
  ts="$(toml_value store || true)"
  if [ -n "$want" ] && [ -n "$ts" ] && [ "$(toml_store_key "$want")" != "$(toml_store_key "$ts")" ] \
     && ! toml_env_pick_by_store "$want"; then
    TOML_STORE_FOREIGN="$(store_handle "$ts" || true)"; CLI_TOKEN_SOURCE="session"
    CLI_SESSION_WHY="the toml's Theme Access token belongs to toml_store, so it is not sent"
    return 0
  fi
  t="$(theme_token_from_toml)"
  if [ -n "$t" ]; then
    CLI_TOKEN_SOURCE="toml"
    export SHOPIFY_CLI_THEME_TOKEN="$t"
    return 0
  fi
  if [ -n "${want:-$ts}" ]; then
    CLI_TOKEN_SOURCE="session"
    CLI_SESSION_WHY="no Theme Access token for it: none in SHOPIFY_CLI_THEME_TOKEN or $(toml_abs)"
    return 0
  fi
  CLI_UNAVAILABLE="no store to run on: no --store/\$SHOPIFY_STORE and no store= in $(toml_abs)"
  return 1
}

# The CLI's device-code login: an expired or missing session makes `shopify theme …` open a browser
# and poll for minutes, then fail ("Device authorization failed: Token expired") — whatever its exit;
# under SHOPIFY_FLAG_NO_INPUT it refuses at once ("Authorization is required to continue").
DEVICE_LOGIN_RE='activate-with-code|device authorization|start the auth process|authorization is required to continue'

# Every themecli `shopify` call: stdin closed and SHOPIFY_FLAG_NO_INPUT set (stdin alone does not stop
# CLI 4.x opening the browser), output into files (a CLI child outliving a kill cannot hold a pipe
# open), at most $CLI_WAIT seconds. A device-code login is stopped on sight and is error=auth_expired
# before any other verdict; a call that outlives the wait is error=cli_timeout. While CLI_SOFT=1 (the
# post-push read-back) either one is a note= line and a return 1, so verify_applied owns the verdict.
CLI_SOFT=0
# A 504 from Shopify's authentication service (the CLI's session/token exchange) is retried once; a
# second one is error=auth_service_unavailable — transient, not an expired login.
AUTH_504_RE='invalid response from authentication service \(HTTP 504\)'
cli_run() { # cli_run <out-file|-> <err-file> <shopify args…> → the CLI's exit status; exits 5 on any verdict above
  local out="$1" err="$2" rc=0 lead=error
  shift 2
  [ "$CLI_SOFT" -eq 0 ] || lead=note
  [ "$out" != - ] || { out="$(mktemp)"; CLEAN+=("$out"); }
  cli_run_once "$out" "$err" "$@" || rc=$?
  grep -qiE "$AUTH_504_RE" "$out" "$err" 2>/dev/null || return "$rc"
  echo "note=auth_service_504 store=$DOMAIN token_source=$CLI_TOKEN_SOURCE (Shopify's authentication service answered HTTP 504 — retrying once)" >&2
  sleep 2
  rc=0; cli_run_once "$out" "$err" "$@" || rc=$?
  grep -qiE "$AUTH_504_RE" "$out" "$err" 2>/dev/null || return "$rc"
  echo "$lead=auth_service_unavailable store=$DOMAIN token_source=$CLI_TOKEN_SOURCE (HTTP 504 from Shopify's authentication service, twice)" >&2
  echo "hint=a transient outage of Shopify's authentication service, not an expired login — wait a minute and re-run, one call at a time; if calls then answer auth_expired, the CLI dropped the session: run \`shopify auth login\`" >&2
  tail -3 "$err" >&2
  [ "$CLI_SOFT" -eq 0 ] || return 1
  exit 5
}
cli_run_once() { # cli_run_once <out-file> <err-file> <shopify args…> — one call, the auth_expired / cli_timeout verdicts
  local out="$1" err="$2" pid wd rc=0 flag lead=error
  shift 2
  [ "$CLI_SOFT" -eq 0 ] || lead=note
  flag="$err.timeout"; CLEAN+=("$flag")
  SHOPIFY_FLAG_NO_INPUT=1 shopify "$@" </dev/null >"$out" 2>"$err" &
  pid=$!
  ( t0=$SECONDS
    while kill -0 "$pid"; do
      if grep -qiE "$DEVICE_LOGIN_RE" "$out" "$err" || { [ $((SECONDS - t0)) -ge "$CLI_WAIT" ] && : > "$flag"; }; then
        pkill -TERM -P "$pid" || true; kill -TERM "$pid" || true; break
      fi
      sleep 1
    done ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null || rc=$?
  kill "$wd" 2>/dev/null || true; wait "$wd" 2>/dev/null || true
  if grep -qiE "$DEVICE_LOGIN_RE" "$out" "$err" 2>/dev/null; then
    cat "$out" >> "$err"
    echo "$lead=auth_expired store=$DOMAIN token_source=$CLI_TOKEN_SOURCE" >&2
    if [ "$CLI_TOKEN_SOURCE" = session ]; then cli_auth_hint "$err"
    else echo "hint=the Shopify CLI started an interactive login although a Theme Access token ($CLI_TOKEN_SOURCE) was set — run \`shopify theme list --store $DOMAIN\` in a terminal to see why, or \`shopify auth login\`" >&2; fi
    grep -iE "$DEVICE_LOGIN_RE|token expired" "$err" | grep -v 'activate-with-code' | tail -2 >&2 || true
    [ "$CLI_SOFT" -eq 0 ] || return 1
    exit 5
  fi
  if [ -f "$flag" ]; then
    echo "$lead=cli_timeout store=$DOMAIN token_source=$CLI_TOKEN_SOURCE seconds=$CLI_WAIT (shopify $1 $2)" >&2
    echo "hint=the Shopify CLI gave no answer within ${CLI_WAIT}s and was stopped — check the network and the CLI login (\`shopify theme list --store $DOMAIN\` in a terminal), or raise FE_THEME_JSON_CLI_WAIT; after a push, re-run \`theme-json.sh get\` before assuming either outcome" >&2
    tail -5 "$err" >&2
    [ "$CLI_SOFT" -eq 0 ] || return 1
    exit 5
  fi
  return "$rc"
}

# A Theme Access token is minted PER STORE, so the CLI's auth rejection (a box-drawing frame around
# "401 undefined" or "Invalid API key or access token") almost always means token-vs-store mismatch,
# not a broken token — the one thing its raw output never says. A status code stands alone between
# whitespace (or a line edge): a request id (`7d401ef2`, `ab-401-cd`) or a timestamp (`56.401`) is
# not one, and `\b` is a GNU extension outside POSIX ERE.
cli_auth_rejected() { # $1 = file holding the CLI's stderr
  grep -qiE '(^|[[:space:]])401([[:space:]]|$)|unauthorized|invalid api key or access token' "$1"
}
# The CLI under --json (4.x) reports a failure as {"error":{"message":…}} on STDOUT and leaves stderr
# empty, so neither the hint nor the tail would see why it failed.
cli_json_error() { # $1 = the command's stdout, $2 = its stderr file — appends the envelope's message
  local m
  m="$(printf '%s\n' "$1" | theme_list_trim | jq -r 'if type == "object" and has("error") then ((.error.message? // .error) | tostring) else empty end' 2>/dev/null)" || m=""
  [ -z "$m" ] || printf '%s\n' "$m" >> "$2"
  return 0
}
# Where in the toml a value came from: the path plus the block, since in a multi-block file the
# path alone does not say which password= is the wrong one.
toml_src() {
  case "$TOML_ENV" in ''|-|'*') printf '%s' "$TOML" ;; *) printf '%s [environments.%s]' "$TOML" "$TOML_ENV" ;; esac
}
# The remedy follows where the token came from: a toml token only ever goes to a store its block
# names (cli_token_ready), so that block's password= is simply not this store's; an env token was
# minted for a different store than the one asked for.
cli_auth_hint() { # $1 = file holding the CLI's stderr — one hint line, only when it IS an auth 401
  if [ "$CLI_TOKEN_SOURCE" = "session" ]; then
    cli_auth_rejected "$1" \
      || grep -qiE 'not logged in|log in to shopify|auth login|credentials are invalid|(failed|unable) to prompt|not authorized|(^|[[:space:]])403([[:space:]]|$)' "$1" \
      || grep -qiE "$DEVICE_LOGIN_RE" "$1" \
      || return 0
    local why="none in SHOPIFY_CLI_THEME_TOKEN or $(toml_abs)"
    [ -z "$TOML_STORE_FOREIGN" ] || why="the password= in $(toml_src) is $TOML_STORE_FOREIGN's, so it was not sent"
    echo "hint=no Theme Access token for $DOMAIN ($why) and the Shopify CLI session cannot reach $DOMAIN — run \`shopify auth login\` with an account that has access to it (\`shopify auth logout\` first if another account is logged in), or export SHOPIFY_CLI_THEME_TOKEN with $DOMAIN's own Theme Access password" >&2
    return 0
  fi
  cli_auth_rejected "$1" || return 0
  local src fix
  if [ "$CLI_TOKEN_SOURCE" = "toml" ]; then
    src="$(toml_src)"
    fix="the password= in $(toml_src) is not $DOMAIN's — mint $DOMAIN's own Theme Access password (Shopify admin → Apps → Theme Access) and put it there, or export it as SHOPIFY_CLI_THEME_TOKEN"
  else
    src="\$SHOPIFY_CLI_THEME_TOKEN"
    fix="export SHOPIFY_CLI_THEME_TOKEN with $DOMAIN's own Theme Access password, or run with TOML_PATH pointing at a toml whose store= is $DOMAIN and whose password= belongs to it"
  fi
  echo "hint=a Theme Access token is minted PER STORE — this one came from $src and the request went to $DOMAIN, so a token belonging to any other store cannot authenticate it: $fix" >&2
  return 0
}

prep_cli() {
  command -v shopify >/dev/null 2>&1 || { echo "error=shopify_cli_not_found" >&2; exit 3; }
  resolve_domain
  cli_token_ready || {
    # which of the two it is decides the fix: an unresolved block is a config question, a resolved
    # one that simply holds no token is a credential question
    [ -z "$TOML_ENV_ERR" ] || { echo "error=$(toml_env_error "$TJ_ENV_FIX")" >&2; exit 2; }
    echo "error=no_theme_token ($CLI_UNAVAILABLE)" >&2
    exit 3; }
  local how="Theme Access token"
  if [ "$CLI_TOKEN_SOURCE" = "session" ]; then
    how="Shopify CLI session"
    echo "auth=cli-session store=$DOMAIN toml_store=${TOML_STORE_FOREIGN:--} toml_env=$TOML_ENV ($CLI_SESSION_WHY)" >&2
  fi
  if [ -n "$GQL_NOTE" ]; then
    echo "note=gql engine unavailable ($GQL_NOTE) — using the theme-CLI engine ($how)" >&2
  fi
}

CLI_LIST=""
# A banner before the JSON is trimmed, not fatal; an EMPTY listing
# is fatal (a silent CLI would otherwise read as "no such theme"), and so is a 4.x {"error":…} envelope.
cli_list() {
  local out err rc=0; out="$(mktemp)"; err="$(mktemp)"; CLEAN+=("$out" "$err")
  cli_run "$out" "$err" theme list --store "$DOMAIN" --json --no-color || rc=$?
  CLI_LIST="$(theme_list_trim < "$out")"
  if [ "$rc" -ne 0 ] || [ -z "$CLI_LIST" ] \
     || ! printf '%s' "$CLI_LIST" | jq -e '(type == "object" and has("error")) | not' >/dev/null 2>&1; then
    cli_json_error "$CLI_LIST" "$err"
    # verdict, then the fix, then the CLI's own words — the raw box-drawing tail reads as noise
    # until the two lines above have said which store and which credential produced it
    echo "error=cli_list_failed store=$DOMAIN token_source=$CLI_TOKEN_SOURCE" >&2
    cli_auth_hint "$err"
    tail -5 "$err" >&2; exit 5
  fi
}

# CLI 5.x wraps the listing as {"themes":[…]}; 4.x prints the bare array.
cli_themes_lines() {
  local lines
  cli_list
  lines="$(printf '%s' "$CLI_LIST" | jq -c \
    '(if type == "array" then .[] else .themes[] end)
     | {id: ("gid://shopify/OnlineStoreTheme/" + (.id|tostring)), name,
        role: (if .role == "live" then "MAIN" else (.role|ascii_upcase) end)}' 2>/dev/null)" || {
    echo "error=cli_list_failed store=$DOMAIN token_source=$CLI_TOKEN_SOURCE (the listing is not a theme array or {\"themes\":[…]})" >&2
    printf '%.300s\n' "$CLI_LIST" >&2
    exit 5; }
  [ -z "$lines" ] || printf '%s\n' "$lines" | role_filter
}

cli_get() {
  local nid tmp err
  nid="$(num_of "$THEME")"
  tmp="$(mktemp -d)"; err="$(mktemp)"; CLEAN+=("$tmp" "$err")
  cli_run - "$err" theme pull --store "$DOMAIN" --theme "$nid" --path "$tmp" \
      --only "$FILE" --nodelete --no-color \
    || { echo "error=cli_pull_failed theme=$nid store=$DOMAIN token_source=$CLI_TOKEN_SOURCE" >&2; cli_auth_hint "$err"; tail -5 "$err" >&2; exit 5; }
  [ -f "$tmp/$FILE" ] || { echo "error=file_not_found file=$FILE theme=$nid (engine=themecli)" >&2; exit 5; }
  emit_file "$tmp/$FILE"
}

# read-back reader for verify_applied — the `cli_get` pull mechanics into a private temp dir,
# minus the emit path (the body goes to a file, never to stdout)
cli_read_back() { # $1 = dest file
  local nid d e rc=0
  nid="$(num_of "$THEME")"
  d="$(mktemp -d)"; e="$(mktemp)"; CLEAN+=("$d" "$e")
  CLI_SOFT=1
  cli_run - "$e" theme pull --store "$DOMAIN" --theme "$nid" --path "$d" \
      --only "$FILE" --nodelete --no-color || rc=$?
  CLI_SOFT=0
  [ "$rc" -eq 0 ] || { tail -3 "$e" >&2; return 1; }
  [ -f "$d/$FILE" ] || return 1
  cat "$d/$FILE" > "$1"
}

# The push's --json envelope. Exit 0 does not mean the server took the file, but when the CLI
# DOES know about per-file trouble it says so here. The shape varies across CLI versions, so only
# a parseable envelope with a non-empty `errors` is fatal; `warnings` are surfaced as a note and
# the read-back below decides the outcome.
cli_push_report() { # $1 = raw --json output; $2 = theme id, for the recovery hint
  local errs warns
  printf '%s' "$1" | jq empty >/dev/null 2>&1 || return 0
  errs="$(printf '%s' "$1" | jq -c 'try (.errors // null) catch null | if . == null or . == [] or . == {} or . == "" then empty else . end' 2>/dev/null)" || errs=""
  warns="$(printf '%s' "$1" | jq -c 'try (.warnings // null) catch null | if . == null or . == [] or . == {} or . == "" then empty else . end' 2>/dev/null)" || warns=""
  if [ -n "$warns" ]; then echo "note=cli_push_warnings $(printf '%s' "$warns" | head -c 400)" >&2; fi
  if [ -n "$errs" ]; then
    echo "error=cli_push_reported_errors file=$FILE $(printf '%s' "$errs" | head -c 400)" >&2
    # this exits BEFORE the read-back, so the theme's state is as unconfirmed here as it is on
    # the exit-6 paths — hand over the same way to look
    echo "hint=the upload reported per-file errors and nothing was read back, so the theme's state is unconfirmed — re-run \`theme-json.sh get --theme $2 --file $FILE\` before assuming either outcome" >&2
    exit 5
  fi
}

# Shopify's validation rejecting the pushed file (block nesting depth, an invalid schema or JSON, an
# unknown section type) as the CLI words it on stderr or in a 4.x {"error":…} envelope — exit status
# either way. One line, box frame and bullets stripped; an auth rejection is not one (cli_auth_hint).
# Only the CLI's validation report counts: a line inside its "pushed with errors" box, or one that
# names the pushed file — a transport error ("invalid json response body") is not a rejection.
cli_upload_rejection() { # $1 = the push's stdout, $2 = its stderr file → the reason line, 1 when none
  local r
  r="$({ cat "$2"; printf '%s' "$1" | theme_list_trim | jq -r '.error.message? // empty | strings' 2>/dev/null; } \
    | awk -v f="$FILE" 'index($0, "╰") { box = 0 } tolower($0) ~ /pushed with errors/ { box = 1; next } box || index($0, f)' \
    | sed -E 's/(│|╭|╮|╰|╯|─|•)+//g; s/^[[:space:]*-]+//; s/[[:space:]]+$//; s/^[Ee]rror:?[[:space:]]*//' \
    | grep -iE 'nest(ed|ing)|depth|invalid|schema|does not refer to|not allowed|exceeds|is not a valid|unknown (block|section|setting)' \
    | grep -viE 'api key|access token|(^|[^0-9])40[13]([^0-9]|$)' | head -1)" || r=""
  [ -n "$r" ] || return 1
  printf '%s' "$r" | cut -c1-300
}

cli_set() {
  local nid role name tmp err out outf verified="skipped" prc=0 why
  nid="$(num_of "$THEME")"
  cli_list
  [ -n "$(theme_list_field "$CLI_LIST" "$nid" id)" ] || { echo "error=theme_not_found theme=$nid (engine=themecli)" >&2; exit 5; }
  role="$(theme_list_field "$CLI_LIST" "$nid" role)"; name="$(theme_list_field "$CLI_LIST" "$nid" name)"
  # listed but roleless is a list-shape drift, not a missing theme — a guard that cannot read the
  # role must not clear the target
  [ -n "$role" ] || { echo "error=live_role_unreadable theme=$nid (engine=themecli)" >&2; exit 5; }
  if role_is_live "$role"; then live_refuse "$name" "$role"; fi
  tmp="$(mktemp -d)"; err="$(mktemp)"; outf="$(mktemp)"; CLEAN+=("$tmp" "$err" "$outf")
  # push refuses a --path without these dirs under no-input (4.x wants config/layout/templates, 3.x
  # also sections); left empty, --only + --nodelete keep the push to the one file
  mkdir -p "$tmp/config" "$tmp/layout" "$tmp/sections" "$tmp/templates" "$tmp/$(dirname "$FILE")"
  cp "$FROM" "$tmp/$FILE"
  cli_run "$outf" "$err" theme push --store "$DOMAIN" --theme "$nid" --path "$tmp" \
      --only "$FILE" --nodelete --json --no-color || prc=$?
  out="$(cat "$outf")"
  if why="$(cli_upload_rejection "$out" "$err")"; then
    echo "error=upload_rejected theme=$nid file=$FILE reason=$why" >&2
    echo "hint=Shopify's validation refused the file, so nothing was read back and the theme's state is unconfirmed — fix the payload, and re-run \`theme-json.sh get --theme $nid --file $FILE\` before assuming either outcome" >&2
    exit 5
  fi
  [ "$prc" -eq 0 ] \
    || { cli_json_error "$out" "$err"; echo "error=cli_push_failed theme=$nid store=$DOMAIN token_source=$CLI_TOKEN_SOURCE" >&2; cli_auth_hint "$err"; tail -8 "$err" >&2; exit 5; }
  cli_push_report "$out" "$nid"
  # rc 0 is the transport's opinion, not the server's — read it back (exits 6 when it did not land)
  if [ "$VERIFY" -eq 1 ]; then
    local vrc=0; verify_applied themecli "$nid" cli_read_back || vrc=$?
    if [ "$vrc" -eq 0 ]; then verified="true"; else verified="unverified"; fi
  fi
  jq -nc --arg name "$name" --arg role "$(printf '%s' "$role" | tr '[:lower:]' '[:upper:]' | sed 's/^LIVE$/MAIN/')" --arg f "$FILE" --arg v "$verified" \
    '{ok: "upserted", engine: "themecli", theme: $name, role: $role, files: [$f], verified: $v}'
}

# ------------------------------------------------------------------ vetting --
# --file names a path INSIDE the theme, never a path on this machine — but the themecli engine
# materializes it under a mktemp dir (`cp "$FROM" "$tmp/$FILE"`, and the pull writes `$tmp/$FILE`
# back), so a `../` segment escapes that dir on the local filesystem. Vetted once at dispatch,
# before any engine runs, so `get` and `set` refuse the same shapes on every engine.
vet_file() {
  # the two refusing arms come FIRST and fall through to the error below: `templates/../../x`
  # would otherwise be accepted by the top-level-dir arm
  case "$FILE" in
    ''|/*|*\\*|*//*|*/|'~'*|*[[:cntrl:]]*) ;;
    .|..|./*|../*|*/.|*/..|*/./*|*/../*) ;;
    assets/*|blocks/*|config/*|layout/*|locales/*|sections/*|snippets/*|templates/*) return 0 ;;
  esac
  echo "error=bad_file path=$FILE — --file is a path inside the theme (config/…, templates/…, sections/…, locales/…); nothing was read or written" >&2
  exit 2
}

# `set` writes the JSON content layer and nothing else: the same `--only` push that uploads a
# template would publish an asset — and an asset is served from the theme's PUBLIC CDN, so a
# mistyped `--from` there is a disclosure, not a bad write. `get` keeps the broader read set.
vet_writable() {
  case "$FILE" in
    templates/*.json) return 0 ;;                          # any depth: templates/customers/…, …
    config/*/*|sections/*/*|locales/*/*) ;;                # …the other three are flat
    config/*.json|sections/*.json|locales/*.json) return 0 ;;
  esac
  echo "error=file_not_writable path=$FILE — theme-json.sh set writes theme JSON only (config/*.json, templates/**/*.json, sections/*.json, locales/*.json); use the Shopify CLI for other files" >&2
  exit 2
}

# …and the payload side of the same disclosure: whatever `--from` names ends up on the theme.
# A small deny list, not a sandbox — it catches the credential files an agent might reach for by
# name, and the write protocol (snapshots in a temp dir) is what keeps the rest honest.
from_refuse() { # <path-to-match> — refuses on a match, returns otherwise
  case "$1" in
    */.ssh/*|*/.aws/*|*/.config/gh/*|*.pem|*.key|id_rsa*|*/id_rsa*|.env|.env.*|*/.env|*/.env.*)
      echo "error=from_file_refused file=$1 — that looks like a credential file, and \`set\` publishes its bytes onto the theme; copy the JSON you mean to write into a temp file first" >&2
      exit 2 ;;
  esac
}
# The patterns above only bite on a path that SPELLS the credential dir, so the name is resolved
# first: a relative `--from .aws/credentials` (cwd = $HOME) and a symlink called `ok.json` both
# reach the same bytes without ever matching the raw string.
vet_from() {
  local dir base abs link tgt
  dir="$(cd "$(dirname "$FROM")" 2>/dev/null && pwd -P)" || dir=""
  [ -n "$dir" ] || dir="$(dirname "$FROM")"
  base="${FROM##*/}"
  case "$dir" in /) abs="/$base" ;; *) abs="$dir/$base" ;; esac
  from_refuse "$abs"
  # a symlink publishes its TARGET's bytes, so every hop of the chain is vetted — resolved against
  # the link's own dir (macOS readlink has no -f), bounded so a link loop cannot spin
  local cur="$FROM" hops=0
  while [ -L "$cur" ] && [ "$hops" -lt 8 ]; do
    link="$(readlink "$cur")" || break
    [ -n "$link" ] || break
    case "$link" in
      /*) tgt="$link" ;;
      *)  tgt="$(dirname "$cur")/$link" ;;
    esac
    from_refuse "$tgt"
    cur="$tgt"; hops=$((hops + 1))
  done
}

# ------------------------------------------------------------------- locate --
# base's QA store registry, one domain per line: base sits beside fe in the repo and in the
# claude.ai-synced layout (`base`, or `base~g<N>` after a resync: the highest N wins), and one
# version dir over in the plugin cache (the highest wins).
qa_registry_stores() {
  local root reg="" v
  root="$(cd "$SCRIPT_DIR/.." && pwd)"
  if [ -f "$root/../base/scripts/qa-stores.cjs" ]; then
    reg="$root/../base/scripts/qa-stores.cjs"
  elif v="$(ls "$root/.." 2>/dev/null | grep -E '^base~g[0-9]+$' | sort -t g -k2,2n | tail -1)" && [ -n "$v" ]; then
    reg="$root/../$v/scripts/qa-stores.cjs"
  else
    v="$(ls "$root/../../base" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1 || true)"
    [ -z "$v" ] || reg="$root/../../base/$v/scripts/qa-stores.cjs"
  fi
  if [ -z "$reg" ] || [ ! -f "$reg" ] || ! command -v node >/dev/null 2>&1; then
    echo "note=locate_no_registry (base's qa-stores.cjs not found beside fe, or no node) — pass --stores to name more stores" >&2
    return 0
  fi
  node "$reg" list --json 2>/dev/null | jq -r '.[]?.domain // empty' 2>/dev/null \
    || echo "note=locate_registry_unreadable registry=$reg — pass --stores to name more stores" >&2
}

# Every store the toml names, one per line: the resolved block's first, then each
# [environments.*] block's own `store =` (an ambiguous file still lists them all).
toml_stores() {
  { toml_env_ready && toml_value store && echo; } 2>/dev/null || true
  local n
  for n in $TOML_ENVS; do
    toml_resolve_env "$n" 2>/dev/null && toml_scan store "$TOML_ENV_FROM" "$TOML_ENV_TO"
  done
  return 0
}

# `themes` once per candidate store, each in its own run of this script (its own engine choice and
# auth), first listing that carries the id wins. Under auto, an Admin API auth rejection (an Admin
# token is minted for one store) re-runs that store once on the theme CLI.
locate_theme() {
  local gid nid list out err cand s key seen=" " n=0 skipped=0 rc hit searched="" scope
  gid="$(gid_of "$THEME")"; nid="$(num_of "$THEME")"
  list="$(mktemp)"; out="$(mktemp)"; err="$(mktemp)"; CLEAN+=("$list" "$out" "$err")
  local args=(--engine "$ENGINE")
  [ -n "$ENV_ARG" ]  && args+=(--env "$ENV_ARG")
  [ -n "$APIV_ARG" ] && args+=(--api-version "$APIV_ARG")
  if [ -n "$STORES" ]; then
    scope="only the --stores list was searched — add the store to --stores"
    printf '%s\n' "$STORES" | tr ',' '\n' > "$list"
  elif [ -n "$STORE_ARG" ]; then
    scope="only --store was searched — pass --stores <a,b,…> to search more stores"
    printf '%s\n' "$STORE_ARG" > "$list"
  else
    scope="only stores in base's QA registry, \$SHOPIFY_STORE and the toml were searched — pass --stores <a,b,…> to name more, or register the store with base's qa-stores.cjs set <domain>"
    qa_registry_stores > "$list"
    printf '%s\n' "${SHOPIFY_STORE:-}" >> "$list"
    toml_stores >> "$list"
  fi
  while IFS= read -r cand; do
    cand="$(trim_ws "$cand")"
    [ -n "$cand" ] || continue
    s="$(store_handle "$cand")" \
      || { echo "note=locate_skipped store='$cand' (not a myshopify handle, domain or URL)" >&2; continue; }
    s="$(store_domain "$s" | tr 'A-Z' 'a-z')"
    case "$seen" in *" $s "*) continue ;; esac
    seen="$seen$s "; n=$((n + 1)); searched="${searched:+$searched,}${s%.myshopify.com}"
    rc=0
    "$BASH" "$SCRIPT_DIR/theme-json.sh" themes --store "$s" "${args[@]}" >"$out" 2>"$err" </dev/null || rc=$?
    if [ "$rc" -ne 0 ] && [ "$ENGINE" = auto ] && grep -qE '^error=http_40[13]( |$)' "$err"; then
      rc=0; "$BASH" "$SCRIPT_DIR/theme-json.sh" themes --store "$s" --engine themecli "${args[@]:2}" >"$out" 2>"$err" </dev/null || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      skipped=$((skipped + 1))
      echo "note=locate_skipped store=$s rc=$rc ($(grep -v '^[[:space:]]*$' "$err" | tail -1))" >&2
      continue
    fi
    hit="$(jq -r --arg g "$gid" 'select(.id == $g) | "name=\(.name) role=\(.role)"' "$out" 2>/dev/null | head -1)" || hit=""
    if [ -n "$hit" ]; then echo "store=$s theme=$nid $hit"; return 0; fi
  done < "$list"
  echo "error=theme_not_found stores=$n searched=${searched:--}$([ "$skipped" -eq 0 ] || printf ' unreachable=%s' "$skipped") ($scope)"
  exit 5
}

# --------------------------------------------------------------- where-used --
WU_NID=""; WU_DOMAIN=""; WU_DIR=""; WU_ENGINE=""; WU_UNREAD=0
# --theme, else the store's live theme. $1 = the engine's `themes` lister (gql returns 1 = fall back).
wu_resolve_theme() {
  if [ -n "$THEME" ]; then WU_NID="$(num_of "$THEME")"; return 0; fi
  local f; f="$(mktemp)"; CLEAN+=("$f")
  ROLE_FILTER=MAIN
  "$1" > "$f" || return 1
  WU_NID="$(jq -r '.id' "$f" 2>/dev/null | head -1)"; WU_NID="${WU_NID##*/}"
  [ -n "$WU_NID" ] || { echo "error=live_theme_not_found (no theme with role main listed — pass --theme <id>)" >&2; exit 5; }
}

# one hit line per section instance of $WU_TYPE in every templates/**/*.json and sections/*.json
# under $WU_DIR, then the count line
wu_scan() {
  local rel id s n=0 files=0 ids
  s="$(mktemp)"; CLEAN+=("$s")
  while IFS= read -r rel; do
    files=$((files + 1))
    if ! { command -v perl >/dev/null 2>&1 && strip_json_comments "$WU_DIR/$rel" > "$s" 2>/dev/null; }; then
      cat "$WU_DIR/$rel" > "$s"
    fi
    ids="$(jq -r --arg t "$WU_TYPE" 'if (.sections | type) == "object"
        then .sections | to_entries[] | select((.value | type) == "object" and .value.type == $t) | .key
        else empty end' "$s" 2>/dev/null)" \
      || { echo "note=where_used_unparsed file=$rel (not JSON after stripping /*…*/ comments — not searched)" >&2; continue; }
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      n=$((n + 1)); echo "store=${WU_DOMAIN:--} theme=$WU_NID file=$rel section=$id"
    done <<< "$ids"
  done < <(cd "$WU_DIR" && find templates sections -type f -name '*.json' 2>/dev/null | LC_ALL=C sort)
  [ "$files" -gt 0 ] || echo "note=where_used_no_files engine=$WU_ENGINE theme=$WU_NID (no templates/*.json or sections/*.json came back — nothing was searched)" >&2
  echo "count=$n store=${WU_DOMAIN:--} theme=$WU_NID files=$files engine=$WU_ENGINE$([ "$WU_UNREAD" -eq 0 ] || printf ' unread=%s' "$WU_UNREAD")"
}

GQL_WHERE_USED='query FeWhereUsedFiles($id: ID!, $after: String) {
    shop { myshopifyDomain }
    theme(id: $id) {
      id
      files(filenames: ["templates/*.json", "sections/*.json"], first: 250, after: $after) {
        nodes { filename body { ... on OnlineStoreThemeFileBodyText { content } } }
        pageInfo { hasNextPage endCursor }
        userErrors { filename code }
      }
    }
  }'

gql_where_used() {
  wu_resolve_theme gql_themes_lines || return 1
  local gid after="" vars ue next pages=0 fn body
  gid="gid://shopify/OnlineStoreTheme/$WU_NID"
  WU_DIR="$(mktemp -d)"; CLEAN+=("$WU_DIR"); WU_ENGINE=gql
  while :; do
    vars="$(jq -n --arg id "$gid" --arg a "$after" '{id: $id} + (if $a == "" then {} else {after: $a} end)')"
    gql "$GQL_WHERE_USED" "$vars" || return 1
    [ "$(printf '%s' "$RESP" | jq -r '.data.theme | type' 2>/dev/null)" = object ] \
      || { echo "error=theme_not_found theme=$gid" >&2; exit 5; }
    WU_DOMAIN="$(printf '%s' "$RESP" | jq -r '.data.shop.myshopifyDomain // empty')"
    ue="$(printf '%s' "$RESP" | jq -c '.data.theme.files.userErrors // []')"
    [ "$ue" = "[]" ] || { echo "error=file_user_errors theme=$gid $(printf '%s' "$ue" | head -c 400)" >&2; exit 5; }
    # filename and body NUL-separated in one jq pass; a filename that is not a flat theme path is skipped
    while IFS= read -r -d '' fn && IFS= read -r -d '' body; do
      case "$fn" in /*|*..*|*[[:cntrl:]]*) continue ;; templates/*.json|sections/*.json) ;; *) continue ;; esac
      mkdir -p "$WU_DIR/$(dirname "$fn")"; printf '%s' "$body" > "$WU_DIR/$fn"
    done < <(printf '%s' "$RESP" | jq -j '.data.theme.files.nodes[] | select(.body.content? | type == "string")
      | .filename, "\u0000", .body.content, "\u0000"')
    # a URL or Base64 body is not fetched: named and counted, so the count is never read as complete
    while IFS= read -r -d '' fn; do
      case "$fn" in /*|*..*|*[[:cntrl:]]*) continue ;; templates/*.json|sections/*.json) ;; *) continue ;; esac
      WU_UNREAD=$((WU_UNREAD + 1))
      echo "note=where_used_body_not_text file=$fn (the API returned a URL or Base64 body, not text — not searched)" >&2
    done < <(printf '%s' "$RESP" | jq -j '.data.theme.files.nodes[] | select(.body.content? | type != "string") | .filename, "\u0000"')
    next="$(printf '%s' "$RESP" | jq -r '.data.theme.files.pageInfo | if .hasNextPage then .endCursor // "" else "" end')"
    pages=$((pages + 1))
    [ -n "$next" ] && [ "$pages" -lt 100 ] || break
    after="$next"
  done
  wu_scan
}

cli_where_used() {
  local err
  wu_resolve_theme cli_themes_lines
  if [ -n "$THEME" ]; then
    cli_list
    [ -n "$(theme_list_field "$CLI_LIST" "$WU_NID" id)" ] || { echo "error=theme_not_found theme=$WU_NID (engine=themecli)" >&2; exit 5; }
  fi
  WU_DOMAIN="$DOMAIN"; WU_ENGINE=themecli
  WU_DIR="$(mktemp -d)"; err="$(mktemp)"; CLEAN+=("$WU_DIR" "$err")
  cli_run - "$err" theme pull --store "$DOMAIN" --theme "$WU_NID" --path "$WU_DIR" \
      --only 'templates/*.json' --only 'templates/**/*.json' --only 'sections/*.json' \
      --nodelete --no-color \
    || { echo "error=cli_pull_failed theme=$WU_NID store=$DOMAIN token_source=$CLI_TOKEN_SOURCE" >&2; cli_auth_hint "$err"; tail -5 "$err" >&2; exit 5; }
  wu_scan
}

# --stores: one run of this script per store, the hit lines passed through, one total at the end
wu_stores() {
  local cand s seen=" " n=0 skipped=0 no_theme=0 total=0 unread=0 rc searched="" out err line c
  out="$(mktemp)"; err="$(mktemp)"; CLEAN+=("$out" "$err")
  local args=(--engine "$ENGINE")
  [ -n "$THEME" ]    && args+=(--theme "$THEME")
  [ -n "$ENV_ARG" ]  && args+=(--env "$ENV_ARG")
  [ -n "$APIV_ARG" ] && args+=(--api-version "$APIV_ARG")
  while IFS= read -r cand; do
    cand="$(trim_ws "$cand")"
    [ -n "$cand" ] || continue
    s="$(store_handle "$cand")" \
      || { echo "note=where_used_skipped store='$cand' (not a myshopify handle, domain or URL)" >&2; continue; }
    s="$(store_domain "$s" | tr 'A-Z' 'a-z')"
    case "$seen" in *" $s "*) continue ;; esac
    seen="$seen$s "; n=$((n + 1)); searched="${searched:+$searched,}${s%.myshopify.com}"
    rc=0
    "$BASH" "$SCRIPT_DIR/theme-json.sh" where-used "$WU_TYPE" --store "$s" "${args[@]}" >"$out" 2>"$err" </dev/null || rc=$?
    if [ "$rc" -ne 0 ] && [ "$ENGINE" = auto ] && grep -qE '^error=http_40[13]( |$)' "$err"; then
      rc=0; "$BASH" "$SCRIPT_DIR/theme-json.sh" where-used "$WU_TYPE" --store "$s" --engine themecli "${args[@]:2}" >"$out" 2>"$err" </dev/null || rc=$?
    fi
    grep -E '^note=' "$err" >&2 || true
    if [ "$rc" -ne 0 ] && grep -qE '^error=theme_not_found( |$)' "$err"; then
      no_theme=$((no_theme + 1))
      echo "note=where_used_skipped store=$s reason=theme_not_found theme=$(num_of "$THEME")" >&2
      continue
    fi
    if [ "$rc" -ne 0 ]; then
      skipped=$((skipped + 1))
      echo "note=where_used_skipped store=$s rc=$rc ($(grep -v '^[[:space:]]*$' "$err" | tail -1))" >&2
      continue
    fi
    while IFS= read -r line; do
      case "$line" in
        count=*) c="${line%% *}"; total=$((total + ${c#count=}))
                 case " $line " in *" unread="*) c="${line##* unread=}"; unread=$((unread + ${c%% *})) ;; esac ;;
        *) printf '%s\n' "$line" ;;
      esac
    done < "$out"
  done < <(printf '%s\n' "$STORES" | tr ',' '\n')
  echo "count=$total stores=$n searched=${searched:--}$([ "$skipped" -eq 0 ] || printf ' unreachable=%s' "$skipped")$([ "$no_theme" -eq 0 ] || printf ' no_theme=%s' "$no_theme")$([ "$unread" -eq 0 ] || printf ' unread=%s' "$unread")"
}

# ------------------------------------------------------------------ dispatch --
# run_op <gql_fn> <cli_fn>: engine dispatch with auto-fallback (gql fn returns 1 = fall back).
run_op() {
  if [ "$ENGINE" = "themecli" ]; then prep_cli; "$2"; return; fi
  if "$1"; then return; fi
  prep_cli; "$2"
}

case "$CMD" in
  themes)
    case "$ROLE_FILTER" in live|LIVE) ROLE_FILTER="MAIN" ;; esac
    run_op gql_themes_lines cli_themes_lines
    ;;
  get)
    [ -n "$THEME" ] && [ -n "$FILE" ] || { echo "error=usage (get needs --theme and --file)" >&2; exit 2; }
    vet_file
    gid_of "$THEME" >/dev/null   # validate id format HERE — inside $(…) an exit can't stop the flow
    run_op gql_get cli_get
    ;;
  set)
    [ -n "$THEME" ] && [ -n "$FILE" ] && [ -n "$FROM" ] || { echo "error=usage (set needs --theme, --file and --from)" >&2; exit 2; }
    vet_file
    vet_writable
    gid_of "$THEME" >/dev/null
    [ -f "$FROM" ] || { echo "error=from_file_not_found file=$FROM" >&2; exit 2; }
    vet_from
    case "$FILE" in
      *.json)
        # theme JSON may carry /* … */ comments (Horizon ships an auto-generated banner in its
        # templates) — Shopify strips them, so validate the stripped variant before refusing
        if ! jq empty "$FROM" >/dev/null 2>&1; then
          if command -v perl >/dev/null 2>&1; then
            strip_json_comments "$FROM" 2>/dev/null | jq empty >/dev/null 2>&1 \
              || { echo "error=from_file_invalid_json file=$FROM" >&2; exit 2; }
          else
            echo "note=json_validation_skipped (no perl to strip /*…*/ comments)" >&2
          fi
        fi ;;
    esac
    run_op gql_set cli_set
    ;;
  locate)
    [ -n "$THEME" ] || { echo "error=usage (locate needs a theme id: theme-json.sh locate <id> [--stores a,b,c])" >&2; exit 2; }
    gid_of "$THEME" >/dev/null
    locate_theme
    ;;
  where-used)
    case "$WU_TYPE" in
      ''|*[[:space:][:cntrl:]]*) echo "error=usage (where-used needs a section type: theme-json.sh where-used <section-type> [--theme <id>] [--stores a,b])" >&2; exit 2 ;;
    esac
    [ -z "$THEME" ] || gid_of "$THEME" >/dev/null
    if [ -n "$STORES" ]; then wu_stores; else run_op gql_where_used cli_where_used; fi
    ;;
esac
